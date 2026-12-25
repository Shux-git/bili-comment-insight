# 项目说明

> 一句话：采集 B 站某个话题/UP 主的评论 → 清洗入库 → 接你自己的细粒度情感抽取模型 → 聚类出议题 → 出统计报告和 Agent 问答。

本项目是「评论洞察」类项目的**可运行骨架**，已完成清洗与统计两段，采集与 NLP 回填按文档接入。

---

## 一、目录结构

```
bili-insight/
├─ README.md                  # 怎么跑
├─ requirements.txt           # 目前零第三方依赖，留作后续
├─ .gitignore
├─ sql/
│  └─ schema.sql              # 6 张表 + 2 个视图，MySQL 8
├─ docs/
│  └─ 项目设计.md              # 表设计、指标口径、排期、简历写法
├─ data/
│  ├─ raw/
│  │  └─ comments_raw.csv     # MediaCrawler 导出（自己放进来，不进 Git）
│  └─ processed/
│     └─ comments_clean.csv   # 清洗后中间表
├─ output/
│  ├─ clean_report.md
│  ├─ 统计报告.md
│  └─ metrics.csv
└─ src/
   ├─ etl/
   │  └─ clean.py             # 去重、脱敏、有效性判定、时间标准化
   ├─ nlp/
   │  └─ sentiment.py         # 【待写】接 textcnn_best_v2.pth，回填 sentiment_label
   ├─ analysis/
   │  └─ stats.py             # 情绪分布、关注点命中、日趋势、按视频对比
   └─ agent/
      └─ agent.py             # 【待写】把上面结果包成可问答的 Agent
```

## 二、三步跑起来

```powershell
# 1. 把 MediaCrawler 导出的评论 CSV 放到 data/raw/comments_raw.csv
# 2. 清洗
python src/etl/clean.py
# 3. 出指标
python src/analysis/stats.py
```

跑完看 `output/统计报告.md`，那里就是简历里能写的第一批数字。

想先验证脚本能不能跑（不用等采集）：仓库里带了一份 13 行示例数据，直接执行

```powershell
python src/etl/clean.py --in data/raw/comments_raw_sample.csv
python src/analysis/stats.py
```

预期结果：原始 13 行 → 保留 12 条、有效 10 条（有效率 83.3%）。跑通后再换成真实数据。

## 三、列名对不上怎么办

MediaCrawler 各平台的导出列名不完全一致，改 `src/etl/clean.py` 顶部的 `COLUMN_MAP` 即可，源列名 → 目标列名。脚本会扫描输入文件的实际列名，并在 `clean_report.md` 里打印出来，照着填就行。

## 四、合规红线（先看这段）

- MediaCrawler 是 **Non-Commercial Learning License**，只能学习研究，不得商用、不得对外提供采集服务。
- 只采**公开可见**的评论，不碰私信、不碰需要登录才能看到的私密内容。
- 采集频率控制在每分钟个位数请求，一次不超过 1000 条；遇到风控立刻停。
- 用户昵称必须脱敏（`clean.py` 已自动处理），不存原始 UID。
- 项目公开时在 README 注明"数据仅用于课程/个人学习研究"。

## 五、下一步

1. 写 `src/nlp/sentiment.py`：加载 `Desktop/自然语言处理/textcnn_best_v2.pth`，或直接调用你现有的 `cascade_pipeline.py`，把 `sentiment_label / sentiment_score / aspect_topic` 回填到 `comments_clean.csv`，然后用 `UPDATE` 写回 MySQL。
2. 写 `src/agent/agent.py`：一个查询工具 + 一个摘要工具，用户问"观众最不满的是什么"时先查库再回答，答案必须带引用（视频 BVID + 评论 ID）。
3. 补看板：把 `metrics.csv` 灌进 MySQL，用 Metabase 连上，拖 3 张图即可。
