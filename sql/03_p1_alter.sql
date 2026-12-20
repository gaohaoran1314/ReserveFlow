-- =============================================================================
-- ReserveFlow P1 · 增量脚本（只加索引，不加字段，不动 01_schema.sql）
-- 文件：sql/03_p1_alter.sql
-- 目标：MySQL 8.0.46  |  库 reserveflow
--
-- 设计说明（为什么只加两个索引、不加任何字段）：
--   1) P1 需要的「取消/驳回原因」「审核人」「审核时间」全部已由 status_log 承载：
--      status_log.operator_id 记录审核管理员，status_log.reason 记录原因，
--      status_log.from_status/to_status 记录前后态。
--      在 reservation 上再加同义列会造成两份真相，故不加。
--   2) 两个索引解决 P1 的两条高频查询：
--      - 我的预约列表：WHERE user_id=? ORDER BY created_at DESC  → idx_reservation_user_created
--      - 资源状态收敛：WHERE resource_id=? AND status IN (...)   → idx_reservation_resource_status
--      - 按下查占用：WHERE resource_id=? AND slot_date=?          → 已由
--        uk_slot_resource_date_index(resource_id, slot_date, slot_index) 最左前缀覆盖，无需新增。
--
-- 幂等性：MySQL 8.0 不支持 ADD INDEX IF NOT EXISTS，本脚本用
--         information_schema 判断 + 动态 SQL，**可重复执行**。
--
-- 执行：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/03_p1_alter.sql
-- =============================================================================

SET NAMES utf8mb4;
USE `reserveflow`;

-- -----------------------------------------------------------------------------
-- 1. 我的预约列表：user_id + created_at
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema = 'reserveflow'
                   AND table_name   = 'reservation'
                   AND index_name   = 'idx_reservation_user_created');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `reservation` ADD KEY `idx_reservation_user_created` (`user_id`, `created_at`)',
    'SELECT ''skip: idx_reservation_user_created 已存在'' AS note');
PREPARE s1 FROM @ddl; EXECUTE s1; DEALLOCATE PREPARE s1;

-- -----------------------------------------------------------------------------
-- 2. 资源状态收敛 / 资源维度查有效预约：resource_id + status
-- -----------------------------------------------------------------------------
SET @exists := (SELECT COUNT(*) FROM information_schema.statistics
                 WHERE table_schema = 'reserveflow'
                   AND table_name   = 'reservation'
                   AND index_name   = 'idx_reservation_resource_status');
SET @ddl := IF(@exists = 0,
    'ALTER TABLE `reservation` ADD KEY `idx_reservation_resource_status` (`resource_id`, `status`)',
    'SELECT ''skip: idx_reservation_resource_status 已存在'' AS note');
PREPARE s2 FROM @ddl; EXECUTE s2; DEALLOCATE PREPARE s2;

-- =============================================================================
-- 自检：期望两个新索引都在，且 reservation 字段数仍为 11（没有多出同义列）
-- =============================================================================
SELECT index_name, GROUP_CONCAT(column_name ORDER BY seq_in_index) AS cols
  FROM information_schema.statistics
 WHERE table_schema = 'reserveflow'
   AND table_name   = 'reservation'
 GROUP BY index_name
 ORDER BY index_name;

SELECT COUNT(*) AS reservation_column_count
  FROM information_schema.columns
 WHERE table_schema = 'reserveflow' AND table_name = 'reservation';
