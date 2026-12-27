# -*- coding: utf-8 -*-
"""情感回填（V0.1 跨域弱标签基线）

输入：data/processed/comments_clean.csv（clean.py 输出）
模型：models/textcnn_best_v2.pth（原餐厅评论负面二分类 TextCNN，来自 NLP 课程项目）
输出：
  data/processed/comments_clean.csv（追加 sentiment_label / sentiment_score / aspect_topic / model_version）
  output/sentiment_report.md

口径与边界（必须如实写进报告/简历）：
  1) TextCNN 原本在餐厅评论语料上训练，直接迁移到 B 站评论属于跨域推理，没有 B 站人工标注集，
     不能宣称准确率/F1；它只作为 V0.1 弱标签基线，用于把数仓负面率链路跑通。
  2) sentiment_label: neg（负面概率 >= 0.5）/ pos（否则）。
     sentiment_score: 对所属标签的置信度（neg 为 p_neg，pos 为 1 - p_neg）。
  3) aspect_topic: 用可解释关键词规则打一个主关注点（内容质量/表达字幕/画面剪辑/节奏时长/互动情感/价格推广/其他），
     不是多标签细粒度抽取，不参与情感极性判定。
"""

from __future__ import annotations

import csv
import re
from collections import Counter, defaultdict
from pathlib import Path

import jieba
import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
IN_CSV = ROOT / "data" / "processed" / "comments_clean.csv"
OUT_CSV = IN_CSV
REPORT = ROOT / "output" / "sentiment_report.md"
CKPT = ROOT / "models" / "textcnn_best_v2.pth"
STOPWORDS_PATH = ROOT / "src" / "nlp" / "stopwords.txt"

MODEL_VERSION = "textcnn_best_v2_restaurant_transfer_v1"
THRESHOLD = 0.5
PAD_TOKEN, UNK_TOKEN = "<PAD>", "<UNK>"
EMBED_DIM, FILTER_NUM, FILTER_SIZES, DROPOUT = 128, 100, [2, 3, 4], 0.5

jieba.setLogLevel(60)

# 与 preprocess.py 一致的餐饮领域自定义词（保留，保证分词行为接近训练时）
DOMAIN_WORDS = [
    "性价比", "等位", "上菜", "排队", "服务员", "口味", "招牌菜", "团购",
    "代金券", "优惠券", "外卖", "停车位", "包间", "大堂", "翻台", "出餐",
    "食材", "份量", "卖相", "装修", "嘈杂", "卫生", "划算", "实惠", "不好吃",
    "剁椒鱼头", "自助餐", "火锅", "烧烤", "小龙虾", "奶茶",
]
for w in DOMAIN_WORDS:
    jieba.add_word(w)

BUILTIN_STOPWORDS = {
    "的", "了", "和", "是", "就", "都", "而", "及", "着", "或", "一个", "没有",
    "我们", "你们", "他们", "她们", "它们", "自己", "这", "那", "这个", "那个",
    "这样", "那样", "这些", "那些", "可以", "因为", "所以", "但是", "然后",
    "而且", "虽然", "如果", "还是", "还有", "就是", "不过", "觉得", "感觉",
    "什么", "怎么", "为什么", "一样", "一般", "一点", "有点", "比较", "非常",
    "特别", "十分", "真的", "确实", "当然", "其实", "时候", "现在", "以后",
    "以前", "一直", "总是", "经常", "有时", "刚刚", "已经", "再",
    "吧", "吗", "呢", "啊", "呀", "哦", "嗯", "哈", "啦", "呗", "嘛", "嘿",
}

RE_EMOJI_CODE = re.compile(r"\[[^\[\]]{1,12}\]")
RE_URL = re.compile(r"https?://\S+|www\.\S+")
RE_AT = re.compile(r"[@#][^\s@#]+")
RE_WS = re.compile(r"\s+")
RE_DUP = re.compile(r"(.)\1{3,}")

# 主关注点规则（按命中数取最大，平票按列表顺序）
ASPECT_RULES = [
    ("内容质量", ("干货", "有用", "讲得清楚", "太水", "废话", "没讲", "复读", "深度", "内容", "质量",
                 "知识", "科普", "专业", "逻辑", "观点", "分析", "总结", "故事", "剧情", "剧本", "主题")),
    ("表达/字幕", ("口音", "语速", "听不清", "听不懂", "字幕", "声音", "配音", "错别字", "发音", "念",
                 "台词", "普通话")),
    ("画面/剪辑", ("画质", "糊", "剪辑", "画面", "运镜", "特效", "转场", "镜头", "摄影", "配乐", "BGM",
                 "bgm", "封面", "动画", "镜头感")),
    ("节奏/时长", ("太长", "太短", "节奏", "拖沓", "倍速", "铺垫", "时长", "磨叽", "水时长", "拖")),
    ("互动/情感", ("笑死", "泪目", "破防", "三连", "催更", "下次一定", "喜欢", "感动", "暖心", "好看",
                 "经典", "玩梗", "梗", "哭了", "大哭", "可爱", "加油", "支持", "陪伴")),
    ("价格/推广", ("广告", "推广", "带货", "恰饭", "价格", "贵", "便宜", "性价比", "赞助", "优惠")),
]

