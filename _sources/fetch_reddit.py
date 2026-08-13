#!/usr/bin/env python3
"""Archive r/ArcRaiders text posts (selftext > MIN_LEN) + their comment trees as Markdown.

Source: Arctic Shift (public Reddit archive). Two phases:
  1) paginate all posts (time-segmented, parallel), keep substantial text posts -> JSONL cache
  2) per kept post: fetch comments via link_id, render post + comment tree to Markdown

Usage: fetch_reddit.py <out_dir> <jsonl_cache> [min_len]
Note on scores: Arctic Shift captures items shortly after creation, so `score`/
`num_comments` are usually NOT the final Reddit values. Text is complete.
"""
import sys, os, re, json, time, urllib.request, urllib.parse, datetime as dt
from concurrent.futures import ThreadPoolExecutor, as_completed

SUB = "ArcRaiders"
API = "https://arctic-shift.photon-reddit.com/api"
UA = {'User-Agent': 'research-archival/1.0 (ARC Raiders text archive)'}
RETRIEVED = "2026-06-15"
SUB_START = dt.datetime(2021, 4, 1)
NOW = dt.datetime(2026, 6, 15)
MIN_LEN = 1000
MAX_COMMENTS = 1500          # safety cap per post
DEAD = ('[removed]', '[deleted]', '')

def get(url, tries=6):
    delay = 2
    for a in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            if e.code in (429, 502, 503) and a < tries - 1:
                time.sleep(delay); delay = min(delay * 2, 30); continue
            raise
        except Exception:
            if a < tries - 1:
                time.sleep(delay); delay = min(delay * 2, 30); continue
            raise

def month_segments():
    segs = []
    y, m = SUB_START.year, SUB_START.month
    while dt.datetime(y, m, 1) < NOW:
        start = dt.datetime(y, m, 1)
        m2, y2 = (m % 12 + 1, y + (1 if m == 12 else 0))
        end = dt.datetime(y2, m2, 1)
        segs.append((int(start.timestamp()), int(end.timestamp())))
        y, m = y2, m2
    return segs

def collect_segment(seg):
    start, end = seg
    cur = start
    kept = []
    # Robust pagination: advance by the last-seen timestamp until the window is
    # exhausted. Do NOT stop on a short page (<100) — under load the API can
    # return a partial page that is not the true end of the window.
    while cur < end:
        url = f"{API}/posts/search?subreddit={SUB}&limit=100&sort=asc&after={cur}&before={end}"
        d = get(url); data = d.get('data', d)
        if not data:
            break
        for p in data:
            st = (p.get('selftext') or '').strip()
            if st in DEAD or len(st) < MIN_LEN:
                continue
            kept.append({
                'id': p.get('id'), 'title': p.get('title', ''), 'selftext': st,
                'author': p.get('author', ''), 'created_utc': p.get('created_utc'),
                'permalink': p.get('permalink', ''), 'url': p.get('url', ''),
                'link_flair_text': p.get('link_flair_text'),
                'score': p.get('score'), 'num_comments': p.get('num_comments'),
            })
        nxt = data[-1]['created_utc'] + 1
        if nxt <= cur:           # guard against stalling on identical timestamps
            nxt = cur + 1
        cur = nxt
    return kept

def phase1(jsonl_cache):
    if os.path.exists(jsonl_cache) and os.path.getsize(jsonl_cache) > 0:
        posts = [json.loads(l) for l in open(jsonl_cache, encoding='utf-8') if l.strip()]
        print(f"[phase1] cache hit: {len(posts)} posts", flush=True)
        return posts
    segs = month_segments()
    all_posts = []
    with ThreadPoolExecutor(max_workers=4) as ex:
        futs = {ex.submit(collect_segment, s): s for s in segs}
        for i, fut in enumerate(as_completed(futs), 1):
            try:
                kept = fut.result()
            except Exception as e:
                print(f"[phase1] segment error: {e}", flush=True); kept = []
            all_posts += kept
            print(f"[phase1] {i}/{len(segs)} segments, kept so far={len(all_posts)}", flush=True)
    all_posts.sort(key=lambda p: p.get('created_utc') or 0)
    with open(jsonl_cache, 'w', encoding='utf-8') as f:
        for p in all_posts:
            f.write(json.dumps(p, ensure_ascii=False) + "\n")
    print(f"[phase1] DONE kept={len(all_posts)} -> {jsonl_cache}", flush=True)
    return all_posts

def fetch_comments(post_id):
    out = []
    seen = set()
    cur = 0
    while len(out) < MAX_COMMENTS:
        url = f"{API}/comments/search?link_id={post_id}&limit=100&sort=asc"
        if cur:
            url += f"&after={cur}"
        d = get(url); data = d.get('data', d)
        if not data:
            break
        for c in data:
            if c.get('id') in seen:
                continue
            seen.add(c.get('id'))
            out.append({
                'id': c.get('id'), 'parent_id': c.get('parent_id', ''),
                'author': c.get('author', ''), 'body': (c.get('body') or '').strip(),
                'created_utc': c.get('created_utc'), 'score': c.get('score'),
            })
        nxt = data[-1]['created_utc'] + 1
        if nxt <= cur:
            nxt = cur + 1
        cur = nxt
    return out

def render_tree(comments, post_id):
    kids = {}
    for c in comments:
        kids.setdefault(c['parent_id'], []).append(c)
    for v in kids.values():
        v.sort(key=lambda c: c.get('created_utc') or 0)
    lines = []
    def walk(parent, depth):
        for c in kids.get(parent, []):
            if c['body'] in DEAD:
                continue
            pad = "  " * depth
            body = c['body'].replace("\n", "\n" + pad + "  ")
            au = c['author'] or '[unknown]'
            lines.append(f"{pad}- **{au}**: {body}")
            walk("t1_" + c['id'], depth + 1)
    walk("t3_" + post_id, 0)
    return "\n".join(lines)

