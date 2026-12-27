# B 站评论洞察 · MySQL 维度模型落地记录（2026-12-27 更新：356 条真实评论 + 情感回填）

## 1. 数据从哪来

- 采集脚本：`src/crawl/bilibili_public.py`，调用 B 站公开接口 `/x/web-interface/view` 与 `/x/v2/reply/main`（`mode=3` 游标分页）。
- 合规做法：只采公开可见的一级评论，不登录、不并发、每请求间隔 1.0–1.6 秒，每个视频最多 6 页。
- 采集对象（2026-12-27 热门列表中选出的 3 条评论较多、话题不同的视频）：

| BVID | 标题 | UP 主 | 采集一级评论 |
| --- | --- | --- | --- |
| BV1QiSLzqEJK | 不该让奶奶看b站的 | 逗比的雀巢 | 118 |
| BV1TZSYzjENX | 侠客行 | 影视飓风 | 120 |
| BV1mDSJzCE8c | 这些高端食材为啥满大街都是？背后有你不知道的农业逻辑！【主播说三农】 | 主播说三农 | 118 |

原始 357 条 → `clean.py` 去重/校验后保留 **356 条**（丢弃 1 条重复文本）→ 有效 **351 条**（有效率 **98.6%**，无效 5 条均为“过短”）。

## 2. 情感回填（V0.1 跨域弱标签基线）

- 脚本：`src/nlp/sentiment_backfill.py`
- 模型：`models/textcnn_best_v2.pth`（原 NLP 课程的餐厅评论负面二分类 TextCNN，复制到本项目） + jieba 分词 + 停用词表 `src/nlp/stopwords.txt`。
- 回填字段：`sentiment_label`（neg/pos，阈值 0.5）、`sentiment_score`（所属标签置信度）、`aspect_topic`（关键词规则主关注点）、`model_version=textcnn_best_v2_restaurant_transfer_v1`。
- 结果（有效 351 条）：
  - 弱标签负面 115 条（32.8%）/ 非负面 236 条（67.2%）
  - 其中置信度 ≥ 0.6 的“强负面” **87 条（24.8%）**，这是 ADS/DWS 负面率口径
  - 按视频强负面率：BV1QiSLzqEJK 27.8%（32/115）、BV1TZSYzjENX 23.5%（28/119）、BV1mDSJzCE8c 23.1%（27/117）

**必须说清的边界**：餐厅评论模型直接迁移到 B 站评论区，没有 B 站人工标注集，**不能宣称准确率/F1**；高互动样例里能看到玩梗/反讽被误判为负面（例如“主角形象”“准备进来大吃一顿的我”），所以它只能作为打通链路的 V0.1 弱标签，不代表真实口碑结论。`aspect_topic` 也是关键词规则单标签，不是聚类或细粒度多标签模型。

## 3. 本地 MySQL 实例

- 系统 `MySQL80` 服务当前账号无权限启动，复用 `D:\MySQL\MySQL Server 8.0\bin\mysqld.exe` 在项目 `.local/mysql/` 建免安装实例：
  - `127.0.0.1:3307`，`root` 空密码（仅本地演示；`.local/` 已进 `.gitignore`）
  - 配置 `.local/mysql/my.ini`（项目内 `datadir`、`utf8mb4`、`local-infile=1`）
  - 数据库 `bilinsight_dw`
- 启动：`Start-Process "$base\bin\mysqld.exe" -ArgumentList "--defaults-file=$proj\.local\mysql\my.ini" -WindowStyle Hidden`

## 4. 模型对象（15 张数仓表 + 4 个视图，另 1 张 ETL 暂存表）

| 层 | 对象 | 数量 |
| --- | --- | --- |
| ODS | `ods_comment_raw`、`ods_video_raw`、`ods_crawl_task_raw` | 3 表 |
| 维度 | `dim_date`、`dim_up`、`dim_video`、`dim_user`、`dim_topic` | 5 表 |
| DWD 事实 | `dwd_fact_comment`、`dwd_fact_comment_sentiment`、`fact_video_snapshot`、`fact_crawl_task` | 4 表 |
| DWS | `dws_video_day_stats`、`dws_topic_run_stats`、`dws_up_day_stats` | 3 表 |
| ADS 视图 | `ads_video_summary`、`ads_daily_trend`、`ads_topic_rank`、`ads_negative_comment_list` | 4 视图 |

## 5. ETL 实测：`sql/etl_load.sql`

执行（项目根目录）：

```powershell
$mysql = 'D:\MySQL\MySQL Server 8.0\bin\mysql.exe'
$sqlPath = $proj -replace '\\','/'
& $mysql --no-defaults --local-infile=1 -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4 -e "SOURCE $sqlPath/sql/etl_load.sql"
```

