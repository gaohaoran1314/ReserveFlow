-- =============================================================================
-- ReserveFlow P2 · 增量脚本
-- 文件：sql/04_p2_alter.sql
-- 目标：MySQL 8.0.46  |  库 reserveflow
-- 前置：已执行 01_schema.sql / 02_seed.sql / 03_p1_alter.sql
--
-- 内容（全部幂等，可重复执行）：
--   1. 新表 waitlist（候补队列，方案 A）              —— CREATE TABLE IF NOT EXISTS
--   2. violation_record.deduct_seq + 唯一键            —— information_schema 判断 + 动态 SQL
--   3. reservation 两个扫描索引                        —— 同上
--   4. deposit_record 一个组合索引                     —— 同上
--   5. rule_config 三条 P2 规则种子（定时任务写 rule_code 的引用目标）
--
-- 设计说明（为什么不加业务时间列）：
--   「取用时间 / 归还时间 / 验收时间」全部可从 status_log(created_at, from_status, to_status)
--   精确还原，detail 接口以 timeline 形式返回。再在 reservation 上加 pickup_at / return_at
--   会形成两份真相，这正是 ARCH-P1 D-P1-10 明确拒绝的模式。
--
-- 执行：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/04_p2_alter.sql
-- =============================================================================

SET NAMES utf8mb4;
USE `reserveflow`;

-- -----------------------------------------------------------------------------
-- 1. waitlist —— 候补队列（ARCH-P2 §7 方案 A）
--    排序规则：严格 FIFO（created_at ASC, id ASC），保证「队列公平性」可演示。
--    不加业务唯一键：同一用户可能先后多次候补同一时段（退出后重新排队），
--    去重由 Service 在持资源锁的情况下查 WAITING 行完成（§1.6 三层防线同款思路）。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `waitlist` (
  `id`                      BIGINT UNSIGNED NOT NULL AUTO_INCREMENT           COMMENT '主键',
  `resource_id`             BIGINT UNSIGNED NOT NULL                          COMMENT '期望资源 resource.id',
  `user_id`                 BIGINT UNSIGNED NOT NULL                          COMMENT '候补人 user.id',
  `slot_date`               DATE            NOT NULL                          COMMENT '期望日期',
  `start_index`             TINYINT UNSIGNED NOT NULL                         COMMENT '起始半小时序号（含），0..47',
  `end_index`               TINYINT UNSIGNED NOT NULL                         COMMENT '结束半小时序号（不含），1..48',
  `status`                  VARCHAR(16)     NOT NULL DEFAULT 'WAITING'        COMMENT 'WAITING 排队中 / OFFERED 已发名额待确认 / CONVERTED 已转正式预约 / CANCELLED 主动退出 / EXPIRED 名额过期',
  `offer_expires_at`        DATETIME        NULL                              COMMENT 'OFFERED 的确认截止时间',
  `converted_reservation_id` BIGINT UNSIGNED NULL                             COMMENT '转正后生成/复用的 reservation.id',
  `remark`                  VARCHAR(255)    NOT NULL DEFAULT ''               COMMENT '备注',
  `created_at`              DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '入队时间（FIFO 依据）',
  `updated_at`              DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  KEY `idx_wait_ready` (`resource_id`, `slot_date`, `status`, `created_at`),
  KEY `idx_wait_user` (`user_id`, `status`, `created_at`),
  KEY `idx_wait_offer_exp` (`status`, `offer_expires_at`),
  CONSTRAINT `ck_wait_range` CHECK (`start_index` < `end_index` AND `end_index` <= 48),
  CONSTRAINT `fk_wait_resource` FOREIGN KEY (`resource_id`) REFERENCES `resource` (`id`),
  CONSTRAINT `fk_wait_user`     FOREIGN KEY (`user_id`)     REFERENCES `user` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='候补队列（P2 新增）';

-- -----------------------------------------------------------------------------
-- 2. violation_record —— 加 deduct_seq + 唯一键（信用分扣减幂等的最终防线）
--    deduct_seq 语义：逾期扣分的「周期序号」= TIMESTAMPDIFF(MINUTE, end_time, now) DIV periodMin
--    同一周期内重扫 → 同 seq → 唯一键冲突 → 跳过扣分（§1.7 的答案）
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.columns
                 WHERE table_schema='reserveflow' AND table_name='violation_record'
                   AND column_name='deduct_seq');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `violation_record` ADD COLUMN `deduct_seq` INT UNSIGNED NOT NULL DEFAULT 0 COMMENT ''扣分周期序号：同单同类型同序号只扣一次（P2）'' AFTER `deduct_score`',
    'SELECT ''skip: violation_record.deduct_seq 已存在'' AS note');
PREPARE s1 FROM @ddl; EXECUTE s1; DEALLOCATE PREPARE s1;

SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema='reserveflow' AND table_name='violation_record'
                   AND index_name='uk_violation_dedup');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `violation_record` ADD UNIQUE KEY `uk_violation_dedup` (`reservation_id`, `violation_type`, `deduct_seq`)',
    'SELECT ''skip: uk_violation_dedup 已存在'' AS note');
PREPARE s2 FROM @ddl; EXECUTE s2; DEALLOCATE PREPARE s2;