class TextCNN(torch.nn.Module):
    def __init__(self, vocab_size, embed_dim, filter_num, filter_sizes, dropout):
        super().__init__()
        self.embedding = torch.nn.Embedding(vocab_size, embed_dim)
        self.convs = torch.nn.ModuleList(
            [torch.nn.Conv1d(embed_dim, filter_num, fs) for fs in filter_sizes]
        )
        self.dropout = torch.nn.Dropout(dropout)
        self.fc = torch.nn.Linear(filter_num * len(filter_sizes), 1)

    def forward(self, x):
        e = self.embedding(x).permute(0, 2, 1)
        outs = []
        for conv in self.convs:
            c = torch.relu(conv(e))
            outs.append(torch.max_pool1d(c, kernel_size=c.shape[-1]).squeeze(-1))
        return self.fc(self.dropout(torch.cat(outs, dim=1)))


def load_stopwords() -> set[str]:
    if STOPWORDS_PATH.exists():
        words = {line.strip() for line in STOPWORDS_PATH.read_text(encoding="utf-8").splitlines() if line.strip() and not line.startswith("#")}
        if words:
            return words
    return set(BUILTIN_STOPWORDS)


def clean_raw(text: str) -> str:
    s = (text or "").strip()
    s = RE_EMOJI_CODE.sub(" ", s)
    s = RE_URL.sub(" ", s)
    s = RE_AT.sub(" ", s)
    s = RE_WS.sub(" ", s)
    s = RE_DUP.sub(r"\1\1", s)
    return s.strip()


def build_clean_text(text: str, stopwords: set[str]) -> str:
    words = jieba.lcut(clean_raw(text))
    kept = []
    for w in words:
        w = w.strip()
        if not w or w in stopwords:
            continue
        if not re.search(r"[\u4e00-\u9fffa-zA-Z0-9]", w):
            continue
        kept.append(w)
    return " ".join(kept)


def aspect_of(text: str) -> str:
    best, best_hits = "其他", 0
    for name, kws in ASPECT_RULES:
        hits = sum(1 for kw in kws if kw in (text or ""))
        if hits > best_hits:
            best, best_hits = name, hits
    return best


def predict_probs(model, clean_texts: list[str], word2idx: dict, max_len: int) -> np.ndarray:
    pad_id, unk_id = word2idx[PAD_TOKEN], word2idx[UNK_TOKEN]
    ids = np.full((len(clean_texts), max_len), pad_id, dtype=np.int64)
    for i, sent in enumerate(clean_texts):
        toks = sent.split()[:max_len]
        if toks:
            ids[i, :len(toks)] = [word2idx.get(w, unk_id) for w in toks]
    probs = np.zeros(len(clean_texts), dtype=np.float32)
    with torch.no_grad():
        for s in range(0, len(clean_texts), 128):
            x = torch.from_numpy(ids[s:s + 128])
            probs[s:s + 128] = torch.sigmoid(model(x).squeeze(-1)).numpy()
    return probs