def slug(title):
    s = re.sub(r'[^a-zA-Z0-9]+', '-', title.lower()).strip('-')
    return (s[:60] or 'post')

def load_timeline(path):
    import calendar
    tl = json.load(open(path, encoding='utf-8'))
    for r in tl:
        # interpret patch date as UTC midnight (created_utc is UTC); note that
        # patch notes give only day-resolution, so era boundaries are ±1 day fuzzy
        d = dt.datetime.strptime(r['date'], '%Y-%m-%d')
        r['ts'] = calendar.timegm(d.timetuple())
    tl.sort(key=lambda r: r['ts'])
    return tl

def era_for(cu, timeline):
    """Return the folder of the last update whose date <= post date."""
    folder = timeline[0]['folder']
    for r in timeline:
        if cu >= r['ts']:
            folder = r['folder']
        else:
            break
    return folder

def write_post(post, out_dir, timeline):
    pid = post['id']
    cu = post.get('created_utc') or 0
    datestr = dt.datetime.utcfromtimestamp(cu).strftime('%Y-%m-%d') if cu else 'undated'
    era = era_for(cu, timeline)
    era_dir = os.path.join(out_dir, era)
    os.makedirs(era_dir, exist_ok=True)
    fname = f"{datestr}_{pid}_{slug(post['title'])}.md"
    out_path = os.path.join(era_dir, fname)
    if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
        return ('skip', pid)
    try:
        comments = fetch_comments(pid)
        tree = render_tree(comments, pid)
        permalink = "https://www.reddit.com" + post.get('permalink', f"/r/{SUB}/comments/{pid}/")
        flair = post.get('link_flair_text') or ''
        created_iso = dt.datetime.utcfromtimestamp(cu).isoformat() if cu else ''
        fm = [
            "---",
            f"title: {json.dumps(post['title'], ensure_ascii=False)}",
            f"source: {permalink}",
            f"subreddit: r/{SUB}",
            f"author: {post.get('author','')}",
            f"created_utc: {created_iso}",
            f"flair: {flair}",
            f"archived_via: Arctic Shift (scores/counts = capture-time, not final)",
            f"retrieved: {RETRIEVED}",
            "---", "",
            f"# {post['title']}", "",
            f"*Posted by u/{post.get('author','')} on {datestr}"
            + (f" · flair: {flair}" if flair else "") + "*", "",
            post['selftext'], "",
        ]
        if post.get('url') and not post['url'].startswith('https://www.reddit.com'):
            fm.append(f"Link: {post['url']}\n")
        if tree:
            fm += ["---", "", f"## Comments ({len(comments)})", "", tree, ""]
        else:
            fm += ["---", "", "## Comments", "", "*(none archived)*", ""]
        with open(out_path, 'w', encoding='utf-8') as f:
            f.write("\n".join(fm))
        return ('ok', pid)
    except Exception as e:
        return ('error', f"{pid}: {type(e).__name__} {e}")

def write_timeline_md(out_dir, timeline, posts):
    # count posts per era
    cnt = {}
    for p in posts:
        cnt[era_for(p.get('created_utc') or 0, timeline)] = cnt.get(era_for(p.get('created_utc') or 0, timeline), 0) + 1
    lines = ["# r/ArcRaiders — posts by update era", "",
             "Every post sits in the subfolder of the update that was current when it",
             "was posted. Filenames start with the post date (chronologically sorted).",
             "Update dates come from the official patch notes (`../../arcraiders.com/news/`).",
             "", "| Folder | from date | Version | Update | Posts |",
             "|---|---|---|---|---:|"]
    for r in timeline:
        lines.append(f"| `{r['folder']}` | {r['date']} | {r['version']} | "
                     f"{r['codename']} | {cnt.get(r['folder'], 0)} |")
    open(os.path.join(out_dir, 'TIMELINE.md'), 'w', encoding='utf-8').write("\n".join(lines) + "\n")

def phase2(posts, out_dir, timeline):
    os.makedirs(out_dir, exist_ok=True)
    write_timeline_md(out_dir, timeline, posts)
    counts = {'ok': 0, 'skip': 0, 'error': 0}
    errors = []
    with ThreadPoolExecutor(max_workers=6) as ex:
        futs = {ex.submit(write_post, p, out_dir, timeline): p for p in posts}
        for i, fut in enumerate(as_completed(futs), 1):
            s, info = fut.result()
            counts[s] += 1
            if s == 'error':
                errors.append(info)
            if i % 200 == 0:
                print(f"[phase2] {i}/{len(posts)} ok={counts['ok']} skip={counts['skip']} err={counts['error']}", flush=True)
    with open(os.path.join(out_dir, '_fetch.log'), 'w', encoding='utf-8') as f:
        f.write(f"r/{SUB} text posts (selftext>{MIN_LEN}) + comments, via Arctic Shift, {RETRIEVED}\n")
        f.write(f"posts={len(posts)} {counts}\n\n")
        if errors:
            f.write("ERRORS:\n" + "\n".join(errors[:200]) + "\n")
    print(f"[phase2] DONE {counts}", flush=True)

def main():
    out_dir = sys.argv[1]
    jsonl_cache = sys.argv[2]
    timeline_path = sys.argv[3] if len(sys.argv) > 3 else '_sources/update_timeline.json'
    global MIN_LEN
    if len(sys.argv) > 4:
        MIN_LEN = int(sys.argv[4])
    timeline = load_timeline(timeline_path)
    posts = phase1(jsonl_cache)
    phase2(posts, out_dir, timeline)

if __name__ == '__main__':
    main()