流程：原始 `comments_raw.csv` → `ods_comment_raw`；`videos_raw.csv` → `ods_video_raw`；清洗+情感 CSV → `stg_comment_clean` → `dwd_fact_comment`（带 `topic_key/sentiment_label/score/aspect_topic/model_version`）→ `dwd_fact_comment_sentiment`；视频元信息补 `dim_up/dim_video`；`fact_video_snapshot` 存采集日累计指标；`dws_*` 按日期×视频、日期×UP 主、规则主题汇总，比率保留分子分母。

实测校验行：

| 指标 | 数值 |
| --- | --- |
| ODS 评论 / 视频 | 357 / 3 |
| STG 清洗后评论 | 356 |
| 事实评论 / 有效评论 | 356 / 351 |
| 情感事实 `dwd_fact_comment_sentiment` | 356 |
| 强负面一级有效评论（score≥0.6） | 87（24.8%） |
| `dim_date` / `dim_video` / `dim_up` / `dim_user` | 6 / 3 / 3 / 356 |
| `dws_video_day_stats` / `dws_up_day_stats` / `dws_topic_run_stats` | 7 / 7 / 7 |
| `fact_video_snapshot` | 3 |

## 6. 分析 SQL 实测：`sql/analysis_queries.sql`（4 条）

完整输出 `output/mysql_analysis_result.txt`。

### Q1 视频对比

| video_id | 标题 | total | valid | valid_rate | root_valid | neg_comments | neg_rate | avg_length |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| BV1TZSYzjENX | 侠客行 | 120 | 119 | 0.992 | 119 | 28 | 0.235 | 36.8 |
| BV1mDSJzCE8c | 这些高端食材为啥满大街都是？… | 118 | 117 | 0.992 | 117 | 27 | 0.231 | 35.8 |
| BV1QiSLzqEJK | 不该让奶奶看b站的 | 118 | 115 | 0.975 | 115 | 32 | 0.278 | 75.5 |

### Q2 发布日趋势

| full_date | total | valid | valid_rate | neg_comments | neg_rate |
| --- | --- | --- | --- | --- | --- |
| 2026-12-25 | 6 | 6 | 1.000 | 2 | 0.333 |
| 2026-12-26 | 234 | 231 | 0.987 | 61 | 0.264 |
| 2026-12-27 | 116 | 114 | 0.983 | 24 | 0.211 |

### Q3 关注点话题排行（规则主题 `rule_aspect_v1`，非聚类）

| topic_name | comment_count | valid_comment_count | neg_comment_count | neg_rate |
| --- | --- | --- | --- | --- |
| 节奏/时长 | 3 | 3 | 1 | 0.333 |
| 内容质量 | 39 | 39 | 11 | 0.282 |
| 价格/推广 | 11 | 11 | 3 | 0.273 |
| 其他 | 240 | 235 | 62 | 0.264 |
| 互动/情感 | 49 | 49 | 10 | 0.204 |
| 画面/剪辑 | 10 | 10 | 0 | 0.000 |
| 表达/字幕 | 4 | 4 | 0 | 0.000 |

### Q4 数据质量 + 高互动负面评论 Top5

无效原因：`过短` 5 条。`ads_negative_comment_list` 返回 87 行，Top5 按点赞排序；注意其中包含反讽/玩梗误判（跨域弱标签局限）。

## 7. 可复现命令（项目根目录）

```powershell
# 采集（约 20 次公开请求，40 秒左右）
python -X utf8 src\crawl\bilibili_public.py --pages 6
# 清洗
python -X utf8 src\etl\clean.py
# 情感回填（需要 .venv：torch/jieba/pandas/numpy）
.\.venv\Scripts\python.exe -X utf8 src\nlp\sentiment_backfill.py
# 统计报告
python -X utf8 src\analysis\stats.py
# 灌入 MySQL 并跑分析（MySQL 在 3307）
& $mysql --no-defaults --local-infile=1 -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4 -e "SOURCE $sqlPath/sql/etl_load.sql"
& $mysql --no-defaults -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4 --table -e "SOURCE $sqlPath/sql/analysis_queries.sql"
```

## 8. 简历可写（真实口径，不夸大）

> B 站评论洞察项目：按合规方式采集 3 条公开视频的 357 条一级评论，清洗后保留 356 条、有效 351 条（有效率 98.6%）；用 TextCNN（餐厅评论迁移的弱标签基线）回填情感、关键词规则回填主关注点；在 MySQL 8.0 落地 ODS/DWD/DWS/ADS 维度模型（15 张数仓表 + 4 个视图），用可重复执行的 SQL ETL 灌入 DWD 356 条、DWS 7 行，并跑通视频对比、日趋势、话题排行、数据质量 4 条分析 SQL。

面试主动补充：情感模型是跨域弱标签、没有 B 站标注集，所以只说“跑通情感回填链路和负面率口径”，不宣称准确率；真实负面率需要标注数据或换 B 站语料微调后再评估。