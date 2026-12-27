-- bilinsight_dw ETL：真实采集的 B 站公开评论 -> ODS -> DWD（含情感）-> DWS -> ADS
-- 执行方式（在项目根目录运行；root 仅用于本地免安装演示实例 127.0.0.1:3307）：
--   mysql --local-infile=1 -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw < sql/etl_load.sql
-- 输入文件：
--   data/raw/comments_raw.csv       （crawl/bilibili_public.py 输出）
--   data/raw/videos_raw.csv         （同上，视频元信息）
--   data/processed/comments_clean.csv（clean.py + nlp/sentiment_backfill.py 输出，含 sentiment_label/score/aspect_topic/model_version）
-- 说明：
--   1) 情感为“餐厅评论 TextCNN 跨域弱标签基线”（model_version=textcnn_best_v2_restaurant_transfer_v1），
--      没有 B 站标注集，不宣称准确率/F1；
--   2) aspect_topic 是关键词规则主关注点，dim_topic 以 run_id='rule_aspect_v1' 版本化，明确不是聚类结果；
--   3) 本脚本可重复执行（先清空目标层/批次再灌数）。

SET NAMES utf8mb4;
SET SESSION sql_mode = 'STRICT_TRANS_TABLES,NO_ENGINE_SUBSTITUTION';
SET @batch_id = 'crawl_20261227';

-- =====================================================================
-- 0. ODS 原始层：原始 CSV 原样落库
-- =====================================================================
DELETE FROM ods_comment_raw WHERE batch_id = @batch_id;
DELETE FROM ods_video_raw WHERE batch_id = @batch_id;

SET @row = 0;
LOAD DATA LOCAL INFILE 'data/raw/comments_raw.csv'
INTO TABLE ods_comment_raw
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\r\n'
IGNORE 1 LINES
(@cid, @pid, @vid, @nick, @content, @like, @sub, @ctime, @ip)
SET batch_id = @batch_id,
    row_no = (@row := @row + 1),
    raw_comment_id = @cid,
    raw_parent_id = NULLIF(@pid, ''),
    raw_video_id = @vid,
    raw_nickname = @nick,
    raw_content = @content,
    raw_like_count = @like,
    raw_sub_comment_count = @sub,
    raw_create_time = @ctime,
    raw_ip_location = @ip;

LOAD DATA LOCAL INFILE 'data/raw/videos_raw.csv'
INTO TABLE ods_video_raw
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\r\n'
IGNORE 1 LINES
(@bvid, @aid, @title, @up_name, @up_mid, @pubdate, @duration, @view, @like, @coin, @favorite, @share, @reply, @url, @collected_at)
SET batch_id = @batch_id,
    video_id = @bvid,
    title = @title,
    up_name = @up_name,
    up_mid = @up_mid,
    pub_time_raw = @pubdate,
    duration_raw = @duration,
    play_count_raw = @view,
    like_count_raw = @like,
    coin_count_raw = @coin,
    collect_count_raw = @favorite,
    share_count_raw = @share,
    comment_count_raw = @reply,
    tags_raw = NULL,
    url = @url,
    collected_at_raw = @collected_at;

