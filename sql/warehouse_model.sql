-- bilinsight 维度模型 + ODS/DWD/DWS/ADS 分层 DDL（MySQL 8.0）
-- 说明：这是对 sql/schema.sql 的升级草案；先建维度与事实表，再用 ETL SQL 从 ODS/现有表灌数。
-- 不删除原表；若已在 bilinsight 库执行，直接运行本文件即可新增对象。
-- 执行：mysql -u root -p bilinsight < sql/warehouse_model.sql

SET NAMES utf8mb4;

-- =====================================================================
-- 0. ODS 原始层：原样落库，只追加，不改值
-- =====================================================================
CREATE TABLE IF NOT EXISTS ods_comment_raw (
  batch_id               VARCHAR(32)  NOT NULL COMMENT '一次采集/导入批次',
  row_no                 INT          NOT NULL COMMENT '文件内行号',
  raw_comment_id         VARCHAR(32)  DEFAULT NULL,
  raw_parent_id          VARCHAR(32)  DEFAULT NULL,
  raw_video_id           VARCHAR(32)  DEFAULT NULL,
  raw_nickname           VARCHAR(120) DEFAULT NULL,
  raw_content            TEXT         DEFAULT NULL,
  raw_like_count         VARCHAR(32)  DEFAULT NULL,
  raw_sub_comment_count  VARCHAR(32)  DEFAULT NULL,
  raw_create_time        VARCHAR(64)  DEFAULT NULL,
  raw_ip_location        VARCHAR(80)  DEFAULT NULL,
  loaded_at              DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (batch_id, row_no),
  KEY idx_ods_comment_video (raw_video_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='ODS-评论原始数据';

CREATE TABLE IF NOT EXISTS ods_video_raw (
  batch_id               VARCHAR(32)  NOT NULL,
  video_id               VARCHAR(32)  NOT NULL,
  title                  VARCHAR(255) DEFAULT NULL,
  up_name                VARCHAR(100) DEFAULT NULL,
  up_mid                 VARCHAR(24)  DEFAULT NULL,
  pub_time_raw           VARCHAR(64)  DEFAULT NULL,
  duration_raw           VARCHAR(32)  DEFAULT NULL,
  play_count_raw         VARCHAR(32)  DEFAULT NULL,
  like_count_raw         VARCHAR(32)  DEFAULT NULL,
  coin_count_raw         VARCHAR(32)  DEFAULT NULL,
  collect_count_raw      VARCHAR(32)  DEFAULT NULL,
  share_count_raw        VARCHAR(32)  DEFAULT NULL,
  comment_count_raw      VARCHAR(32)  DEFAULT NULL,
  tags_raw               VARCHAR(255) DEFAULT NULL,
  url                    VARCHAR(255) DEFAULT NULL,
  collected_at_raw       VARCHAR(64)  DEFAULT NULL,
  loaded_at              DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (batch_id, video_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='ODS-视频原始数据';

CREATE TABLE IF NOT EXISTS ods_crawl_task_raw (
  batch_id               VARCHAR(32)  NOT NULL,
  task_id                VARCHAR(32)  NOT NULL,
  platform               VARCHAR(20)  DEFAULT NULL,
  target                 VARCHAR(120) DEFAULT NULL,
  mode                   VARCHAR(20)  DEFAULT NULL,
  target_count_raw       VARCHAR(32)  DEFAULT NULL,
  actual_count_raw       VARCHAR(32)  DEFAULT NULL,
  status                 VARCHAR(20)  DEFAULT NULL,
  started_at_raw         VARCHAR(64)  DEFAULT NULL,
  finished_at_raw        VARCHAR(64)  DEFAULT NULL,
  error_msg              VARCHAR(255) DEFAULT NULL,
  note                   VARCHAR(255) DEFAULT NULL,
  loaded_at              DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (batch_id, task_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='ODS-采集任务原始日志';

-- =====================================================================
-- 1. 维度层：日期 / UP 主 / 视频 / 脱敏用户 / 聚类话题
-- =====================================================================
CREATE TABLE IF NOT EXISTS dim_date (
  date_key      INT      NOT NULL COMMENT 'YYYYMMDD',
  full_date     DATE     NOT NULL,
  year          SMALLINT NOT NULL,
  quarter       TINYINT  NOT NULL,
  month         TINYINT  NOT NULL,
  week_of_year  TINYINT  NOT NULL,
  weekday       TINYINT  NOT NULL COMMENT '1=周一...7=周日',
  is_weekend    TINYINT  NOT NULL DEFAULT 0,
  PRIMARY KEY (date_key),
  UNIQUE KEY uk_dim_date_full (full_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='维度-日期';

CREATE TABLE IF NOT EXISTS dim_up (
  up_key         INT          NOT NULL AUTO_INCREMENT,
  up_mid         VARCHAR(24)  NOT NULL COMMENT 'UP 主业务 ID',
  up_name        VARCHAR(100) DEFAULT NULL,
  first_seen_at  DATETIME     DEFAULT CURRENT_TIMESTAMP,
  updated_at     DATETIME     DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (up_key),
  UNIQUE KEY uk_dim_up_mid (up_mid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='维度-UP 主';

CREATE TABLE IF NOT EXISTS dim_video (
  video_key      INT          NOT NULL AUTO_INCREMENT,
  video_id       VARCHAR(24)  NOT NULL COMMENT 'BVID',
  up_key         INT          DEFAULT NULL,
  title          VARCHAR(255) NOT NULL,
  duration_sec   INT          DEFAULT NULL,
  pub_time       DATETIME     DEFAULT NULL,
  tags           VARCHAR(255) DEFAULT NULL,
  url            VARCHAR(255) DEFAULT NULL,
  collected_at   DATETIME     DEFAULT NULL,
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (video_key),
  UNIQUE KEY uk_dim_video_bvid (video_id),
  KEY idx_dim_video_up (up_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='维度-视频（当前 Type 1；如需保留标题变更再升 SCD2）';

CREATE TABLE IF NOT EXISTS dim_user (
  user_key       BIGINT       NOT NULL AUTO_INCREMENT,
  user_id_hash   CHAR(16)     NOT NULL COMMENT '脱敏 UID 哈希，不存原始 UID',
  first_seen_at  DATETIME     DEFAULT CURRENT_TIMESTAMP,
  last_seen_at   DATETIME     DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_key),
  UNIQUE KEY uk_dim_user_hash (user_id_hash)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='维度-脱敏用户';

CREATE TABLE IF NOT EXISTS dim_topic (
  topic_key           INT          NOT NULL AUTO_INCREMENT,
  run_id              VARCHAR(20)  NOT NULL COMMENT '一次聚类运行批次',
  topic_id            INT          NOT NULL COMMENT '批次内话题编号',
  topic_name          VARCHAR(60)  NOT NULL,
  keywords            VARCHAR(255) DEFAULT NULL,
  clustering_version  VARCHAR(32)  DEFAULT NULL COMMENT '算法/参数版本',
  created_at          DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (topic_key),
  UNIQUE KEY uk_dim_topic_run_topic (run_id, topic_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='维度-聚类话题（按 run_id 版本化）';

-- =====================================================================
-- 2. DWD 事实层：评论 / 细粒度情感 / 视频快照 / 采集任务
-- =====================================================================
CREATE TABLE IF NOT EXISTS dwd_fact_comment (
  comment_id         VARCHAR(32)  NOT NULL COMMENT '平台评论 ID',
  parent_id          VARCHAR(32)  DEFAULT NULL,
  is_root            TINYINT      NOT NULL DEFAULT 1 COMMENT '1=一级评论 0=楼中楼',
  video_key          INT          DEFAULT NULL,
  video_id           VARCHAR(24)  NOT NULL COMMENT 'BVID，保留业务键便于排查',
  up_key             INT          DEFAULT NULL,
  user_key           BIGINT       DEFAULT NULL,
  user_id_hash       CHAR(16)     DEFAULT NULL,
  date_key           INT          NOT NULL COMMENT '评论发布日 YYYYMMDD',
  publish_time       DATETIME     DEFAULT NULL,
  content            TEXT         NOT NULL,
  ip_location        VARCHAR(40)  DEFAULT NULL COMMENT 'IP 属地，退化维度',
  like_count         INT          NOT NULL DEFAULT 0,
  reply_count        INT          NOT NULL DEFAULT 0,
  is_valid           TINYINT      NOT NULL DEFAULT 1,
  invalid_reason     VARCHAR(40)  DEFAULT NULL,
  content_hash       CHAR(32)     DEFAULT NULL,
  topic_key          INT          DEFAULT NULL,
  sentiment_label    VARCHAR(8)   DEFAULT NULL COMMENT 'pos/neg/neu/mix（V0.1 主情感简化）',
  sentiment_score    DECIMAL(4,3) DEFAULT NULL,
  aspect_topic       VARCHAR(60)  DEFAULT NULL COMMENT 'V0.1 主细粒度维度',
  model_version      VARCHAR(32)  DEFAULT NULL,
  created_at         DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (comment_id),
  KEY idx_fact_comment_video_date (video_id, date_key),
  KEY idx_fact_comment_valid_root (is_valid, parent_id, date_key),
  KEY idx_fact_comment_hash (content_hash),
  KEY idx_fact_comment_user (user_id_hash),
  KEY idx_fact_comment_topic (topic_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='DWD-评论明细事实（粒度：1 评论/回复=1 行）';

CREATE TABLE IF NOT EXISTS dwd_fact_comment_sentiment (
  comment_id       VARCHAR(32)  NOT NULL,
  aspect_topic     VARCHAR(60)  NOT NULL,
  model_version    VARCHAR(32)  NOT NULL,
  sentiment_label  VARCHAR(8)   NOT NULL COMMENT 'pos/neg/neu/mix',
  sentiment_score  DECIMAL(4,3) DEFAULT NULL,
  extracted_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (comment_id, aspect_topic, model_version),
  KEY idx_fact_senti_aspect (aspect_topic, sentiment_label)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='DWD-细粒度情感事实（粒度：评论×维度×模型版本）';

CREATE TABLE IF NOT EXISTS fact_video_snapshot (
  snapshot_date_key  INT          NOT NULL COMMENT '快照日 YYYYMMDD',
  video_key          INT          NOT NULL,
  play_count         INT          NOT NULL DEFAULT 0,
  like_count         INT          NOT NULL DEFAULT 0,
  coin_count         INT          NOT NULL DEFAULT 0,
  collect_count      INT          NOT NULL DEFAULT 0,
  share_count        INT          NOT NULL DEFAULT 0,
  comment_count      INT          NOT NULL DEFAULT 0,
  collected_at       DATETIME     DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (snapshot_date_key, video_key),
  KEY idx_video_snapshot_video (video_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='事实-视频指标快照（粒度：日期×视频；累计值跨日不可加）';

CREATE TABLE IF NOT EXISTS fact_crawl_task (
  task_id         VARCHAR(20)  NOT NULL,
  date_key        INT          NOT NULL COMMENT '任务开始日 YYYYMMDD',
  platform        VARCHAR(20)  NOT NULL DEFAULT 'bilibili',
  target          VARCHAR(120) NOT NULL,
  mode            VARCHAR(20)  NOT NULL,
  target_count    INT          NOT NULL DEFAULT 0,
  actual_count    INT          NOT NULL DEFAULT 0,
  status          VARCHAR(12)  NOT NULL DEFAULT 'running',
  started_at      DATETIME     DEFAULT NULL,
  finished_at     DATETIME     DEFAULT NULL,
  duration_sec    INT          DEFAULT NULL,
  error_msg       VARCHAR(255) DEFAULT NULL,
  note            VARCHAR(255) DEFAULT NULL,
  PRIMARY KEY (task_id),
  KEY idx_crawl_task_date (date_key),
  KEY idx_crawl_task_status (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='事实-采集任务过程（粒度：1 任务=1 行）';

-- =====================================================================
-- 3. DWS 汇总层：按日期×视频 / run_id×话题 / 日期×UP 主
-- =====================================================================
CREATE TABLE IF NOT EXISTS dws_video_day_stats (
  stat_date_key        INT          NOT NULL,
  video_key            INT          NOT NULL,
  total_comments       INT          NOT NULL DEFAULT 0,
  valid_comments       INT          NOT NULL DEFAULT 0,
  root_valid_comments  INT          NOT NULL DEFAULT 0 COMMENT '一级有效评论数',
  neg_comments         INT          NOT NULL DEFAULT 0 COMMENT '一级有效且负面',
  pos_comments         INT          NOT NULL DEFAULT 0,
  neg_rate             DECIMAL(5,3) DEFAULT NULL COMMENT 'neg_comments / root_valid_comments',
  pos_rate             DECIMAL(5,3) DEFAULT NULL,
  sum_content_length   BIGINT       NOT NULL DEFAULT 0 COMMENT '有效评论字数合计，用于重算加权平均',
  avg_length           DECIMAL(6,1) DEFAULT NULL,
  updated_at           DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (stat_date_key, video_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='DWS-日期×视频评论口碑汇总';

CREATE TABLE IF NOT EXISTS dws_topic_run_stats (
  run_id                VARCHAR(20)  NOT NULL,
  topic_id              INT          NOT NULL,
  topic_key             INT          DEFAULT NULL,
  comment_count         INT          NOT NULL DEFAULT 0,
  valid_comment_count   INT          NOT NULL DEFAULT 0,
  neg_comment_count     INT          NOT NULL DEFAULT 0,
  neg_rate              DECIMAL(5,3) DEFAULT NULL,
  sample_comment        TEXT         DEFAULT NULL,
  updated_at            DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (run_id, topic_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='DWS-聚类批次×话题汇总';

CREATE TABLE IF NOT EXISTS dws_up_day_stats (
  stat_date_key    INT          NOT NULL,
  up_key           INT          NOT NULL,
  video_count      INT          NOT NULL DEFAULT 0,
  valid_comments   INT          NOT NULL DEFAULT 0,
  neg_comments     INT          NOT NULL DEFAULT 0,
  neg_rate         DECIMAL(5,3) DEFAULT NULL,
  updated_at       DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (stat_date_key, up_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='DWS-日期×UP 主汇总';

-- =====================================================================
-- 4. ADS 应用层：报告 / 看板 / Agent 直接查询的视图
-- =====================================================================
CREATE OR REPLACE VIEW ads_video_summary AS
SELECT
  v.video_id,
  v.title,
  u.up_name,
  SUM(s.total_comments) AS total_comments,
  SUM(s.valid_comments) AS valid_comments,
  SUM(s.root_valid_comments) AS root_valid_comments,
  SUM(s.neg_comments) AS neg_comments,
  ROUND(SUM(s.neg_comments) / NULLIF(SUM(s.root_valid_comments), 0), 3) AS neg_rate,
  ROUND(SUM(s.sum_content_length) / NULLIF(SUM(s.valid_comments), 0), 1) AS avg_length
FROM dim_video v
LEFT JOIN dim_up u ON u.up_key = v.up_key
LEFT JOIN dws_video_day_stats s ON s.video_key = v.video_key
GROUP BY v.video_id, v.title, u.up_name;

CREATE OR REPLACE VIEW ads_daily_trend AS
SELECT
  d.date_key,
  d.full_date,
  SUM(s.total_comments) AS total_comments,
  SUM(s.valid_comments) AS valid_comments,
  SUM(s.root_valid_comments) AS root_valid_comments,
  SUM(s.neg_comments) AS neg_comments,
  ROUND(SUM(s.neg_comments) / NULLIF(SUM(s.root_valid_comments), 0), 3) AS neg_rate
FROM dim_date d
JOIN dws_video_day_stats s ON s.stat_date_key = d.date_key
GROUP BY d.date_key, d.full_date
ORDER BY d.full_date;

CREATE OR REPLACE VIEW ads_topic_rank AS
SELECT
  t.run_id,
  t.topic_id,
  t.topic_name,
  t.keywords,
  s.comment_count,
  s.valid_comment_count,
  s.neg_comment_count,
  s.neg_rate,
  s.sample_comment
FROM dim_topic t
JOIN dws_topic_run_stats s ON s.run_id = t.run_id AND s.topic_id = t.topic_id
ORDER BY s.neg_rate DESC, s.neg_comment_count DESC;

CREATE OR REPLACE VIEW ads_negative_comment_list AS
SELECT
  c.comment_id,
  c.video_id,
  c.publish_time,
  c.content,
  c.aspect_topic,
  c.sentiment_score,
  c.like_count
FROM dwd_fact_comment c
WHERE c.is_valid = 1
  AND c.is_root = 1
  AND c.sentiment_label = 'neg'
  AND c.sentiment_score >= 0.6
ORDER BY c.like_count DESC, c.publish_time DESC;