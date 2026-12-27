# B站评论洞察 · 评论采集到数仓分析的完整链路

采集 B 站公开一级评论 → 清洗脱敏 → TextCNN 情感回填（跨域弱标签）→ MySQL 四层维度建模（ODS/DWD/DWS/ADS）→ 统计报告与分析 SQL。一条从原始数据到可复跑分析的完整数据链路。

## 核心结果（3 个视频真实采集）

| 环节 | 结果 |
| --- | --- |
| 原始采集 | 357 条一级公开评论 |
| 清洗保留 | 356 条（去重 1 条） |
| 有效评论 | **351 条，有效率 98.6%** |
| 弱标签负面 | 115 条（32.8%） |
| 高置信强负面 | **87 条（24.8%）** |
| 数仓模型 | **15 张表 + 4 个视图**，ETL 可重复执行 |
| 分析产出 | 4 类分析 SQL（视频对比 / 日趋势 / 话题排行 / 数据质量与负面 Top5） |

## 方法与边界（主动说明）

- 情感模型是餐厅评论负面二分类 TextCNN，迁移到 B 站评论属于**跨域弱标签**：没有 B 站人工标注集，因此**不宣称准确率或 F1**，只用高置信子集（score ≥ 0.6）做强负面分析
- 话题标签是关键词规则单标签，用于跑通负面率分析链路；下一步计划补 100–200 条人工标注小集并换聚类/细粒度抽取
- 356 条评论配 15 张表是刻意的：这个项目验证的是维度建模与可复跑 ETL 的方法，数据量放大时模型不用改

## 合规

只采集公开可见的一级评论：不登录、不并发、请求间隔 1.0–1.6 秒、单次不超过 1000 条，遇风控立即停止。用户昵称脱敏，数仓只存 `user_id_hash`，不存原始 UID。数据仅用于个人学习研究。

## 技术栈

Python · MySQL 8（维度建模、四层分层、SQL ETL）· TextCNN · jieba · pandas

## 快速开始

```bash
git clone https://github.com/Shux-git/bili-comment-insight.git
cd bili-comment-insight
pip install -r requirements.txt

# 1. 采集公开评论（每视频最多 6 页）
python -X utf8 src/crawl/bilibili_public.py --pages 6
# 2. 清洗：去重、脱敏、有效性判定、时间标准化
python -X utf8 src/etl/clean.py
# 3. 情感弱标签回填
python -X utf8 src/nlp/sentiment_backfill.py
# 4. 统计报告
python -X utf8 src/analysis/stats.py
```

数仓部分在任意 MySQL 8 实例上依次执行 `sql/warehouse_model.sql`（建模 DDL）、`sql/etl_load.sql`（ODS → DWD → DWS 可重复 ETL）、`sql/analysis_queries.sql`（分析查询）。小样本快速验证（不采集）：

```bash
python src/etl/clean.py --in data/raw/comments_raw_sample.csv --out data/processed/sample_clean.csv
```

## 目录

`src/crawl/` 公开评论采集 · `src/etl/` 清洗 · `src/nlp/` 情感回填 · `src/analysis/` 统计 · `sql/` 建模、ETL 与分析 SQL · `docs/` 项目设计、维度建模与落地记录 · `output/` 统计报告与指标