-- 清洗/情感回填后的 CSV 进暂存表（类型转换 + 质量校验用；每次重建表结构）
DROP TABLE IF EXISTS stg_comment_clean;
CREATE TABLE stg_comment_clean (
  comment_id      VARCHAR(32)  NOT NULL,
  video_id        VARCHAR(24)  NOT NULL,
  parent_id       VARCHAR(32)  DEFAULT NULL,
  user_id_hash    CHAR(16)     DEFAULT NULL,
  user_name       VARCHAR(120) DEFAULT NULL,
  content         TEXT         NOT NULL,
  like_count      INT          NOT NULL DEFAULT 0,
  reply_count     INT          NOT NULL DEFAULT 0,
  ip_location     VARCHAR(40)  DEFAULT NULL,
  publish_time    DATETIME     DEFAULT NULL,
  is_valid        TINYINT      NOT NULL DEFAULT 1,
  invalid_reason  VARCHAR(40)  DEFAULT NULL,
  content_hash    CHAR(32)     DEFAULT NULL,
  sentiment_label VARCHAR(8)   DEFAULT NULL,
  sentiment_score DECIMAL(4,3) DEFAULT NULL,
  aspect_topic    VARCHAR(60)  DEFAULT NULL,
  model_version   VARCHAR(32)  DEFAULT NULL,
  PRIMARY KEY (comment_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='STG-清洗+情感回填后的评论';

TRUNCATE TABLE stg_comment_clean;

LOAD DATA LOCAL INFILE 'data/processed/comments_clean.csv'
INTO TABLE stg_comment_clean
CHARACTER SET utf8mb4
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\r\n'
IGNORE 1 LINES
(comment_id, video_id, @parent_id, user_id_hash, user_name, content,
 like_count, reply_count, ip_location, publish_time, is_valid, @invalid_reason, content_hash,
 sentiment_label, sentiment_score, aspect_topic, @model_version)
SET parent_id = NULLIF(@parent_id, ''),
    invalid_reason = NULLIF(@invalid_reason, ''),
    model_version = NULLIF(@model_version, '');

-- =====================================================================
-- 1. 维度层
-- =====================================================================
-- 1.1 日期维度：覆盖评论发布日期 + 视频采集日期
INSERT IGNORE INTO dim_date
  (date_key, full_date, year, quarter, month, week_of_year, weekday, is_weekend)
WITH RECURSIVE d AS (
  SELECT MIN(dt) AS dt, MAX(dt) AS max_dt FROM (
    SELECT DATE(MIN(publish_time)) AS dt FROM stg_comment_clean
    UNION ALL
    SELECT DATE(MIN(STR_TO_DATE(collected_at_raw, '%Y-%m-%d %H:%i:%s'))) FROM ods_video_raw WHERE batch_id = @batch_id
    UNION ALL
    SELECT DATE(MAX(publish_time)) FROM stg_comment_clean
    UNION ALL
    SELECT DATE(MAX(STR_TO_DATE(collected_at_raw, '%Y-%m-%d %H:%i:%s'))) FROM ods_video_raw WHERE batch_id = @batch_id
  ) x
  UNION ALL
  SELECT dt + INTERVAL 1 DAY, max_dt FROM d WHERE dt < max_dt
)
SELECT
  CAST(DATE_FORMAT(dt, '%Y%m%d') AS UNSIGNED),
  dt, YEAR(dt), QUARTER(dt), MONTH(dt),
  WEEK(dt, 3), WEEKDAY(dt) + 1,
  IF(WEEKDAY(dt) >= 5, 1, 0)
FROM d
WHERE dt IS NOT NULL;

-- 1.2 UP 主维度：来自 ODS 视频元信息
INSERT INTO dim_up (up_mid, up_name)
SELECT DISTINCT up_mid, up_name
FROM ods_video_raw
WHERE batch_id = @batch_id AND up_mid IS NOT NULL AND up_mid <> ''
ON DUPLICATE KEY UPDATE up_name = VALUES(up_name);

-- 1.3 视频维度：真实标题 / 时长 / 发布时间 / 链接
INSERT INTO dim_video (video_id, up_key, title, duration_sec, pub_time, tags, url, collected_at)
SELECT
  o.video_id,
  u.up_key,
  o.title,
  CAST(o.duration_raw AS UNSIGNED),
  STR_TO_DATE(o.pub_time_raw, '%Y-%m-%d %H:%i:%s'),
  o.tags_raw,
  o.url,
  STR_TO_DATE(o.collected_at_raw, '%Y-%m-%d %H:%i:%s')
FROM ods_video_raw o
JOIN dim_up u ON u.up_mid = o.up_mid
WHERE o.batch_id = @batch_id
ON DUPLICATE KEY UPDATE
  up_key = VALUES(up_key),
  title = VALUES(title),
  duration_sec = VALUES(duration_sec),
  pub_time = VALUES(pub_time),
  url = VALUES(url),
  collected_at = VALUES(collected_at);

-- 1.4 脱敏用户维度：只存 user_id_hash
INSERT INTO dim_user (user_id_hash, first_seen_at, last_seen_at)
SELECT user_id_hash, MIN(publish_time), MAX(publish_time)
FROM stg_comment_clean
WHERE user_id_hash IS NOT NULL AND user_id_hash <> ''
GROUP BY user_id_hash
ON DUPLICATE KEY UPDATE
  first_seen_at = LEAST(first_seen_at, VALUES(first_seen_at)),
  last_seen_at = GREATEST(last_seen_at, VALUES(last_seen_at));

-- 1.5 主题维度：规则关注点版本（run_id=rule_aspect_v1，非聚类）
INSERT INTO dim_topic (run_id, topic_id, topic_name, keywords, clustering_version)
VALUES
  ('rule_aspect_v1', 1, '内容质量', '干货,有用,太水,复读,深度,逻辑,剧情,知识', 'keyword_rules_v1'),
  ('rule_aspect_v1', 2, '表达/字幕', '口音,语速,听不清,字幕,配音,错别字', 'keyword_rules_v1'),
  ('rule_aspect_v1', 3, '画面/剪辑', '画质,糊,剪辑,画面,运镜,特效,配乐', 'keyword_rules_v1'),
  ('rule_aspect_v1', 4, '节奏/时长', '节奏,拖沓,倍速,铺垫,太长,太短', 'keyword_rules_v1'),
  ('rule_aspect_v1', 5, '互动/情感', '笑死,泪目,破防,催更,喜欢,感动,陪伴', 'keyword_rules_v1'),
  ('rule_aspect_v1', 6, '价格/推广', '广告,推广,带货,价格,贵,便宜,性价比', 'keyword_rules_v1'),
  ('rule_aspect_v1', 7, '其他', '未命中上述关键词', 'keyword_rules_v1')
ON DUPLICATE KEY UPDATE
  topic_name = VALUES(topic_name),
  keywords = VALUES(keywords),
  clustering_version = VALUES(clustering_version);

-- =====================================================================
-- 2. DWD 明细事实层
-- =====================================================================
DELETE FROM dwd_fact_comment_sentiment;
DELETE FROM dwd_fact_comment;
DELETE FROM dws_video_day_stats;
DELETE FROM dws_up_day_stats;
DELETE FROM dws_topic_run_stats;
DELETE FROM fact_video_snapshot WHERE snapshot_date_key IN (
  SELECT date_key FROM dim_date WHERE full_date IN (
    SELECT DATE(STR_TO_DATE(collected_at_raw, '%Y-%m-%d %H:%i:%s')) FROM ods_video_raw WHERE batch_id = @batch_id
  )
);

-- 2.1 评论明细事实（含情感弱标签）
INSERT INTO dwd_fact_comment (
  comment_id, parent_id, is_root, video_key, video_id, up_key, user_key,
  user_id_hash, date_key, publish_time, content, ip_location,
  like_count, reply_count, is_valid, invalid_reason, content_hash,
  topic_key, sentiment_label, sentiment_score, aspect_topic, model_version
)
SELECT
  s.comment_id,
  s.parent_id,
  IF(s.parent_id IS NULL, 1, 0),
  v.video_key,
  s.video_id,
  v.up_key,
  u.user_key,
  s.user_id_hash,
  CAST(DATE_FORMAT(s.publish_time, '%Y%m%d') AS UNSIGNED),
  s.publish_time,
  s.content,
  s.ip_location,
  s.like_count,
  s.reply_count,
  s.is_valid,
  s.invalid_reason,
  s.content_hash,
  t.topic_key,
  s.sentiment_label,
  s.sentiment_score,
  s.aspect_topic,
  s.model_version
FROM stg_comment_clean s
LEFT JOIN dim_video v ON v.video_id = s.video_id
LEFT JOIN dim_user u ON u.user_id_hash = s.user_id_hash
LEFT JOIN dim_topic t ON t.run_id = 'rule_aspect_v1' AND t.topic_name = s.aspect_topic;

-- 2.2 细粒度情感事实（V0.1：一条评论 × 主关注点 × 模型版本）
INSERT IGNORE INTO dwd_fact_comment_sentiment (
  comment_id, aspect_topic, model_version, sentiment_label, sentiment_score
)
SELECT comment_id, COALESCE(aspect_topic, '其他'), model_version, sentiment_label, sentiment_score
FROM dwd_fact_comment
WHERE sentiment_label IS NOT NULL AND model_version IS NOT NULL;

-- 2.3 视频指标快照（采集日 × 视频，平台累计值）
INSERT INTO fact_video_snapshot (
  snapshot_date_key, video_key, play_count, like_count, coin_count,
  collect_count, share_count, comment_count, collected_at
)
SELECT
  CAST(DATE_FORMAT(STR_TO_DATE(o.collected_at_raw, '%Y-%m-%d %H:%i:%s'), '%Y%m%d') AS UNSIGNED),
  v.video_key,
  CAST(o.play_count_raw AS UNSIGNED),
  CAST(o.like_count_raw AS UNSIGNED),
  CAST(o.coin_count_raw AS UNSIGNED),
  CAST(o.collect_count_raw AS UNSIGNED),
  CAST(o.share_count_raw AS UNSIGNED),
  CAST(o.comment_count_raw AS UNSIGNED),
  STR_TO_DATE(o.collected_at_raw, '%Y-%m-%d %H:%i:%s')
FROM ods_video_raw o
JOIN dim_video v ON v.video_id = o.video_id
WHERE o.batch_id = @batch_id
ON DUPLICATE KEY UPDATE
  play_count = VALUES(play_count),
  like_count = VALUES(like_count),
  coin_count = VALUES(coin_count),
  collect_count = VALUES(collect_count),
  share_count = VALUES(share_count),
  comment_count = VALUES(comment_count),
  collected_at = VALUES(collected_at);

-- =====================================================================
-- 3. DWS 汇总层（保留分子分母；负面口径：一级有效且 neg 且 score>=0.6）
-- =====================================================================
INSERT INTO dws_video_day_stats (
  stat_date_key, video_key, total_comments, valid_comments, root_valid_comments,
  neg_comments, pos_comments, neg_rate, pos_rate, sum_content_length, avg_length
)
SELECT
  c.date_key,
  c.video_key,
  COUNT(*),
  SUM(c.is_valid = 1),
  SUM(c.is_valid = 1 AND c.is_root = 1),
  SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6),
  SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'pos' AND c.sentiment_score >= 0.6),
  ROUND(
    SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6)
    / NULLIF(SUM(c.is_valid = 1 AND c.is_root = 1), 0), 3
  ),
  ROUND(
    SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'pos' AND c.sentiment_score >= 0.6)
    / NULLIF(SUM(c.is_valid = 1 AND c.is_root = 1), 0), 3
  ),
  SUM(CASE WHEN c.is_valid = 1 THEN CHAR_LENGTH(c.content) ELSE 0 END),
  ROUND(
    SUM(CASE WHEN c.is_valid = 1 THEN CHAR_LENGTH(c.content) ELSE 0 END)
    / NULLIF(SUM(c.is_valid = 1), 0), 1
  )
