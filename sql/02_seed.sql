-- =============================================================================
-- ReserveFlow P0 · 种子数据脚本
-- 文件：sql/02_seed.sql
-- 前置：必须先执行 sql/01_schema.sql
-- 特性：**可重复执行（幂等）**——连跑两次不报错、数据条数不变。
--       实现方式：所有 INSERT 都带显式主键或唯一键，冲突走 ON DUPLICATE KEY UPDATE。
--
-- 执行方式：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/02_seed.sql
--
-- 账号明文（仅供开发联调，上线前必须改密）：
--   admin     / Admin@123456   管理员
--   student01 / User@123456    普通用户，正常
--   student02 / Black@123456   普通用户，黑名单（credit_score=40）
-- 哈希算法：PBKDF2-HMAC-SHA256 / 120000 轮 / 16 字节随机盐 / 32 字节密钥
-- 格式：pbkdf2_sha256$<iter>$<base64(salt)>$<base64(dk)>
-- 重新生成：reserveflow.exe --gen-hash "新明文"
-- =============================================================================

SET NAMES utf8mb4;
USE `reserveflow`;

-- -----------------------------------------------------------------------------
-- 1. 账号：1 管理员 + 2 普通用户（其中 1 个黑名单）
-- -----------------------------------------------------------------------------
INSERT INTO `user`
  (`id`, `username`, `password_hash`, `real_name`, `role`, `credit_score`, `status`, `phone`)
VALUES
  (1, 'admin',
   'pbkdf2_sha256$120000$5GSkhu8Mu1pXdEsbxHRUWA==$hgPTCoY38Pw/PHwT+TzQaNVTvBbmjD8LE9D4f0P8tmU=',
   '张管理', 'ADMIN', 100, 'NORMAL', '13800000001'),
  (2, 'student01',
   'pbkdf2_sha256$120000$Cfu8Frrl2KvjQISedJgrjQ==$tY/AnlMjUEmihe2jf3k6WYieDLy7QDmplKn8MhjPSm0=',
   '李同学', 'USER', 100, 'NORMAL', '13800000002'),
  (3, 'student02',
   'pbkdf2_sha256$120000$Nt5GvQOPkbeoIqp+wsc87w==$3dQLQSCH7d178uU8T5Q1G4KkOKqhYTckgb8kYnKJlPA=',
   '王同学', 'USER', 40, 'BLACKLIST', '13800000003') AS new
ON DUPLICATE KEY UPDATE
  `password_hash` = new.`password_hash`,
  `real_name`     = new.`real_name`,
  `role`          = new.`role`,
  `credit_score`  = new.`credit_score`,
  `status`        = new.`status`,
  `phone`         = new.`phone`;

-- -----------------------------------------------------------------------------
-- 2. 资源：三类各 2 条，覆盖 5 个地点；LAB-002 初始为维护中
-- -----------------------------------------------------------------------------
INSERT INTO `resource`
  (`id`, `code`, `name`, `type`, `status`, `location`, `capacity`, `deposit_amount`, `description`, `owner_admin_id`)
VALUES
  (1, 'LAB-001',   '电子显微镜-01',       'LAB_EQUIPMENT', 'FREE',
   '实验楼A-302', 2, 200.00, '蔡司 EVO10 扫描电镜，需完成安全培训后使用', 1),
  (2, 'LAB-002',   '频谱分析仪-01',       'LAB_EQUIPMENT', 'MAINTENANCE',
   '实验楼A-305', 1, 150.00, '9kHz-3GHz 频谱分析仪，设备校准中暂不开放', 1),
  (3, 'MR-201',    '图书馆三楼小会议室',   'MEETING_ROOM',  'FREE',
   '图书馆3层',   8,   0.00, '配投屏与白板，适合 8 人以内小组讨论', 1),
  (4, 'MR-202',    '图书馆五楼研讨室',     'MEETING_ROOM',  'FREE',
   '图书馆5层',  12,   0.00, '支持远程视频会议，含 2 支全向麦克风', 1),
  (5, 'LOCKER-A03','图书馆储物柜A03',     'LOCKER',        'FREE',
   '图书馆1层',   1,  20.00, '中型格口，可放 A4 书包与笔记本电脑', 1),
  (6, 'LOCKER-B01','体育馆储物柜B01',     'LOCKER',        'FREE',
   '体育馆1层',   1,  20.00, '小型格口，运动器材临时寄存', 1) AS new
ON DUPLICATE KEY UPDATE
  `name`           = new.`name`,
  `type`           = new.`type`,
  `status`         = new.`status`,
  `location`       = new.`location`,
  `capacity`       = new.`capacity`,
  `deposit_amount` = new.`deposit_amount`,
  `description`    = new.`description`,
  `owner_admin_id` = new.`owner_admin_id`;

