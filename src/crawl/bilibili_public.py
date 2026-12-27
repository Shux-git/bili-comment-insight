# -*- coding: utf-8 -*-
"""B 站公开评论采集（只采公开可见的一级评论，GET 公开接口，不登录、不并发）。

用法：
    python src/crawl/bilibili_public.py --pages 6

输出：
    data/raw/comments_raw.csv   # 原始评论（列名对齐 clean.py 的 COLUMN_MAP）
    data/raw/videos_raw.csv     # 视频元信息（用于补 dim_up / dim_video）
    output/crawl_report.md
"""

from __future__ import annotations

import argparse
import csv
import json
import random
import time
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RAW_COMMENTS = ROOT / "data" / "raw" / "comments_raw.csv"
RAW_VIDEOS = ROOT / "data" / "raw" / "videos_raw.csv"
REPORT = ROOT / "output" / "crawl_report.md"

# 2026-12-27 从 B 站热门接口选出的 3 条评论较多的公开视频（不同 UP、不同话题）
DEFAULT_BVIDS = [
    "BV1QiSLzqEJK",   # 不该让奶奶看b站的（生活/娱乐）
    "BV1TZSYzjENX",   # 侠客行（影视/动画）
    "BV1mDSJzCE8c",   # 这些高端食材为啥满大街都是？（知识/三农）
]

UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"
COMMENT_FIELDS = [
    "comment_id", "parent_comment_id", "video_id", "nickname", "content",
    "like_count", "sub_comment_count", "create_time", "ip_location",
]
VIDEO_FIELDS = [
    "bvid", "aid", "title", "up_name", "up_mid", "pubdate", "duration",
    "view", "like", "coin", "favorite", "share", "reply", "url", "collected_at",
]


def get_json(url: str, retries: int = 2) -> dict:
    last_err = None
    for attempt in range(retries + 1):
        try:
            req = urllib.request.Request(
                url,
                headers={"User-Agent": UA, "Referer": "https://www.bilibili.com/", "Accept": "application/json"},
            )
            with urllib.request.urlopen(req, timeout=20) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:  # 网络/限流重试，但绝不并发
            last_err = exc
            if attempt < retries:
                time.sleep(2.0 * (attempt + 1))
    raise RuntimeError(f"请求失败：{url} -> {last_err}")


def fmt_time(ts: int) -> str:
    return datetime.fromtimestamp(int(ts)).strftime("%Y-%m-%d %H:%M:%S")


def fetch_video(bvid: str) -> dict:
    data = get_json(f"https://api.bilibili.com/x/web-interface/view?bvid={bvid}")
    if data.get("code") != 0:
        raise RuntimeError(f"视频信息失败 {bvid}: {data.get('code')} {data.get('message')}")
    v = data["data"]
    stat = v.get("stat") or {}
    return {
        "bvid": v.get("bvid", bvid),
        "aid": v.get("aid"),
        "title": v.get("title", ""),
        "up_name": (v.get("owner") or {}).get("name", ""),
        "up_mid": (v.get("owner") or {}).get("mid", ""),
        "pubdate": fmt_time(v["pubdate"]) if v.get("pubdate") else "",
        "duration": v.get("duration", 0),
        "view": stat.get("view", 0),
        "like": stat.get("like", 0),
        "coin": stat.get("coin", 0),
        "favorite": stat.get("favorite", 0),
        "share": stat.get("share", 0),
        "reply": stat.get("reply", 0),
        "url": f"https://www.bilibili.com/video/{v.get('bvid', bvid)}",
        "collected_at": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
    }


def fetch_comments(aid: int, bvid: str, pages: int):
    rows, seen = [], set()
    for page in range(1, pages + 1):
        url = f"https://api.bilibili.com/x/v2/reply/main?type=1&oid={aid}&mode=3&next={page}&ps=20"
        data = get_json(url)
        if data.get("code") != 0:
            print(f"[warn] {bvid} page={page} code={data.get('code')} {data.get('message')}，停止该视频")
            break
        d = data.get("data") or {}
        replies = d.get("replies") or []
        if not replies:
            break
        for rep in replies:
            cid = str(rep.get("rpid", ""))
            if not cid or cid in seen:
                continue
            seen.add(cid)
            content = (rep.get("content") or {}).get("message", "") or ""
            member = rep.get("member") or {}
            control = rep.get("reply_control") or {}
            rows.append(
                {
                    "comment_id": cid,
                    "parent_comment_id": "",
                    "video_id": bvid,
                    "nickname": member.get("uname", ""),
                    "content": content,
                    "like_count": rep.get("like", 0),
                    "sub_comment_count": rep.get("rcount", 0),
                    "create_time": fmt_time(rep.get("ctime", 0)) if rep.get("ctime") else "",
                    "ip_location": control.get("location") or "IP属地：未知",
                }
            )
        cursor = d.get("cursor") or {}
        print(f"  {bvid} page={page} got={len(replies)} total={len(rows)} next={cursor.get('next')}")
        if cursor.get("is_end"):
            break
        # 合规：顺序请求 + 随机停顿 1.0~1.6 秒，不并发
        time.sleep(random.uniform(1.0, 1.6))
    return rows


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pages", type=int, default=6, help="每个视频最多翻几页（每页约 20 条一级评论）")
    ap.add_argument("--bvid", action="append", default=None, help="可重复指定 BVID；不传用内置 3 条视频")
    args = ap.parse_args()
    bvids = args.bvid or DEFAULT_BVIDS

    all_comments, videos = [], []
    for bvid in bvids:
        print(f"[video] {bvid}")
        try:
            meta = fetch_video(bvid)
        except Exception as exc:
            print(f"[warn] 跳过 {bvid}: {exc}")
            continue
        videos.append(meta)
        all_comments.extend(fetch_comments(int(meta["aid"]), meta["bvid"], args.pages))
        time.sleep(random.uniform(1.0, 1.6))

    RAW_COMMENTS.parent.mkdir(parents=True, exist_ok=True)
    with RAW_COMMENTS.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=COMMENT_FIELDS, extrasaction="ignore")
        w.writeheader()
        w.writerows(all_comments)
    with RAW_VIDEOS.open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=VIDEO_FIELDS, extrasaction="ignore")
        w.writeheader()
        w.writerows(videos)

    lines = [
        "# B 站公开评论采集报告",
        "",
        f"- 采集时间：{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}",
        f"- 视频数：{len(videos)}，每个视频最多 {args.pages} 页",
        f"- 一级评论原始条数：{len(all_comments)}",
        "- 采集方式：B 站公开接口 `/x/web-interface/view` 与 `/x/v2/reply/main`，仅一级公开评论，不登录、不并发、每请求间隔 1.0–1.6 秒",
        "",
        "## 视频明细",
        "",
        "| BVID | 标题 | UP 主 | 评论接口总数 | 本次采集 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for v in videos:
        n = sum(1 for c in all_comments if c["video_id"] == v["bvid"])
        lines.append(f"| {v['bvid']} | {v['title']} | {v['up_name']} | {v['reply']} | {n} |")
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(lines), encoding="utf-8")

    print(f"完成：视频 {len(videos)} 条，评论 {len(all_comments)} 条 -> {RAW_COMMENTS}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())