# 项目说明

> 一句话：采集 B 站公开评论 → 清洗 → TextCNN 情感回填（V0.1 跨域弱标签）→ MySQL 维度建模（ODS/DWD/DWS/ADS）→ 统计报告与 SQL 分析。

已完成真实采集、清洗、情感回填、维度模型落地与 4 条分析 SQL，不再是纯骨架。

---

## 一、目录结构

```
bili-insight/
├─ README.md
├─ requirements.txt
├─ .gitignore
├─ sql/
│  ├─ schema.sql              # V0.1 六张表 + 2 个视图
│  ├─ warehouse_model.sql     # 维度建模 + ODS/DWD/DWS/ADS 分层 DDL（15 表 + 4 视图）
│  ├─ etl_load.sql            # ODS -> DWD（含情感）-> DWS 可重复执行 ETL
│  └─ analysis_queries.sql    # 4 条分析 SQL（视频对比 / 日趋势 / 话题排行 / 数据质量+负面 Top5）
├─ docs/
│  ├─ 项目设计.md
│  ├─ 维度建模.md
│  └─ MySQL落地记录.md         # 356 条真实评论采集、情感回填、ETL/查询实测结果与边界
├─ models/
│  └─ textcnn_best_v2.pth     # 餐厅评论负面二分类 TextCNN（跨域弱标签，不进 Git）
├─ data/
│  ├─ raw/
│  │  ├─ comments_raw.csv     # 采集脚本输出（357 条，不进 Git）
│  │  ├─ videos_raw.csv       # 采集脚本输出（3 条，不进 Git）
│  │  └─ comments_raw_sample.csv
│  └─ processed/
│     └─ comments_clean.csv   # 清洗 + 情感回填结果（356 条，不进 Git）
├─ output/
│  ├─ crawl_report.md
│  ├─ clean_report.md
│  ├─ sentiment_report.md
│  ├─ 统计报告.md
│  ├─ metrics.csv
│  └─ mysql_analysis_result.txt
└─ src/
   ├─ crawl/
   │  └─ bilibili_public.py   # B 站公开评论采集（不登录、不并发、请求间隔 1.0–1.6s）
   ├─ etl/
   │  └─ clean.py             # 去重、脱敏、有效性判定、时间标准化
   ├─ nlp/
   │  ├─ sentiment_backfill.py # 加载 TextCNN 回填 sentiment_label/score/aspect_topic
   │  └─ stopwords.txt
   ├─ analysis/
   │  └─ stats.py             # 情绪分布、关键词命中、日趋势、按视频对比
   └─ agent/                  # 【后续】可问答 Agent
```

## 二、完整跑一遍（项目根目录）

```powershell
# 1. 采集 3 个公开视频的一级评论（每视频最多 6 页，约 40 秒）
python -X utf8 src\crawl\bilibili_public.py --pages 6
# 2. 清洗
python -X utf8 src\etl\clean.py
# 3. 情感回填（首次需要本地 .venv，见下）
.\.venv\Scripts\python.exe -X utf8 src\nlp\sentiment_backfill.py
# 4. 统计报告
python -X utf8 src\analysis\stats.py
```

本地 `.venv` 依赖：

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install jieba pandas numpy
.\.venv\Scripts\python.exe -m pip install torch --index-url https://download.pytorch.org/whl/cpu
```

实测：原始 357 条 → 清洗保留 356 条（丢弃 1 条重复文本）→ 有效 351 条（有效率 98.6%）；情感弱标签 neg 115 / pos 236（32.8% / 67.2%），其中 score≥0.6 的强负面 87 条（24.8%）。

> 情感模型原本是餐厅评论负面二分类 TextCNN，迁移到 B 站评论属于**跨域弱标签**，没有 B 站人工标注集，不能宣称准确率/F1；`aspect_topic` 是关键词规则单标签。它只用于把 DWD/DWS/ADS 负面率链路跑通。

## 三、MySQL 维度模型跑起来（已实测）

本地系统服务 `MySQL80` 无权限启动，复用 `D:\MySQL\MySQL Server 8.0\bin\mysqld.exe` 在项目 `.local/mysql/` 起免安装实例：**127.0.0.1:3307**，`root` 空密码（仅本机演示，`.local/` 不进 Git）。

```powershell
# 1. 启动本地实例（配置见 .local/mysql/my.ini）
$base = 'D:\MySQL\MySQL Server 8.0'
$proj = 'C:\Users\heqia\Doubao\chats\2026-11-29\new-chat\bili-insight'
Start-Process "$base\bin\mysqld.exe" -ArgumentList "--defaults-file=$proj\.local\mysql\my.ini" -WindowStyle Hidden
& "$base\bin\mysqladmin.exe" --no-defaults -h 127.0.0.1 -P 3307 -u root ping

# 2. 建库 + DDL（15 张数仓表 + 4 个视图，另 1 张 ETL 暂存表）
$mysql = 'D:\MySQL\MySQL Server 8.0\bin\mysql.exe'
$sqlPath = $proj -replace '\\','/'
"CREATE DATABASE IF NOT EXISTS bilinsight_dw DEFAULT CHARACTER SET utf8mb4; USE bilinsight_dw; SOURCE $sqlPath/sql/warehouse_model.sql;" | & $mysql --no-defaults -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4

# 3. 灌数（需 --local-infile=1，从项目根目录执行）
& $mysql --no-defaults --local-infile=1 -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4 -e "SOURCE $sqlPath/sql/etl_load.sql"

# 4. 跑分析 SQL
& $mysql --no-defaults -h 127.0.0.1 -P 3307 -u root -D bilinsight_dw --default-character-set=utf8mb4 --table -e "SOURCE $sqlPath/sql/analysis_queries.sql"
```

实测口径：ODS 357 评论 / 3 视频 → 暂存 356 → DWD 356 条、有效 351 条 → 情感事实 356 条 → 强负面一级有效评论 87 条；`dim_date` 6 天、`dim_video` 3、`dim_up` 3、`dim_user` 356、`dws_video_day_stats` 7、`dws_up_day_stats` 7、`dws_topic_run_stats` 7、`fact_video_snapshot` 3。完整结果与边界见 `docs/MySQL落地记录.md`、`output/mysql_analysis_result.txt`。

## 四、小样本快速验证（不采集）

```powershell
python src/etl/clean.py --in data/raw/comments_raw_sample.csv --out data/processed/sample_clean.csv
```

预期：原始 13 行 → 保留 12 条、有效 10 条（有效率 83.3%）。

## 五、合规红线

- 只采公开可见的一级评论，不碰私信、不碰登录后内容；不登录、不并发、每请求间隔 1.0–1.6 秒，单次不超过 1000 条；遇到风控立即停止。
- 用户昵称由 `clean.py` 脱敏，不存原始 UID；`dim_user` 只存 `user_id_hash`。
- 数据仅用于课程/个人学习研究，不对外提供采集服务。

## 六、下一步

1. 补 B 站评论人工标注小集（100–200 条）或用 B 站语料微调情感模型，替换 V0.1 跨域弱标签，再评估准确率/F1。
2. 把关键词 `aspect_topic` 换成聚类/细粒度抽取，`dim_topic` 用真实 `run_id` 版本化。
3. 写 `src/agent/agent.py`：查库 + 摘要，答案带视频 BVID 与评论 ID 引用。