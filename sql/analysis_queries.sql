-- bilinsight_dw 分析 SQL（基于 356 条真实采集评论 + 情感弱标签回填后的 DWD/DWS/ADS）
-- 执行：mysql -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --table < sql/analysis_queries.sql
-- 口径提醒：负面 = 一级有效评论 & sentiment_label='neg' & sentiment_score>=0.6；
--          情感为餐厅 TextCNN 跨域弱标签，无 B 站标注集，不能当高精度模型结论。

-- ---------------------------------------------------------------------
-- 1. 视频对比：评论量、有效率、强负面率、平均字数
-- ---------------------------------------------------------------------
SELECT
  video_id,
  title,
  total_comments,
  valid_comments,
  ROUND(valid_comments / NULLIF(total_comments, 0), 3) AS valid_rate,
  root_valid_comments,
  neg_comments,
  neg_rate,
  avg_length
FROM ads_video_summary
ORDER BY valid_comments DESC, avg_length DESC;

-- ---------------------------------------------------------------------
-- 2. 发布日趋势：每天评论量、有效率、强负面量与负面率
-- ---------------------------------------------------------------------
SELECT
  full_date,
  total_comments,
  valid_comments,
  ROUND(valid_comments / NULLIF(total_comments, 0), 3) AS valid_rate,
  neg_comments,
  neg_rate
FROM ads_daily_trend
ORDER BY full_date;

-- ---------------------------------------------------------------------
-- 3. 关注点话题排行：7 个规则关注点的讨论量与强负面率
--    说明：run_id=rule_aspect_v1 是关键词规则主题（非聚类），后续可替换为聚类 run
-- ---------------------------------------------------------------------
SELECT
  topic_name,
  comment_count,
  valid_comment_count,
  neg_comment_count,
  neg_rate
FROM ads_topic_rank
ORDER BY neg_rate DESC, neg_comment_count DESC, valid_comment_count DESC;

-- ---------------------------------------------------------------------
-- 4. 数据质量 & 高互动负面评论 Top5
-- ---------------------------------------------------------------------
SELECT
  COALESCE(invalid_reason, '未填写原因') AS invalid_reason,
  COUNT(*) AS comments
FROM dwd_fact_comment
WHERE is_valid = 0
GROUP BY COALESCE(invalid_reason, '未填写原因')
ORDER BY comments DESC;

SELECT
  comment_id,
  video_id,
  publish_time,
  like_count,
  sentiment_score,
  aspect_topic,
  LEFT(content, 80) AS content_preview
FROM ads_negative_comment_list
ORDER BY like_count DESC, publish_time DESC
LIMIT 5;