-- -----------------------------------------------------------------------------
-- 3. reservation —— 定时任务的两条扫描索引
--    待审核超时：WHERE status='PENDING_REVIEW' AND created_at < ?      → 复用 idx_reservation_status
--    爽约扫描  ：WHERE status='LOCKED'         AND start_time < ?      → idx_reservation_status_start
--    逾期扫描  ：WHERE status IN ('IN_USE','DUE_RETURN') AND end_time < ? → idx_reservation_status_end
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema='reserveflow' AND table_name='reservation'
                   AND index_name='idx_reservation_status_start');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `reservation` ADD KEY `idx_reservation_status_start` (`status`, `start_time`)',
    'SELECT ''skip: idx_reservation_status_start 已存在'' AS note');
PREPARE s3 FROM @ddl; EXECUTE s3; DEALLOCATE PREPARE s3;

SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema='reserveflow' AND table_name='reservation'
                   AND index_name='idx_reservation_status_end');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `reservation` ADD KEY `idx_reservation_status_end` (`status`, `end_time`)',
    'SELECT ''skip: idx_reservation_status_end 已存在'' AS note');
PREPARE s4 FROM @ddl; EXECUTE s4; DEALLOCATE PREPARE s4;

-- -----------------------------------------------------------------------------
-- 4. deposit_record —— 按单查流水的组合索引（/reservations/{id}/deposits）
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema='reserveflow' AND table_name='deposit_record'
                   AND index_name='idx_deposit_reservation_type');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `deposit_record` ADD KEY `idx_deposit_reservation_type` (`reservation_id`, `record_type`)',
    'SELECT ''skip: idx_deposit_reservation_type 已存在'' AS note');
PREPARE s5 FROM @ddl; EXECUTE s5; DEALLOCATE PREPARE s5;

-- -----------------------------------------------------------------------------
-- 5. rule_config —— P2 定时任务写进 status_log.rule_code 的三条规则
--    P1 的 rule_code 一直为 NULL，P2 起由定时任务填充真实编码（ARCH-P1 D-12）
-- -----------------------------------------------------------------------------
INSERT INTO `rule_config`
  (`id`, `rule_code`, `rule_name`, `rule_type`, `condition_json`, `action_json`, `params_json`,
   `priority`, `enabled`, `remark`)
VALUES
  (5, 'RESERVE_REVIEW_TIMEOUT', '待审核超时自动驳回', 'RESERVATION',
   '{"all":[{"field":"reservation.status","op":"eq","value":"PENDING_REVIEW"},{"field":"now","op":"gt","value":"reservation.created_at + pendingReviewTtlMin"}]}',
   '{"type":"transition","event":"TIMEOUT","targetStatus":"REJECTED","releaseSlots":true}',
   '{"pendingReviewTtlMin":120}', 40, 1, 'P2 定时任务执行；rule_code 写入 status_log'),

  (6, 'RESERVE_NO_SHOW', '超时未取用判定爽约', 'CREDIT',
   '{"all":[{"field":"reservation.status","op":"eq","value":"LOCKED"},{"field":"now","op":"gt","value":"reservation.start_time + pickupLateMin"}]}',
   '{"type":"transition","event":"TIMEOUT","targetStatus":"CANCELLED","releaseSlots":true,"deductCredit":10,"violationType":"NO_SHOW"}',
   '{"pickupLateMin":30,"deductScore":10}', 45, 1, 'P2 定时任务执行；扣信用分 + 写 violation_record'),

  (7, 'RESERVE_OVERDUE', '逾期未还持续扣分', 'CREDIT',
   '{"all":[{"field":"reservation.status","op":"in","value":["IN_USE","DUE_RETURN"]},{"field":"now","op":"gt","value":"reservation.end_time"}]}',
   '{"type":"transition","event":"REPORT_DUE","targetStatus":"DUE_RETURN","deductCredit":5,"violationType":"OVERDUE"}',
   '{"deductScore":5,"periodMin":60,"maxTimes":5}', 50, 1, 'P2 定时任务执行；按周期序号幂等扣分')
AS new
ON DUPLICATE KEY UPDATE
  `rule_name`      = new.`rule_name`,
  `rule_type`      = new.`rule_type`,
  `condition_json` = new.`condition_json`,
  `action_json`    = new.`action_json`,
  `params_json`    = new.`params_json`,
  `priority`       = new.`priority`,
  `enabled`        = new.`enabled`,
  `remark`         = new.`remark`;

-- =============================================================================
-- 自检
-- =============================================================================
SELECT table_name, table_rows
  FROM information_schema.tables
 WHERE table_schema = 'reserveflow' AND table_name = 'waitlist';

SELECT index_name, GROUP_CONCAT(column_name ORDER BY seq_in_index) AS cols, non_unique
  FROM information_schema.statistics
 WHERE table_schema = 'reserveflow'
   AND table_name IN ('violation_record', 'reservation', 'deposit_record')
   AND index_name IN ('uk_violation_dedup', 'idx_reservation_status_start',
                      'idx_reservation_status_end', 'idx_deposit_reservation_type')
 GROUP BY table_name, index_name, non_unique
 ORDER BY table_name, index_name;

SELECT COUNT(*) AS waitlist_check_constraints
  FROM information_schema.table_constraints
 WHERE table_schema = 'reserveflow' AND table_name = 'waitlist' AND constraint_type = 'CHECK';

SELECT rule_code, priority, enabled
  FROM rule_config WHERE rule_code IN ('RESERVE_REVIEW_TIMEOUT','RESERVE_NO_SHOW','RESERVE_OVERDUE')
 ORDER BY priority;
