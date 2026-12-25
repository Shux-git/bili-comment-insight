"""
stats.py —— 生成第一批指标，只用标准库

输入  data/processed/comments_clean.csv
输出  output/统计报告.md
      output/metrics.csv      （可导入 MySQL 做二次查询 / 看板）

用法
    python src/analysis/stats.py

说明
    情绪列 sentiment_label 为空时自动跳过情绪相关指标，
    等 NLP 阶段回填后重跑同一命令即可，无需改代码。
"""

from __future__ import annotations

import csv
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "data" / "processed" / "comments_clean.csv"
OUT_MD = ROOT / "output" / "统计报告.md"
OUT_CSV = ROOT / "output" / "metrics.csv"

# B 站评论常见关注点的粗粒度词表，命中计数即可，不依赖分词库
KEYWORD_GROUPS = {
    "内容质量": ("干货", "有用", "讲得清楚", "太水", "废话", "没讲", "复读"),
    "表达/口音": ("口音", "语速", "听不清", "听不懂", "字幕", "声音小"),
    "画面/剪辑": ("画质", "糊", "剪辑", "BGM", "配乐", "封面"),
    "节奏/时长": ("太长", "太短", "节奏", "拖沓", "倍速"),
    "互动/情感": ("笑死", "泪目", "破防", "三连", "催更", "下次一定"),
    "负面情绪": ("失望", "取关", "翻车", "无语", "骗", "退钱"),
}
SKIP_WORDS = ("广告", "代刷", "加微信")


def load(path: Path) -> list[dict]:
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        return [row for row in csv.DictReader(f)]


def pct(a: int, b: int) -> str:
    return f"{a / b:.1%}" if b else "—"


def bar(n: int, total: int, width: int = 20) -> str:
    if not total:
        return ""
    filled = round(n / total * width)
    return "█" * filled + "·" * (width - filled)


def main() -> None:
    if not SRC.exists():
        raise SystemExit(f"找不到 {SRC}，先跑 python src/etl/clean.py")

    rows = load(SRC)
    valid = [r for r in rows if r.get("is_valid") == "1"]
    n_all, n_valid = len(rows), len(valid)

    # 情绪分布（可能为空）
    senti = Counter(r.get("sentiment_label") or "" for r in valid)
    has_senti = bool(senti.get("pos") or senti.get("neg") or senti.get("neu"))

    # 按日
    by_day = Counter((r.get("publish_time") or "")[:10] for r in valid if r.get("publish_time"))

    # 关键词命中
    hits = {}
    for group, words in KEYWORD_GROUPS.items():
        c = Counter()
        for r in valid:
            text = r.get("content", "")
            if any(w in text for w in SKIP_WORDS):
                continue
            for w in words:
                if w in text:
                    c[w] += 1
        hits[group] = c

    # 按视频
    by_video = defaultdict(lambda: {"total": 0, "neg": 0, "len": 0})
    for r in valid:
        v = by_video[r.get("video_id") or "-"]
        v["total"] += 1
        v["len"] += len(r.get("content", ""))
        if r.get("sentiment_label") == "neg":
            v["neg"] += 1

    lines = [
        "# 评论统计报告",
        "",
        f"- 总评论：{n_all}",
        f"- 有效评论：{n_valid}（有效率 {pct(n_valid, n_all)}）",
        f"- 覆盖视频数：{len(by_video)}",
        "",
    ]

    sec = 1
    if has_senti:
        lines += [
            f"## {sec}. 情绪分布",
            "",
            "| 类别 | 条数 | 占比 | 分布 |",
            "| --- | --- | --- | --- |",
        ]
        sec += 1
        for label in ("pos", "neu", "neg", "mix"):
            c = senti.get(label, 0)
            if c:
                lines.append(f"| {label} | {c} | {pct(c, n_valid)} | `{bar(c, n_valid)}` |")
        neg = senti.get("neg", 0)
        lines += ["", f"**负面率 = {pct(neg, n_valid)}**（负面 / 有效评论）", ""]

    lines += [
        f"## {sec}. 关注点命中（粗粒度词表）",
        "",
        "| 维度 | 命中评论数 | 占有效评论 | Top 词 |",
        "| --- | --- | --- | --- |",
    ]
    for group, c in hits.items():
        total_hit = sum(c.values())
        top = "、".join(f"{w}({n})" for w, n in c.most_common(3)) or "—"
        lines.append(f"| {group} | {total_hit} | {pct(total_hit, n_valid)} | {top} |")

    sec += 1
    lines += ["", f"## {sec}. 发布日趋势", "", "| 日期 | 评论数 | 分布 |", "| --- | --- | --- |"]
    peak = max(by_day.values()) if by_day else 0
    for d in sorted(by_day):
        lines.append(f"| {d} | {by_day[d]} | `{bar(by_day[d], peak)}` |")

    sec += 1
    if has_senti:
        lines += ["", f"## {sec}. 按视频对比", "",
                  "| 视频 | 有效评论 | 负面率 | 平均字数 |", "| --- | --- | --- | --- |"]
        for vid, v in sorted(by_video.items(), key=lambda kv: -kv[1]["total"]):
            avg = v["len"] / v["total"] if v["total"] else 0
            lines.append(f"| {vid} | {v['total']} | {pct(v['neg'], v['total'])} | {avg:.1f} |")
    else:
        lines += ["", f"## {sec}. 按视频对比", "",
                  "| 视频 | 有效评论 | 平均字数 |", "| --- | --- | --- |"]
        for vid, v in sorted(by_video.items(), key=lambda kv: -kv[1]["total"]):
            avg = v["len"] / v["total"] if v["total"] else 0
            lines.append(f"| {vid} | {v['total']} | {avg:.1f} |")

    OUT_MD.parent.mkdir(parents=True, exist_ok=True)
    OUT_MD.write_text("\n".join(lines), encoding="utf-8")

    # 明细指标，便于导入 MySQL
    with OUT_CSV.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        if has_senti:
            w.writerow(["video_id", "valid_comments", "neg_rate", "avg_length"])
            for vid, v in by_video.items():
                avg = round(v["len"] / v["total"], 1) if v["total"] else 0
                neg = round(v["neg"] / v["total"], 3) if v["total"] else 0
                w.writerow([vid, v["total"], neg, avg])
        else:
            w.writerow(["video_id", "valid_comments", "avg_length"])
            for vid, v in by_video.items():
                avg = round(v["len"] / v["total"], 1) if v["total"] else 0
                w.writerow([vid, v["total"], avg])

    print(f"完成：{OUT_MD}")
    print(f"      {OUT_CSV}")
    if not has_senti:
        print("提示：尚未回填情绪标签，情绪指标已跳过。跑完 NLP 阶段后重跑本命令即可。")


if __name__ == "__main__":
    main()