FROM dwd_fact_comment c
JOIN dim_video v ON v.video_key = c.video_key
WHERE c.date_key IS NOT NULL
GROUP BY c.date_key, c.video_key;

INSERT INTO dws_up_day_stats (
  stat_date_key, up_key, video_count, valid_comments, neg_comments, neg_rate
)
SELECT
  c.date_key,
  c.up_key,
  COUNT(DISTINCT c.video_key),
  SUM(c.is_valid = 1),
  SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6),
  ROUND(
    SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6)
    / NULLIF(SUM(c.is_valid = 1), 0), 3
  )
FROM dwd_fact_comment c
WHERE c.up_key IS NOT NULL AND c.date_key IS NOT NULL
GROUP BY c.date_key, c.up_key;

INSERT INTO dws_topic_run_stats (
  run_id, topic_id, topic_key, comment_count, valid_comment_count,
  neg_comment_count, neg_rate, sample_comment
)
SELECT
  t.run_id,
  t.topic_id,
  t.topic_key,
  COUNT(*),
  SUM(c.is_valid = 1),
  SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6),
  ROUND(
    SUM(c.is_valid = 1 AND c.is_root = 1 AND c.sentiment_label = 'neg' AND c.sentiment_score >= 0.6)
    / NULLIF(SUM(c.is_valid = 1), 0), 3
  ),
  NULL