-- -----------------------------------------------------------------------------
-- 3. 规则配置：4 条示例，条件 → 动作结构完整。P0 只存不执行。
-- -----------------------------------------------------------------------------
INSERT INTO `rule_config`
  (`id`, `rule_code`, `rule_name`, `rule_type`, `condition_json`, `action_json`, `params_json`, `priority`, `enabled`, `remark`)
VALUES
  (1, 'BLACKLIST_REJECT', '黑名单拦截预约', 'CREDIT',
   '{"all":[{"field":"user.status","op":"eq","value":"BLACKLIST"}]}',
   '{"type":"reject","reason":"BLACKLISTED"}',
   '{}', 5, 1, 'P1 生效：黑名单用户拦截一切预约'),

  (2, 'CREDIT_OVERDUE_DEDUCT', '逾期归还扣信用分', 'CREDIT',
   '{"all":[{"field":"reservation.status","op":"eq","value":"DUE_RETURN"},{"field":"now","op":"gt","value":"reservation.end_time"}]}',
   '{"type":"deduct_credit","target":"user"}',
   '{"deductScore":10,"minScore":0}', 10, 1, 'P1 起由规则执行器加载，触发时写 status_log.rule_code'),

  (3, 'RESERVE_MAX_CONCURRENT', '限制同时在约单数', 'RESERVATION',
   '{"all":[{"field":"user.active_reservations","op":"gte","value":3}]}',
   '{"type":"reject","reason":"ACTIVE_LIMIT"}',
   '{"maxActive":3}', 20, 1, 'P1 预约下单前置校验'),

  (4, 'DEPOSIT_FREEZE_RATE', '押金冻结比例', 'DEPOSIT',
   '{"all":[{"field":"resource.type","op":"in","value":["LAB_EQUIPMENT","LOCKER"]}]}',
   '{"type":"freeze_deposit","field":"resource.deposit_amount"}',
   '{"rate":1.0}', 30, 1, '会议室押金为 0，不冻结') AS new
ON DUPLICATE KEY UPDATE
  `rule_name`      = new.`rule_name`,
  `rule_type`      = new.`rule_type`,
  `condition_json` = new.`condition_json`,
  `action_json`    = new.`action_json`,
  `params_json`    = new.`params_json`,
  `priority`       = new.`priority`,
  `enabled`        = new.`enabled`,
  `remark`         = new.`remark`;

-- -----------------------------------------------------------------------------
-- 4. 状态留痕：资源 2（LAB-002）初始为维护中，落一条真实状态迁移
--    显式 id=1 保证幂等（本表无业务唯一键，第二次执行靠主键冲突变成 no-op）
-- -----------------------------------------------------------------------------
INSERT INTO `status_log`
  (`id`, `business_type`, `business_id`, `from_status`, `to_status`, `operator_id`, `reason`, `rule_code`)
VALUES
  (1, 'RESOURCE', 2, 'FREE', 'MAINTENANCE', 1, '设备校准，临时下架', NULL) AS new
ON DUPLICATE KEY UPDATE
  `business_type` = new.`business_type`,
  `business_id`   = new.`business_id`,
  `from_status`   = new.`from_status`,
  `to_status`     = new.`to_status`,
  `operator_id`   = new.`operator_id`,
  `reason`        = new.`reason`,
  `rule_code`     = new.`rule_code`;

-- =============================================================================
-- P0 约定：reservation / reservation_slot / deposit_record / violation_record
--          四张表保持空表（P0 无预约业务）。以下示例仅供 P1 联调时手工执行，
--          默认注释掉，不要取消注释。
--
--   INSERT INTO `reservation`
--     (`reservation_no`,`user_id`,`resource_id`,`start_time`,`end_time`,`status`,`deposit_amount`)
--   VALUES ('RV202601150001', 2, 4, '2026-01-15 09:00:00', '2026-01-15 10:00:00', 'COMPLETED', 0.00);
--   INSERT INTO `reservation_slot` (`reservation_id`,`resource_id`,`slot_date`,`slot_index`)
--   VALUES (1, 4, '2026-01-15', 18), (1, 4, '2026-01-15', 19);
-- =============================================================================

-- 自检：期望 user=3 / resource=6 / rule_config=4 / status_log=1，
--       reservation / reservation_slot / deposit_record / violation_record 均为 0
SELECT 'user'             AS table_name, COUNT(*) AS row_count FROM `user`
UNION ALL SELECT 'resource',           COUNT(*) FROM `resource`
UNION ALL SELECT 'reservation',        COUNT(*) FROM `reservation`
UNION ALL SELECT 'reservation_slot',   COUNT(*) FROM `reservation_slot`
UNION ALL SELECT 'status_log',         COUNT(*) FROM `status_log`
UNION ALL SELECT 'rule_config',        COUNT(*) FROM `rule_config`
UNION ALL SELECT 'deposit_record',     COUNT(*) FROM `deposit_record`
UNION ALL SELECT 'violation_record',   COUNT(*) FROM `violation_record`;
