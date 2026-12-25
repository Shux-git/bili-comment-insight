"""
clean.py —— 原始评论清洗，只用标准库，不依赖 pandas

输入  data/raw/comments_raw.csv
输出  data/processed/comments_clean.csv
      output/clean_report.md

用法
    python src/etl/clean.py
    python src/etl/clean.py --in data/raw/comments_raw.csv --min-len 4

原始 CSV 至少需要这些列（列名不一致时改 COLUMN_MAP）：
    comment_id, video_id, parent_id, user_name, content,
    like_count, publish_time, ip_location
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import re
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_IN = ROOT / "data" / "raw" / "comments_raw.csv"
DEFAULT_OUT = ROOT / "data" / "processed" / "comments_clean.csv"
REPORT = ROOT / "output" / "clean_report.md"

# 如果 MediaCrawler 导出的列名不同，在这里做映射：源列名 -> 本项目列名
COLUMN_MAP = {
    "comment_id": "comment_id",
    "video_id": "video_id",
    "parent_comment_id": "parent_id",
    "nickname": "user_name",
    "content": "content",
    "sub_comment_count": "reply_count",
    "like_count": "like_count",
    "create_time": "publish_time",
    "ip_location": "ip_location",
}

OUT_FIELDS = [
    "comment_id", "video_id", "parent_id", "user_id_hash", "user_name",
    "content", "like_count", "reply_count", "ip_location",
    "publish_time", "is_valid", "invalid_reason", "content_hash",
]

AD_WORDS = ("加微信", "私信我", "代刷", "接单", "兼职日结", "点击链接", "VX", "vx")
PUNCT_RE = re.compile(r"[\s\u3000!-/:-@\[-`{-~\u2000-\u206f\u3000-\u303f]+")
TIME_FORMATS = ("%Y-%m-%d %H:%M:%S", "%Y/%m/%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d")


def normalize_time(raw: str) -> str:
    raw = (raw or "").strip()
    if not raw:
        return ""
    if raw.isdigit() and len(raw) >= 10:          # 时间戳
        ts = int(raw[:10])
        return datetime.fromtimestamp(ts).strftime("%Y-%m-%d %H:%M:%S")
    for fmt in TIME_FORMATS:
        try:
            return datetime.strptime(raw, fmt).strftime("%Y-%m-%d %H:%M:%S")
        except ValueError:
            continue
    return ""


def mask_name(name: str) -> str:
    name = (name or "").strip()
    if not name:
        return ""
    if len(name) <= 2:
        return name[0] + "*"
    return name[0] + "*" * (len(name) - 2) + name[-1]


def judge_valid(content: str, min_len: int) -> tuple[int, str]:
    """返回 (is_valid, invalid_reason)"""
    stripped = PUNCT_RE.sub("", content)
    if not stripped:
        return 0, "空内容"
    if len(stripped) < min_len:
        return 0, "过短"
    if any(w in content for w in AD_WORDS):
        return 0, "疑似广告"
    if len(set(stripped)) <= 2 and len(stripped) >= 6:
        return 0, "刷屏重复字"
    return 1, ""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="src", default=str(DEFAULT_IN))
    ap.add_argument("--out", dest="dst", default=str(DEFAULT_OUT))
    ap.add_argument("--min-len", type=int, default=4, help="有效评论最小字数")
    args = ap.parse_args()

    src = Path(args.src)
    if not src.exists():
        print(f"[x] 找不到输入文件：{src}", file=sys.stderr)
        print("    先把 MediaCrawler 导出的 CSV 放到 data/raw/ 下，或改用 --in 指定路径", file=sys.stderr)
        return 1

    seen_ids: set[str] = set()
    seen_hashes: set[str] = set()
    stats = Counter()
    rows_out: list[dict] = []

    with src.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        source_cols = set(reader.fieldnames or [])
        for raw in reader:
            stats["raw"] += 1
            row = {COLUMN_MAP.get(k, k): (v or "").strip()
                   for k, v in raw.items() if COLUMN_MAP.get(k, k) in OUT_FIELDS}

            cid = row.get("comment_id", "")
            content = row.get("content", "")
            if not cid:
                stats["drop_no_id"] += 1
                continue
            if cid in seen_ids:
                stats["drop_dup_id"] += 1
                continue

            chash = hashlib.md5(PUNCT_RE.sub("", content).encode("utf-8")).hexdigest()
            if chash in seen_hashes:
                stats["drop_dup_text"] += 1
                continue

            ok, reason = judge_valid(content, args.min_len)
            if not ok:
                stats["invalid_" + reason] += 1

            seen_ids.add(cid)
            seen_hashes.add(chash)
            row["content_hash"] = chash
            row["is_valid"] = str(ok)
            row["invalid_reason"] = reason
            row["publish_time"] = normalize_time(row.get("publish_time", ""))
            row["user_name"] = mask_name(row.get("user_name", ""))
            row["user_id_hash"] = hashlib.md5(
                (row.get("user_name", "") + cid).encode("utf-8")).hexdigest()[:16]
            row["like_count"] = row.get("like_count") or "0"
            row["reply_count"] = row.get("reply_count") or "0"
            rows_out.append(row)
            stats["kept"] += 1

    dst = Path(args.dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    with dst.open("w", encoding="utf-8-sig", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=OUT_FIELDS, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows_out)

    valid = sum(1 for r in rows_out if r["is_valid"] == "1")
    report = [
        "# 清洗报告",
        "",
        f"- 输入：`{src}`",
        f"- 输出：`{dst}`",
        f"- 原始行数：{stats['raw']}",
        f"- 保留：{stats['kept']}",
        f"- 有效：{valid}（有效率 {valid / max(stats['kept'], 1):.1%}）",
        "",
        "## 丢弃明细",
        "",
    ]
    for k, v in sorted(stats.items()):
        if k in ("raw", "kept"):
            continue
        report.append(f"- {k}：{v}")
    if source_cols:
        report += ["", f"## 原始列名", "", "`" + ", ".join(sorted(source_cols)) + "`"]
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(report), encoding="utf-8")

    print(f"完成：原始 {stats['raw']} → 保留 {stats['kept']}（有效 {valid}）")
    print(f"输出 {dst}")
    print(f"报告 {REPORT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
