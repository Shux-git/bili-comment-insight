-- bilinsight 数据库结构（MySQL 8.0）
-- 数据量 1000 条以内用 SQLite 也够，见文末兼容说明
-- 执行：mysql -u root -p < sql/schema.sql

CREATE DATABASE IF NOT EXISTS bilinsight
  DEFAULT CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

USE bilinsight;

-- ---------------------------------------------------------------
-- 1. videos 视频维度表
--    一条视频一行，采集任务的入口
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS videos (
  video_id      VARCHAR(24)  NOT NULL COMMENT 'BVID，如 BV1u9e16YE4q',
  title         VARCHAR(255) NOT NULL,
  up_name       VARCHAR(100) DEFAULT NULL,
  up_mid        VARCHAR(24)  DEFAULT NULL COMMENT 'UP 主 ID',
  pub_time      DATETIME     DEFAULT NULL,
  duration_sec  INT          DEFAULT NULL,
  play_count    INT          DEFAULT 0,
  like_count    INT          DEFAULT 0,
  coin_count    INT          DEFAULT 0,
  collect_count INT          DEFAULT 0,
  share_count   INT          DEFAULT 0,
  comment_count INT          DEFAULT 0 COMMENT '平台显示的总评论数',
  tags          VARCHAR(255) DEFAULT NULL COMMENT '逗号分隔',
  url           VARCHAR(255) DEFAULT NULL,
  collected_at  DATETIME     DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (video_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='视频元数据';

-- ---------------------------------------------------------------
-- 2. comments 评论事实表（核心表）
--    parent_id 为空是一级评论，非空是楼中楼回复
--    user_id_hash 存脱敏后的哈希，绝不存原始 UID
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comments (
  comment_id      VARCHAR(32)  NOT NULL COMMENT '平台评论 ID',
  video_id        VARCHAR(24)  NOT NULL,
  parent_id       VARCHAR(32)  DEFAULT NULL COMMENT '二级评论指向父评论',
  user_id_hash    CHAR(16)     DEFAULT NULL COMMENT 'UID 哈希前16位，用于识别刷屏',
  user_name       VARCHAR(80)  DEFAULT NULL COMMENT '昵称脱敏，如 "用***户"',
  content         TEXT         NOT NULL,
  like_count      INT          DEFAULT 0,
  reply_count     INT          DEFAULT 0,
  ip_location     VARCHAR(40)  DEFAULT NULL COMMENT '如 "IP属地：广东"，可空',
  publish_time    DATETIME     DEFAULT NULL,
  floor_no        INT          DEFAULT NULL COMMENT '楼层号',
  -- 以下为加工字段，采集时为空，NLP 阶段回填
  sentiment_label VARCHAR(8)   DEFAULT NULL COMMENT 'pos/neg/neu/mix',
  sentiment_score DECIMAL(4,3) DEFAULT NULL COMMENT '0~1 置信度或极性强度',
  aspect_topic    VARCHAR(60)  DEFAULT NULL COMMENT '细粒度维度：内容/画质/口音/节奏…',
  topic_id        INT          DEFAULT NULL COMMENT '聚类后归属话题',
  is_valid        TINYINT      NOT NULL DEFAULT 1 COMMENT '0=广告/灌水/过短/重复',
  invalid_reason  VARCHAR(40)  DEFAULT NULL,
  content_hash    CHAR(32)     DEFAULT NULL COMMENT 'md5(去符号后正文)，用于去重',
  created_at      DATETIME     DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (comment_id),
  KEY idx_video_time (video_id, publish_time),
  KEY idx_sentiment (sentiment_label),
  KEY idx_topic (topic_id),
  KEY idx_hash (content_hash),
  KEY idx_user (user_id_hash)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='评论明细';

-- ---------------------------------------------------------------
-- 3. comment_topics 聚类话题表
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comment_topics (
  topic_id       INT AUTO_INCREMENT PRIMARY KEY,
  run_id         VARCHAR(20)  NOT NULL COMMENT '一次聚类运行的批次号',
  topic_name     VARCHAR(60)  NOT NULL COMMENT '人工命名，如 "画质糊"',
  keywords       VARCHAR(255) DEFAULT NULL COMMENT '代表词，逗号分隔',
  size           INT          NOT NULL DEFAULT 0 COMMENT '归入该话题的评论数',
  neg_rate       DECIMAL(4,3) DEFAULT NULL COMMENT '该话题内负面占比',
  sample_comment TEXT         DEFAULT NULL COMMENT '一条代表评论，便于核查',
  created_at     DATETIME     DEFAULT CURRENT_TIMESTAMP,
  KEY idx_run (run_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='评论主题聚类结果';

-- ---------------------------------------------------------------
-- 4. crawl_tasks 采集任务表（可追溯，面试很吃这套）
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crawl_tasks (
  task_id       VARCHAR(20)  NOT NULL,
  platform      VARCHAR(20)  NOT NULL DEFAULT 'bilibili',
  target        VARCHAR(120) NOT NULL COMMENT '关键词或视频 ID',
  mode          VARCHAR(20)  NOT NULL COMMENT 'search/detail',
  target_count  INT          DEFAULT 0,
  actual_count  INT          DEFAULT 0,
  status        VARCHAR(12)  NOT NULL DEFAULT 'running' COMMENT 'running/done/failed',
  started_at    DATETIME     DEFAULT CURRENT_TIMESTAMP,
  finished_at   DATETIME     DEFAULT NULL,
  error_msg     VARCHAR(255) DEFAULT NULL,
  note          VARCHAR(255) DEFAULT NULL COMMENT '频率设置为多少、是否触发风控',
  PRIMARY KEY (task_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='采集任务日志';

-- ---------------------------------------------------------------
-- 5. metrics_snapshot 指标快照（给看板和报告用）
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS metrics_snapshot (
  snapshot_date  DATE         NOT NULL,
  video_id       VARCHAR(24)  NOT NULL,
  total_comments INT          DEFAULT 0,
  valid_comments INT          DEFAULT 0,
  neg_rate       DECIMAL(5,3) DEFAULT NULL,
  pos_rate       DECIMAL(5,3) DEFAULT NULL,
  top_neg_topic  VARCHAR(60)  DEFAULT NULL,
  avg_length     DECIMAL(6,1) DEFAULT NULL COMMENT '有效评论平均字数',
  PRIMARY KEY (snapshot_date, video_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='每日指标快照';

-- ---------------------------------------------------------------
-- 6. 视图（跑 SQL 作业、做看板直接用）
-- ---------------------------------------------------------------
CREATE OR REPLACE VIEW v_video_summary AS
SELECT
  v.video_id,
  v.title,
  v.up_name,
  COUNT(c.comment_id)                                   AS total_comments,
  SUM(CASE WHEN c.is_valid = 1 THEN 1 ELSE 0 END)       AS valid_comments,
  ROUND(SUM(CASE WHEN c.sentiment_label = 'neg'
                 AND c.is_valid = 1 THEN 1 ELSE 0 END)
        / NULLIF(SUM(CASE WHEN c.is_valid = 1 THEN 1 ELSE 0 END), 0), 3) AS neg_rate,
  ROUND(AVG(CASE WHEN c.is_valid = 1 THEN CHAR_LENGTH(c.content) END), 1) AS avg_len
FROM videos v
LEFT JOIN comments c ON c.video_id = v.video_id
GROUP BY v.video_id, v.title, v.up_name;

CREATE OR REPLACE VIEW v_daily_trend AS
SELECT
  DATE(c.publish_time) AS d,
  COUNT(*)             AS n,
  ROUND(SUM(CASE WHEN c.sentiment_label = 'neg' THEN 1 ELSE 0 END)
        / COUNT(*), 3) AS neg_rate
FROM comments c
WHERE c.is_valid = 1 AND c.publish_time IS NOT NULL
GROUP BY DATE(c.publish_time)
ORDER BY d;

-- ---------------------------------------------------------------
-- SQLite 兼容说明
--   MySQL 专有语法需要替换的只有三处：
--   1) 去掉 ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
--   2) INT AUTO_INCREMENT PRIMARY KEY → INTEGER PRIMARY KEY AUTOINCREMENT
--   3) DECIMAL(4,3) 可保留（SQLite 会当 NUMERIC 处理）
--   4) 视图的 CREATE OR REPLACE 改为 DROP VIEW IF EXISTS + CREATE VIEW
--  其余 DDL 与 DML 两边可直接复用。
-- ---------------------------------------------------------------
