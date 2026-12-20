-- =============================================================================
-- ReserveFlow P0 · 数据库结构脚本
-- 文件：sql/01_schema.sql
-- 目标：MySQL 8.0.46  |  utf8mb4 / utf8mb4_0900_ai_ci  |  InnoDB
-- 说明：本脚本用于「从零重建」开发库，会先 DROP 再 CREATE，**会清空数据**。
--       生产 / 已有数据的环境请勿执行本脚本，改用增量迁移。
--
-- 执行方式（Windows cmd / bash 均可）：
--   "C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe" \
--       -h 127.0.0.1 -P 3306 -u rf -p --default-character-set=utf8mb4 \
--       < sql/01_schema.sql
--   （--default-character-set=utf8mb4 必须带，否则中文注释与种子数据会乱码）
--
-- 包含：8 张表 + 主键 / 唯一索引 / 普通索引 / 外键 / CHECK 约束
-- 不含：任何业务逻辑（状态机、预约流转、规则执行均属 P1-P3，P0 只建表）
-- =============================================================================

SET NAMES utf8mb4;

-- -----------------------------------------------------------------------------
-- 0. 从零重建
-- -----------------------------------------------------------------------------
DROP DATABASE IF EXISTS `reserveflow`;
CREATE DATABASE `reserveflow`
  DEFAULT CHARACTER SET utf8mb4
  DEFAULT COLLATE utf8mb4_0900_ai_ci;
USE `reserveflow`;

