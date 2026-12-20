-- =============================================================================
-- ReserveFlow P6 · 增量脚本（**不改结构，仅同步列注释**）
-- 文件：sql/06_p6_alter.sql
-- 目标：MySQL 8.0.46  |  库 reserveflow
-- 前置：01 / 02 / 03 / 04 / 05 均已执行
--
-- 背景：P6 新增 user.status 的两个取值 PENDING（待审核）/ REJECTED（审核未通过）。
--   status 列是 VARCHAR(16) NOT NULL DEFAULT 'NORMAL' 且**没有 CHECK 约束**
--   → 新取值天然可存，**不需要任何结构性 DDL**。
--   本脚本只把列注释更新为完整取值集合，便于后来者查 schema 时不用翻代码。
--
-- 幂等性：MODIFY COLUMN 表达的是「定义为目标状态」而非「追加」，
--         重复执行结果完全一致（不会报错、不会叠加）。
--         注意必须写全 NOT NULL / DEFAULT，否则会把它们改掉。
--
-- 执行：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/06_p6_alter.sql
-- =============================================================================

SET NAMES utf8mb4;
USE `reserveflow`;

ALTER TABLE `user`
  MODIFY COLUMN `status` VARCHAR(16) NOT NULL DEFAULT 'NORMAL'
  COMMENT 'NORMAL 正常 / BLACKLIST 黑名单（可登录不可预约）/ DISABLED 已停用（不可登录）/ PENDING 待审核（不可登录）/ REJECTED 审核未通过（可重新注册）';

-- -----------------------------------------------------------------------------
-- 可选：演示用「待审核」账号（默认注释掉）
--   验收时后台「待审核」列表一进来就有内容，便于演示；
--   但验收人手工注册的账号也会留在库里，两条会互相干扰 —— 按需取消注释。
--   密码同 admin：Admin@123456（哈希与 02_seed.sql 一致，已实测 verifyPassword 通过）
-- -----------------------------------------------------------------------------
-- INSERT INTO `user` (`id`,`username`,`password_hash`,`real_name`,`role`,`credit_score`,`status`,`phone`)
-- VALUES (4,'2023110101',
--  'pbkdf2_sha256$120000$5GSkhu8Mu1pXdEsbxHRUWA==$hgPTCoY38Pw/PHwT+TzQaNVTvBbmjD8LE9D4f0P8tmU=',
--  '待审核同学','USER',100,'PENDING','')
-- ON DUPLICATE KEY UPDATE `status` = 'PENDING';

-- =============================================================================
-- 自检：应看到现有状态分布（当前库里应只有 NORMAL / BLACKLIST）
-- =============================================================================
SELECT `status`, COUNT(*) AS n
  FROM `user`
 GROUP BY `status`
 ORDER BY `status`;

SELECT column_type, is_nullable, column_default, column_comment
  FROM information_schema.columns
 WHERE table_schema = 'reserveflow' AND table_name = 'user' AND column_name = 'status';