FROM dwd_fact_comment c
JOIN dim_topic t ON t.topic_key = c.topic_key
WHERE t.run_id = 'rule_aspect_v1'
GROUP BY t.run_id, t.topic_id, t.topic_key;

-- 清理历史样本遗留的孤儿维度（只保留本轮事实/快照实际引用的维员）
DELETE v FROM dim_video v
LEFT JOIN dwd_fact_comment c ON c.video_key = v.video_key
LEFT JOIN fact_video_snapshot s ON s.video_key = v.video_key
WHERE c.comment_id IS NULL AND s.video_key IS NULL;

DELETE u FROM dim_up u
LEFT JOIN dim_video v ON v.up_key = u.up_key
WHERE v.video_key IS NULL;

DELETE u FROM dim_user u
LEFT JOIN dwd_fact_comment c ON c.user_key = u.user_key
WHERE c.comment_id IS NULL;

-- =====================================================================
-- 4. 校验
-- =====================================================================
SELECT
  (SELECT COUNT(*) FROM ods_comment_raw WHERE batch_id = @batch_id) AS ods_comment_rows,
  (SELECT COUNT(*) FROM ods_video_raw WHERE batch_id = @batch_id)   AS ods_video_rows,
  (SELECT COUNT(*) FROM stg_comment_clean)                          AS stg_rows,
  (SELECT COUNT(*) FROM dim_date)                                   AS dim_date_rows,
  (SELECT COUNT(*) FROM dim_video)                                  AS dim_video_rows,
  (SELECT COUNT(*) FROM dim_up)                                     AS dim_up_rows,
  (SELECT COUNT(*) FROM dim_user)                                   AS dim_user_rows,
  (SELECT COUNT(*) FROM dwd_fact_comment)                           AS fact_rows,
  (SELECT SUM(is_valid) FROM dwd_fact_comment)                      AS valid_rows,
  (SELECT COUNT(*) FROM dwd_fact_comment_sentiment)                 AS sentiment_rows,
  (SELECT COUNT(*) FROM dwd_fact_comment
    WHERE is_valid = 1 AND is_root = 1 AND sentiment_label = 'neg' AND sentiment_score >= 0.6) AS neg_root_strong_rows,
  (SELECT COUNT(*) FROM dws_video_day_stats)                        AS dws_video_day_rows,
  (SELECT COUNT(*) FROM dws_up_day_stats)                           AS dws_up_day_rows,
  (SELECT COUNT(*) FROM dws_topic_run_stats)                        AS dws_topic_rows,
  (SELECT COUNT(*) FROM fact_video_snapshot)                        AS snapshot_rows;