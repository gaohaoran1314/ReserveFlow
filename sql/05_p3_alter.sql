-- =============================================================================
-- ReserveFlow P3 · 增量脚本
-- 文件：sql/05_p3_alter.sql
-- 目标：MySQL 8.0.46  |  库 reserveflow
-- 前置：已执行 01 / 02 / 03 / 04
--
-- 内容（全部幂等，可重复执行）：
--   1. `credit_log` 新表（信用分变动明细 + 幂等闸门）
--   2. `rule_config.eval_phase` 新列（求值时机，供引擎按阶段精确筛选）
--   3. 7 条既有规则的 JSON 规范化（统一 `$field` / `{param:x}` / `{expr:tsAddMin}` 语法）
--   4. 新增 3 条规则：逾期重复扣分 / 损坏扣分 / 损坏押金比例
--   5. 停用 2 条有冲突或高风险的规则（#2 与 #7 重复扣分、#3 会打破验收）
--
-- 设计说明见 docs/ARCH-P3.md §4。
--
-- 执行：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/05_p3_alter.sql
-- =============================================================================

SET NAMES utf8mb4;
USE `reserveflow`;

-- -----------------------------------------------------------------------------
-- 1. credit_log —— 信用分变动明细（正负均可）
--    为什么不复用 violation_record：它只能表达「扣分」，无法表达「恢复/解除黑名单」
--    这类正向变动；而且 P2 的验收断言锁死了 violation_record 的
--    (violation_type, deduct_score, deduct_seq) 取值，不能往里塞其它语义。
--
--    幂等键 source_ref：
--      RES:{reservationId}:{TYPE}:{seq}   业务动作产生的变动
--      AUTO:BL:{userId}:{epoch}           自动进入黑名单
--      AUTO:RC:{userId}:{epoch}           自动解除黑名单
--      AUTO:RP:{userId}:{epoch}           定时兜底纠正
--      ADMIN:{userId}:{epoch}             管理员手工调整
--    用单列唯一键而不是 (reservation_id, type, seq) 组合键：
--    reservation_id 可空，而 MySQL 唯一索引把 NULL 视为互不相等
--    （ARCH-P2 §1.6 已实测），组合键对「无关联单据」的变动完全失效。
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `credit_log` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                   COMMENT '主键',
  `user_id`        BIGINT UNSIGNED NOT NULL                                  COMMENT '被调整的账号 user.id',
  `reservation_id` BIGINT UNSIGNED NULL                                      COMMENT '关联预约单（手工/自动调整可为空）',
  `change_score`   INT             NOT NULL                                  COMMENT '变动值：负数扣分，正数恢复',
  `score_before`   INT             NOT NULL                                  COMMENT '变动前信用分',
  `score_after`    INT             NOT NULL                                  COMMENT '变动后信用分（已 clamp 到 0..100）',
  `status_before`  VARCHAR(16)     NOT NULL                                  COMMENT '变动前账号状态 NORMAL/BLACKLIST/DISABLED',
  `status_after`   VARCHAR(16)     NOT NULL                                  COMMENT '变动后账号状态',
  `reason_type`    VARCHAR(32)     NOT NULL                                  COMMENT 'NO_SHOW/OVERDUE/DAMAGE/MANUAL/AUTO_BLACKLIST/AUTO_RECOVER/AUTO_REPAIR',
  `rule_code`      VARCHAR(64)     NULL                                      COMMENT '触发本次变动的规则编码 rule_config.rule_code；非规则触发为 NULL',
  `source_ref`     VARCHAR(96)     NOT NULL                                  COMMENT '幂等键，格式见文件头注释',
  `operator_id`    BIGINT UNSIGNED NULL                                      COMMENT '操作人；系统触发为 NULL',
  `remark`         VARCHAR(255)    NOT NULL DEFAULT ''                       COMMENT '说明',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP        COMMENT '发生时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_credit_source` (`source_ref`),
  KEY `idx_credit_user` (`user_id`, `created_at`),
  KEY `idx_credit_res` (`reservation_id`),
  KEY `idx_credit_reason` (`reason_type`, `created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='信用分变动明细（P3 新增）';

-- -----------------------------------------------------------------------------
-- 2. rule_config.eval_phase —— 求值时机
--    CREATE 下单前 / TIMER 定时扫描 / SETTLE 结算时
--    用显式列而不是由 rule_type 推断：rule_type 是业务分类（CREDIT/RESERVATION/
--    DEPOSIT），与「何时求值」是正交的两个维度，混用会让引擎写死映射表。
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.columns
                 WHERE table_schema='reserveflow' AND table_name='rule_config'
                   AND column_name='eval_phase');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `rule_config` ADD COLUMN `eval_phase` VARCHAR(16) NOT NULL DEFAULT ''CREATE'' COMMENT ''求值时机：CREATE 下单前 / TIMER 定时扫描 / SETTLE 结算时'' AFTER `rule_type`',
    'SELECT ''skip: rule_config.eval_phase 已存在'' AS note');
PREPARE s1 FROM @ddl; EXECUTE s1; DEALLOCATE PREPARE s1;

SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema='reserveflow' AND table_name='rule_config'
                   AND index_name='idx_rule_eval');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `rule_config` ADD KEY `idx_rule_eval` (`eval_phase`, `enabled`, `priority`)',
    'SELECT ''skip: idx_rule_eval 已存在'' AS note');
PREPARE s2 FROM @ddl; EXECUTE s2; DEALLOCATE PREPARE s2;

-- -----------------------------------------------------------------------------
-- 3. 7 条既有规则的规范化
--    统一语法（详见 ARCH-P3 §3）：
--      字段引用  "$user.status" / "$reservation.createdAt"（$ 前缀）
--      参数引用  {"param":"maxActive"}
--      派生时间  {"expr":"tsAddMin","field":"$reservation.createdAt","param":"pendingReviewTtlMin"}
--      字面量     其余原样（字符串 / 数字 / 数组）
--    UPDATE ... WHERE rule_code = ? 天然幂等。
-- -----------------------------------------------------------------------------

-- #1 黑名单拦截（下单前）：语义不变，仅改成 $ 前缀
UPDATE `rule_config` SET
  `eval_phase`     = 'CREATE',
  `condition_json` = '{"all":[{"op":"eq","field":"$user.status","value":"BLACKLIST"}]}',
  `action_json`    = '{"type":"reject","reasonCode":"BLACKLISTED"}',
  `params_json`    = '{}',
  `remark`         = 'P3：下单前拦截黑名单用户（等价于 P2 硬编码 3010）'
WHERE `rule_code` = 'BLACKLIST_REJECT';

-- #2 逾期扣分（旧）→ 停用。原因：它与 RESERVE_OVERDUE 的触发条件重叠
--    （都在 DUE_RETURN + 已逾期时命中），而分值是 10 而非 5。
--    若同时启用，"取最高比例不叠加"会取 10，直接打破验收
--    verify.mjs:989 的 'OVERDUE/5/0' 与 :991 的 'OVERDUE/5/2'。
UPDATE `rule_config` SET
  `eval_phase`     = 'TIMER',
  `enabled`        = 0,
  `condition_json` = '{"all":[{"op":"eq","field":"$reservation.status","value":"DUE_RETURN"},{"op":"gt","field":"$now","value":"$reservation.endTime"}]}',
  `action_json`    = '{"type":"deduct_only","violationType":"OVERDUE","deductCredit":true}',
  `params_json`    = '{"deductScore":10}',
  `remark`         = 'P3 起停用：逾期扣分由 RESERVE_OVERDUE(首次) + RESERVE_OVERDUE_REPEAT(周期) 承担，避免重复扣分'
WHERE `rule_code` = 'CREDIT_OVERDUE_DEDUCT';

-- #3 同时在约上限（下单前）→ 停用。
--    原因：P1/P2 从未实现该限制，verify.mjs 的 16 次下单里只取消了 4 单，
--    用户 student01 在测试过程中会同时持有 >= 3 张有效预约；一旦启用，
--    后续下单会返回 3027，直接打破 151 项验收中的多处用例。
--    引擎已支持该规则（见 §5 伪代码），开关只需一条 UPDATE（见 ARCH-P3 §11-2）。
UPDATE `rule_config` SET
  `eval_phase`     = 'CREATE',
  `enabled`        = 0,
  `condition_json` = '{"all":[{"op":"gte","field":"$user.activeReservations","value":{"param":"maxActive"}}]}',
  `action_json`    = '{"type":"reject","reasonCode":"ACTIVE_LIMIT"}',
  `params_json`    = '{"maxActive":3}',
  `remark`         = 'P3 引擎已支持，默认停用：开启会改变已验收的下单行为（ARCH-P3 §11-2）'
WHERE `rule_code` = 'RESERVE_MAX_CONCURRENT';

-- #4 押金冻结比例（下单前）：rate=1.0 与 P2 硬编码（全额冻结）等价
UPDATE `rule_config` SET
  `eval_phase`     = 'CREATE',
  `condition_json` = '{"all":[{"op":"in","field":"$resource.type","value":["LAB_EQUIPMENT","LOCKER"]}]}',
  `action_json`    = '{"type":"freeze_deposit","amountFrom":"$resource.depositAmount","rateParam":"rate"}',
  `params_json`    = '{"rate":1.0}',
  `remark`         = 'P3：冻结额 = 资源押金 × rate；rate=1.0 等价 P2 行为；会议室不在条件内故不冻结'
WHERE `rule_code` = 'DEPOSIT_FREEZE_RATE';

-- #5 待审核超时（定时）：时间窗口由 params.pendingReviewTtlMin 驱动
UPDATE `rule_config` SET
  `eval_phase`     = 'TIMER',
  `condition_json` = '{"all":[{"op":"eq","field":"$reservation.status","value":"PENDING_REVIEW"},{"op":"gt","field":"$now","value":{"expr":"tsAddMin","field":"$reservation.createdAt","param":"pendingReviewTtlMin"}}]}',
  `action_json`    = '{"type":"transition","event":"TIMEOUT","targetStatus":"REJECTED","releaseSlots":true}',
  `params_json`    = '{"pendingReviewTtlMin":120}',
  `remark`         = 'P3：TTL 由 params 驱动（config.maintenance.pendingReviewTtlMin 降级为兜底默认值）'
WHERE `rule_code` = 'RESERVE_REVIEW_TIMEOUT';

-- #6 爽约（定时）：扣 NO_SHOW 10 分
UPDATE `rule_config` SET
  `eval_phase`     = 'TIMER',
  `condition_json` = '{"all":[{"op":"eq","field":"$reservation.status","value":"LOCKED"},{"op":"gt","field":"$now","value":{"expr":"tsAddMin","field":"$reservation.startTime","param":"pickupLateMin"}}]}',
  `action_json`    = '{"type":"transition","event":"TIMEOUT","targetStatus":"CANCELLED","releaseSlots":true,"violationType":"NO_SHOW","deductCredit":true}',
  `params_json`    = '{"pickupLateMin":30,"deductScore":10}',
  `remark`         = 'P3：爽约扣 10 分（等价 P2 maintenance.noShowDeductScore）'
WHERE `rule_code` = 'RESERVE_NO_SHOW';

-- #7 逾期首次（定时）：IN_USE → DUE_RETURN 并扣 seq=0 的分
UPDATE `rule_config` SET
  `eval_phase`     = 'TIMER',
  `condition_json` = '{"all":[{"op":"eq","field":"$reservation.status","value":"IN_USE"},{"op":"gt","field":"$now","value":"$reservation.endTime"}]}',
  `action_json`    = '{"type":"transition","event":"REPORT_DUE","targetStatus":"DUE_RETURN","violationType":"OVERDUE","deductCredit":true}',
  `params_json`    = '{"deductScore":5,"maxTimes":5}',
  `remark`         = 'P3：逾期首次扣 5 分（deductSeq=0）；周期扣分见 RESERVE_OVERDUE_REPEAT'
WHERE `rule_code` = 'RESERVE_OVERDUE';

-- -----------------------------------------------------------------------------
-- 4. 新增 3 条规则（INSERT ... ON DUPLICATE KEY UPDATE，按 rule_code 幂等）
-- -----------------------------------------------------------------------------
INSERT INTO `rule_config`
  (`id`, `rule_code`, `rule_name`, `rule_type`, `eval_phase`, `condition_json`, `action_json`,
   `params_json`, `priority`, `enabled`, `remark`)
VALUES
  -- #8 逾期待续扣分：只扣分不迁移状态；deductSeq 由调用点（SQL 粗筛）算好注入
  (8, 'RESERVE_OVERDUE_REPEAT', '逾期未还按周期持续扣分', 'CREDIT', 'TIMER',
   '{"all":[{"op":"eq","field":"$reservation.status","value":"DUE_RETURN"},{"op":"gt","field":"$now","value":"$reservation.endTime"},{"op":"gte","field":"$reservation.deductSeq","value":1},{"op":"lte","field":"$reservation.deductSeq","value":{"param":"maxTimes"}}]}',
   '{"type":"deduct_only","violationType":"OVERDUE","deductCredit":true}',
   '{"deductScore":5,"maxTimes":5}', 55, 1,
   'P3 新增：每逾期一个 periodMin 扣 5 分，最多 5 次；deductSeq 由 SQL 粗筛注入'),

  -- #9 损坏扣分（结算）：调用点显式触发，条件恒真
  (9, 'RESERVE_DAMAGE_PENALTY', '验收损坏扣信用分', 'CREDIT', 'SETTLE',
   '{"all":[]}',
   '{"type":"deduct_only","violationType":"DAMAGE","deductCredit":true}',
   '{"deductScore":20}', 60, 1,
   'P3 新增：损坏扣 20 分（等价 P2 maintenance.damageDeductScore）'),

  -- #10 损坏押金扣减比例（结算）
  (10, 'DEPOSIT_DAMAGE_RATIO', '验收损坏押金扣减比例', 'DEPOSIT', 'SETTLE',
   '{"all":[]}',
   '{"type":"deduct_deposit"}',
   '{"ratio":0.5,"maxAmount":200.0}', 65, 1,
   'P3 新增：扣减额 = min(剩余冻结额, 冻结额×ratio, maxAmount)；等价 P2 deposit.damageDeductRatio/Max')
AS new
ON DUPLICATE KEY UPDATE
  `rule_name`      = new.`rule_name`,
  `rule_type`      = new.`rule_type`,
  `eval_phase`     = new.`eval_phase`,
  `condition_json` = new.`condition_json`,
  `action_json`    = new.`action_json`,
  `params_json`    = new.`params_json`,
  `priority`       = new.`priority`,
  `enabled`        = new.`enabled`,
  `remark`         = new.`remark`;

-- =============================================================================
-- 自检
-- =============================================================================
SELECT COUNT(*) AS credit_log_exists
  FROM information_schema.tables
 WHERE table_schema='reserveflow' AND table_name='credit_log';

SELECT id, rule_code, rule_type, eval_phase, priority, enabled
  FROM rule_config
 ORDER BY priority;

SELECT COUNT(*) AS enabled_rules FROM rule_config WHERE enabled = 1;

SELECT JSON_VALID(condition_json) AS cond_ok, JSON_VALID(action_json) AS act_ok,
       JSON_VALID(params_json)    AS param_ok, COUNT(*) AS n
  FROM rule_config
 GROUP BY cond_ok, act_ok, param_ok;