-- -----------------------------------------------------------------------------
-- 1. user —— 账号与身份
-- -----------------------------------------------------------------------------
CREATE TABLE `user` (
  `id`            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                  COMMENT '主键',
  `username`      VARCHAR(64)     NOT NULL                                 COMMENT '登录名，全局唯一',
  `password_hash` VARCHAR(255)    NOT NULL                                 COMMENT 'pbkdf2_sha256$iter$b64salt$b64hash，不存明文',
  `real_name`     VARCHAR(64)     NOT NULL DEFAULT ''                      COMMENT '真实姓名',
  `role`          VARCHAR(16)     NOT NULL DEFAULT 'USER'                  COMMENT 'USER / ADMIN',
  `credit_score`  INT             NOT NULL DEFAULT 100                     COMMENT '信用分，初始 100，P1 起按违约扣减',
  `status`        VARCHAR(16)     NOT NULL DEFAULT 'NORMAL'                COMMENT 'NORMAL / BLACKLIST / DISABLED，黑名单拦截一切预约',
  `phone`         VARCHAR(32)     NOT NULL DEFAULT ''                      COMMENT '手机号',
  `created_at`    DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP       COMMENT '创建时间',
  `updated_at`    DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_user_username` (`username`),
  KEY `idx_user_status` (`status`),
  KEY `idx_user_role` (`role`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='账号与身份';

-- -----------------------------------------------------------------------------
-- 2. resource —— 资源档案
--    code 全局唯一且**永久不复用**（D-10）：逻辑删除后不得再用同一编号建档。
-- -----------------------------------------------------------------------------
CREATE TABLE `resource` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `code`           VARCHAR(64)     NOT NULL                                COMMENT '资源编号，管理员人工填写，全局唯一且永久不复用（LAB-001 / MR-201 / LOCKER-A03）',
  `name`           VARCHAR(128)    NOT NULL                                COMMENT '资源名称',
  `type`           VARCHAR(32)     NOT NULL                                COMMENT 'LAB_EQUIPMENT / MEETING_ROOM / LOCKER',
  `status`         VARCHAR(32)     NOT NULL DEFAULT 'FREE'                 COMMENT '资源状态，P0 仅允许写 FREE / MAINTENANCE',
  `location`       VARCHAR(128)    NOT NULL DEFAULT ''                     COMMENT '地点，用于检索',
  `capacity`       INT UNSIGNED    NOT NULL DEFAULT 1                      COMMENT '容量：会议室座位数 / 储物柜格口数 / 仪器同时可供人数',
  `deposit_amount` DECIMAL(10,2)   NOT NULL DEFAULT 0.00                   COMMENT '押金金额，会议室为 0',
  `description`    VARCHAR(512)    NOT NULL DEFAULT ''                     COMMENT '描述，参与关键词检索',
  `owner_admin_id` BIGINT UNSIGNED NULL                                    COMMENT '负责管理员 user.id',
  `version`        INT UNSIGNED    NOT NULL DEFAULT 0                      COMMENT '乐观锁预留，P1 启用',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '创建时间',
  `updated_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  `deleted_at`     DATETIME        NULL                                    COMMENT '逻辑删除时间，NULL 表示未删除',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_resource_code` (`code`),
  KEY `idx_resource_type_status` (`type`, `status`),
  KEY `idx_resource_location` (`location`),
  KEY `idx_resource_deleted` (`deleted_at`),
  KEY `idx_resource_owner` (`owner_admin_id`),
  CONSTRAINT `fk_resource_owner` FOREIGN KEY (`owner_admin_id`) REFERENCES `user` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='资源档案';

-- -----------------------------------------------------------------------------
-- 3. reservation —— 预约单据主表（P0 只建表，不产生业务数据）
-- -----------------------------------------------------------------------------
CREATE TABLE `reservation` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `reservation_no` VARCHAR(48)     NOT NULL                                COMMENT '业务单号，对外展示，规则 RV+yyyyMMdd+4位流水（D-11）',
  `user_id`        BIGINT UNSIGNED NOT NULL                                COMMENT '预约人 user.id',
  `resource_id`    BIGINT UNSIGNED NOT NULL                                COMMENT '预约对象 resource.id',
  `start_time`     DATETIME        NOT NULL                                COMMENT '使用开始时间',
  `end_time`       DATETIME        NOT NULL                                COMMENT '使用结束时间',
  `status`         VARCHAR(32)     NOT NULL DEFAULT 'PENDING_REVIEW'       COMMENT 'PENDING_REVIEW/LOCKED/IN_USE/DUE_RETURN/RETURN_CHECK/COMPLETED/CANCELLED/REJECTED',
  `deposit_amount` DECIMAL(10,2)   NOT NULL DEFAULT 0.00                   COMMENT '本次冻结押金快照',
  `remark`         VARCHAR(255)    NOT NULL DEFAULT ''                     COMMENT '备注',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '下单时间',
  `updated_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_reservation_no` (`reservation_no`),
  KEY `idx_reservation_user` (`user_id`, `status`),
  KEY `idx_reservation_resource_time` (`resource_id`, `start_time`, `end_time`),
  KEY `idx_reservation_status` (`status`),
  CONSTRAINT `fk_reservation_user`     FOREIGN KEY (`user_id`)     REFERENCES `user` (`id`),
  CONSTRAINT `fk_reservation_resource` FOREIGN KEY (`resource_id`) REFERENCES `resource` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='预约单据主表（P0 只建表）';

-- -----------------------------------------------------------------------------
-- 4. reservation_slot —— 时间槽占位（防重叠核心）
--    唯一索引 (resource_id, slot_date, slot_index) 是防超卖的最终兜底：
--    并发下单时插入冲突即代表该半小时已被占用。
-- -----------------------------------------------------------------------------
CREATE TABLE `reservation_slot` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `reservation_id` BIGINT UNSIGNED NOT NULL                                COMMENT '所属预约 reservation.id',
  `resource_id`    BIGINT UNSIGNED NOT NULL                                COMMENT '冗余资源 id，供唯一索引与按日查询使用',
  `slot_date`      DATE            NOT NULL                                COMMENT '占位日期',
  `slot_index`     TINYINT UNSIGNED NOT NULL                               COMMENT '0-47，半小时序号（00:00-00:30 为 0）',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '创建时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_slot_resource_date_index` (`resource_id`, `slot_date`, `slot_index`),
  KEY `idx_slot_reservation` (`reservation_id`),
  KEY `idx_slot_date` (`slot_date`),
  CONSTRAINT `fk_slot_reservation` FOREIGN KEY (`reservation_id`) REFERENCES `reservation` (`id`),
  CONSTRAINT `fk_slot_resource`    FOREIGN KEY (`resource_id`)    REFERENCES `resource` (`id`),
  CONSTRAINT `ck_slot_index` CHECK (`slot_index` BETWEEN 0 AND 47)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='时间槽占位（防重叠核心）';

-- -----------------------------------------------------------------------------
-- 5. status_log —— 状态变更留痕
--    写入口径（D-13）：只有「真实状态迁移」才写本表；
--    新增/修改这类无状态变化的写操作只写应用日志 AUDIT 行。
--    reason 存自由文本，rule_code 存规则引擎编码（P1 规则触发时填写，手工操作为 NULL）。
-- -----------------------------------------------------------------------------
CREATE TABLE `status_log` (
  `id`            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                  COMMENT '主键',
  `business_type` VARCHAR(32)     NOT NULL                                 COMMENT 'RESOURCE / RESERVATION',
  `business_id`   BIGINT UNSIGNED NOT NULL                                 COMMENT '被变更对象主键',
  `from_status`   VARCHAR(32)     NOT NULL DEFAULT ''                      COMMENT '变更前状态，创建场景为空串',
  `to_status`     VARCHAR(32)     NOT NULL DEFAULT ''                      COMMENT '变更后状态',
  `operator_id`   BIGINT UNSIGNED NULL                                     COMMENT '操作人 user.id',
  `reason`        VARCHAR(255)    NOT NULL DEFAULT ''                      COMMENT '变更原因，自由文本（如「设备校准，临时下架」）',
  `rule_code`     VARCHAR(64)     NULL                                     COMMENT '触发的规则编码 rule_config.rule_code；手工操作为 NULL（D-12）',
  `created_at`    DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP       COMMENT '发生时间',
  PRIMARY KEY (`id`),
  KEY `idx_status_log_biz` (`business_type`, `business_id`, `created_at`),
  KEY `idx_status_log_operator` (`operator_id`, `created_at`),
  KEY `idx_status_log_rule` (`rule_code`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='状态变更留痕';

-- -----------------------------------------------------------------------------
-- 6. rule_config —— 规则配置（可配置规则引擎的存储底座）
--    P0 只建表与种子数据，执行器在 P1 接入；禁止把规则写成硬编码分支。
-- -----------------------------------------------------------------------------
CREATE TABLE `rule_config` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `rule_code`      VARCHAR(64)     NOT NULL                                COMMENT '规则唯一编码',
  `rule_name`      VARCHAR(128)    NOT NULL DEFAULT ''                     COMMENT '规则名称',
  `rule_type`      VARCHAR(32)     NOT NULL                                COMMENT 'CREDIT / RESERVATION / DEPOSIT',
  `condition_json` JSON            NOT NULL                                COMMENT '触发条件表达式',
  `action_json`    JSON            NOT NULL                                COMMENT '命中后执行动作',
  `params_json`    JSON            NULL                                     COMMENT '动作参数：扣分值、最大同时预约数等',
  `priority`       INT             NOT NULL DEFAULT 100                    COMMENT '优先级，小者优先',
  `enabled`        TINYINT UNSIGNED NOT NULL DEFAULT 1                     COMMENT '是否生效：1 生效 / 0 停用',
  `remark`         VARCHAR(255)    NOT NULL DEFAULT ''                     COMMENT '备注',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '创建时间',
  `updated_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_rule_code` (`rule_code`),
  KEY `idx_rule_type_enabled` (`rule_type`, `enabled`, `priority`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='规则配置（P0 只建表）';

-- -----------------------------------------------------------------------------
-- 7. deposit_record —— 押金流水（P0 只建表，不产生业务流水）
-- -----------------------------------------------------------------------------
CREATE TABLE `deposit_record` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `reservation_id` BIGINT UNSIGNED NOT NULL                                COMMENT '归属预约 reservation.id',
  `user_id`        BIGINT UNSIGNED NOT NULL                                COMMENT '归属用户 user.id',
  `amount`         DECIMAL(10,2)   NOT NULL                                COMMENT '金额',
  `record_type`    VARCHAR(16)     NOT NULL                                COMMENT 'FREEZE 冻结 / DEDUCT 扣减 / REFUND 退还',
  `status`         VARCHAR(16)     NOT NULL DEFAULT 'PENDING'              COMMENT 'PENDING / SUCCESS / FAILED',
  `transaction_no` VARCHAR(64)     NOT NULL                                COMMENT '幂等流水号',
  `remark`         VARCHAR(255)    NOT NULL DEFAULT ''                     COMMENT '备注',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '创建时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_deposit_txn` (`transaction_no`),
  KEY `idx_deposit_reservation` (`reservation_id`),
  KEY `idx_deposit_user` (`user_id`, `record_type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='押金流水（P0 只建表）';

-- -----------------------------------------------------------------------------
-- 8. violation_record —— 违约记录（信用分与黑名单的数据来源，P0 只建表）
-- -----------------------------------------------------------------------------
CREATE TABLE `violation_record` (
  `id`             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT                 COMMENT '主键',
  `user_id`        BIGINT UNSIGNED NOT NULL                                COMMENT '违约人 user.id',
  `reservation_id` BIGINT UNSIGNED NULL                                    COMMENT '关联单据 reservation.id',
  `violation_type` VARCHAR(32)     NOT NULL                                COMMENT 'OVERDUE 逾期归还 / DAMAGE 损坏 / NO_SHOW 爽约',
  `deduct_score`   INT             NOT NULL DEFAULT 0                      COMMENT '本次扣减信用分',
  `operator_id`    BIGINT UNSIGNED NULL                                    COMMENT '认定管理员 user.id',
  `remark`         VARCHAR(255)    NOT NULL DEFAULT ''                     COMMENT '说明',
  `created_at`     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP      COMMENT '创建时间',
  PRIMARY KEY (`id`),
  KEY `idx_violation_user` (`user_id`, `created_at`),
  KEY `idx_violation_reservation` (`reservation_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='违约记录（P0 只建表）';

-- =============================================================================
-- 自检（只读，不影响建表结果）。期望 table_count = 8。
-- =============================================================================
SELECT COUNT(*) AS table_count
  FROM information_schema.tables
 WHERE table_schema = 'reserveflow' AND table_type = 'BASE TABLE';

SELECT table_name, constraint_name, constraint_type
  FROM information_schema.table_constraints
 WHERE table_schema = 'reserveflow'
   AND constraint_type IN ('UNIQUE', 'FOREIGN KEY', 'CHECK')
 ORDER BY table_name, constraint_type, constraint_name;