def main() -> int:
    if not IN_CSV.exists():
        raise SystemExit(f"找不到 {IN_CSV}，先运行 python src/etl/clean.py")
    if not CKPT.exists():
        raise SystemExit(f"找不到模型 {CKPT}")

    with IN_CSV.open("r", encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))
    if not rows:
        raise SystemExit("comments_clean.csv 为空")

    stopwords = load_stopwords()
    clean_texts = [build_clean_text(r.get("content", ""), stopwords) for r in rows]

    ckpt = torch.load(str(CKPT), map_location="cpu", weights_only=False)
    word2idx = ckpt["word2idx"]
    max_len = int(ckpt.get("max_len", 60))
    model = TextCNN(len(word2idx), EMBED_DIM, FILTER_NUM, FILTER_SIZES, DROPOUT)
    model.load_state_dict(ckpt["model_state_dict"])
    model.eval()

    probs = predict_probs(model, clean_texts, word2idx, max_len)
    for row, p in zip(rows, probs):
        p = float(p)
        label = "neg" if p >= THRESHOLD else "pos"
        score = p if label == "neg" else 1.0 - p
        row["sentiment_label"] = label
        row["sentiment_score"] = f"{score:.3f}"
        row["aspect_topic"] = aspect_of(row.get("content", ""))
        row["model_version"] = MODEL_VERSION

    base_fields = [
        "comment_id", "video_id", "parent_id", "user_id_hash", "user_name",
        "content", "like_count", "reply_count", "ip_location", "publish_time",
        "is_valid", "invalid_reason", "content_hash",
    ]
    fields = base_fields + ["sentiment_label", "sentiment_score", "aspect_topic", "model_version"]
    with OUT_CSV.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)

    valid = [r for r in rows if r.get("is_valid") == "1"]
    labels = Counter(r["sentiment_label"] for r in valid)
    aspects = Counter(r["aspect_topic"] for r in valid)
    by_video = defaultdict(lambda: {"n": 0, "neg": 0})
    for r in valid:
        v = by_video[r["video_id"]]
        v["n"] += 1
        v["neg"] += r["sentiment_label"] == "neg"

    def examples(label: str, k: int = 5):
        pick = [r for r in valid if r["sentiment_label"] == label]
        pick.sort(key=lambda r: float(r["sentiment_score"]), reverse=True)
        return pick[:k]

    lines = [
        "# 情感回填报告（V0.1 跨域弱标签基线）",
        "",
        f"- 输入/输出：`{IN_CSV}`",
        f"- 模型：`models/textcnn_best_v2.pth`（餐厅评论负面二分类 TextCNN，跨域迁移到 B 站评论）",
        f"- 模型版本：`{MODEL_VERSION}`，负类阈值 `{THRESHOLD}`，最大序列长度 `{max_len}`，设备 CPU",
        f"- 总评论：{len(rows)}，有效评论：{len(valid)}",
        "",
        "## 1. 有效评论情感分布",
        "",
        "| 标签 | 条数 | 占有效评论 |",
        "| --- | --- | --- |",
        f"| 负面 neg | {labels.get('neg', 0)} | {labels.get('neg', 0) / max(len(valid), 1):.1%} |",
        f"| 非负面 pos | {labels.get('pos', 0)} | {labels.get('pos', 0) / max(len(valid), 1):.1%} |",
        "",
        f"- 负面率（一级有效评论口径）：{labels.get('neg', 0)}/{len(valid)} = **{labels.get('neg', 0) / max(len(valid), 1):.1%}**",
        "",
        "## 2. 按视频负面率",
        "",
        "| 视频 | 有效评论 | 负面评论 | 负面率 |",
        "| --- | --- | --- | --- |",
    ]
    for vid, s in sorted(by_video.items(), key=lambda kv: -kv[1]["n"]):
        lines.append(f"| {vid} | {s['n']} | {s['neg']} | {s['neg'] / max(s['n'], 1):.1%} |")
    lines += ["", "## 3. 主关注点分布（关键词规则，单标签）", "", "| 关注点 | 条数 | 占有效评论 |", "| --- | --- | --- |"]
    for name, n in aspects.most_common():
        lines.append(f"| {name} | {n} | {n / max(len(valid), 1):.1%} |")

    lines += ["", "## 4. 高置信负面评论样例（Top 5）", ""]
    for r in examples("neg"):
        lines.append(f"- `{r['comment_id']}`（score={r['sentiment_score']}，{r['video_id']}）：{r['content'][:80]}")
    lines += ["", "## 5. 高置信非负面评论样例（Top 5）", ""]
    for r in examples("pos"):
        lines.append(f"- `{r['comment_id']}`（score={r['sentiment_score']}，{r['video_id']}）：{r['content'][:80]}")

    lines += [
        "",
        "## 6. 口径与局限（面试必须如实说）",
        "",
        "- 这是**跨域弱标签**：模型在餐厅评论上训练，B 站评论没有人工标注集，因此没有准确率 / F1，不能当作高精度情感模型宣传。",
        "- `sentiment_score` 是“所属标签的置信度”（负面取 p_neg，非负面取 1-p_neg）；`neg_rate` 只统计一级有效评论。",
        "- `aspect_topic` 是关键词规则打一个主关注点，不是细粒度多标签情感抽取；后续可换成 B 站标注数据微调或 LLM 抽取。",
        "- 该模型只负责让 DWD 情感字段、DWS 负面率和 ADS 负面评论清单跑通，作为 V0.1 基线。",
    ]
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(lines), encoding="utf-8")
    print(f"回填完成：有效 {len(valid)} 条，neg={labels.get('neg', 0)}（{labels.get('neg', 0)/max(len(valid),1):.1%}），pos={labels.get('pos', 0)}")
    print(f"关注点分布：{dict(aspects)}")
    print(f"报告：{REPORT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())