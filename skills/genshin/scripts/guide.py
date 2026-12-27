"""Read-only public game references. No PhonePilot, account, or local cache."""
import argparse
from datetime import datetime, timezone
from html.parser import HTMLParser
from http.client import HTTPException
import json
import math
import re
import sys
from urllib.error import URLError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener

WIKI = "https://wiki.biligame.com/ys/"
DATA = "https://gi.yatta.moe/api/v2/chs/"
VIDEO = "https://api.bilibili.com/x/web-interface/view"
ELEMENTS = {"Fire": "火", "Water": "水", "Ice": "冰", "Elec": "雷",
            "Grass": "草", "Wind": "风", "Rock": "岩", "Physical": "物理"}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def get(url):
    request = Request(url, headers={"User-Agent": "PhonePilot/1.0 (game reference lookup)"})
    with build_opener(NoRedirect).open(request, timeout=7) as response:
        raw = response.read(2_000_001)
    if len(raw) > 2_000_000:
        raise ValueError("响应过大，请缩小查询范围")
    payload = json.loads(raw)
    if not isinstance(payload, dict) or "error" in payload:
        raise ValueError("未取得有效资料，请核对名称或改查公开攻略")
    return payload


def keyword(value):
    value = " ".join(value.split())
    if (not 1 <= len(value) <= 64 or re.search(
            r"\d{7}|@|://|[/\\]|\b(?:uid|token|cookie)\b|账号|密码|验证码", value, re.I)):
        raise ValueError("只接受公开游戏关键词，请去掉账号、路径和链接")
    return value


class PlainText(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts = []
        self.hidden = []

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "noscript", "iframe") or (
                tag in ("div", "span") and dict(attrs).get("id") == "toc"):
            self.hidden.append(tag)
        elif self.hidden and self.hidden[-1] == tag:
            self.hidden.append(tag)

    def handle_endtag(self, tag):
        if self.hidden and tag == self.hidden[-1]:
            self.hidden.pop()

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def clean(raw):
    parser = PlainText()
    parser.feed(raw or "")
    parser.close()
    return " ".join(" ".join(parser.parts).replace("\\n", " ").split())


def wiki(**params):
    return get(WIKI + "api.php?" + urlencode(dict(params, format="json")))


def search(term):
    rows = wiki(action="query", list="search", srsearch=keyword(term), srlimit=6)["query"]["search"]
    return {"source": WIKI, "matches": [
        {"title": row["title"], "snippet": clean(row.get("snippet"))[:180],
         "url": WIKI + "index.php?" + urlencode({"curid": int(row["pageid"])})}
        for row in rows]}


def video(bvid):
    """Public metadata only. Do not fetch playback URLs, user IDs or cookies."""
    if not re.fullmatch(r"BV[A-Za-z0-9]{10}", bvid):
        raise ValueError("请传入完整 BV 号，不附带网址和分享参数")
    response = get(VIDEO + "?" + urlencode({"bvid": bvid}))
    if response.get("code") != 0 or (response.get("data") or {}).get("bvid") != bvid:
        raise ValueError("未找到匹配的公开视频资料，请人工核对搜索结果")
    data = response["data"]
    source = "https://www.bilibili.com/video/" + bvid + "/"
    parts = [{"part": int(row["page"]), "title": clean(row["part"]),
              "seconds": int(row["duration"]), "url": source + "?p=" + str(int(row["page"]))}
             for row in data["pages"]]
    return {"title": clean(data["title"]), "author": data["owner"]["name"],
            "publishedUTC": datetime.fromtimestamp(data["pubdate"], timezone.utc).isoformat(),
            "source": source, "parts": parts}


def article(title, section=None, revision=None):
    if section is None:
        data = wiki(action="parse", page=keyword(title), prop="sections|revid", redirects=1)["parse"]
        result = {"sections": [{"index": s["index"], "heading": clean(s["line"])}
                               for s in data["sections"] if str(s["index"]).isdigit()]}
    else:
        if not revision or revision < 1 or section < 0:
            raise ValueError("读取章节需要目录返回的版本号和非负章节编号")
        data = wiki(action="parse", oldid=revision, section=section, prop="text|revid")["parse"]
        if data["revid"] != revision or data["title"] != keyword(title):
            raise ValueError("页面或版本不一致，请重读目录")
        body = clean(data["text"]["*"])
        if not body:
            raise ValueError("本节没有可读正文，请查看原页面")
        result = {"text": body[:2400], "truncated": len(body) > 2400}
    return dict(result, title=data["title"], revision=data["revid"],
                source=WIKI + "index.php?" + urlencode({"oldid": data["revid"]}))


def character(data):
    skills = []
    for talent in data["talent"].values():
        if not talent.get("name"):
            continue
        skill = {"name": talent["name"], "effect": clean(talent.get("description"))}
        for key in ("cooldown", "cost"):
            if talent.get(key) is not None:
                skill[key] = talent[key]
        skills.append(skill)
    if not skills:
        raise ValueError("缺少天赋资料，请查对应形态的 Wiki")
    return {"element": ELEMENTS.get(data.get("element"), data.get("element")),
            "weapon": data.get("weaponType"), "talents": skills}


def monster(data):
    variants = []
    for entry in data["entries"].values():
        resist = entry.get("resistance") or {}
        values = {}
        for element, label in ELEMENTS.items():
            rate = resist.get(element.lower() + "SubHurt")
            if type(rate) in (int, float) and math.isfinite(rate):
                values[label] = round(rate * 100, 2)
        variants.append({"id": entry["id"], "type": entry.get("type"), "baseResistancePct": values})
    tips = [clean(row["description"]) for row in (data.get("tips") or {}).values()
            if row.get("description")]
    return {"variants": variants, "tips": tips,
            "limits": "基础抗性不含实战免疫、护盾、阶段变化及场地效果，缺项表示未知"}


def lookup(kind, name, item_id=None):
    # Match names in memory. Only a public catalog ID goes into a detail URL.
    base = DATA + {"enemy": "monster", "character": "avatar"}[kind]
    term = keyword(name)
    items = get(base)["data"]["items"]
    matches = [(key, row["name"]) for key, row in items.items()
               if key.isascii() and key.isdigit() and term in (row.get("name") or "")]
    exact = [(key, label) for key, label in matches if label == term]
    if item_id is not None:
        exact = [(k, n) for k, n in exact if k == str(item_id)]
        if not exact:
            raise ValueError("编号与名称不匹配，请核对候选项")
    if len(exact) != 1:
        return {"source": base, "candidates": [{"id": k, "name": n} for k, n in (exact or matches)]}
    key, label = exact[0]
    url = base + "/" + key
    data = get(url)["data"]
    if str(data.get("id")) != key or data.get("name") != label:
        raise ValueError("详情与目录不一致，请核对角色或敌人形态")
    result = monster(data) if kind == "enemy" else character(data)
    return dict(result, source=url, name=label)


def main():
    parser = argparse.ArgumentParser(description="检索公开游戏资料，不访问设备或账号")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("search").add_argument("term")
    commands.add_parser("video").add_argument("bvid")
    page = commands.add_parser("wiki")
    page.add_argument("title")
    page.add_argument("--section", type=int)
    page.add_argument("--revision", type=int)
    for kind in ("character", "enemy"):
        sub = commands.add_parser(kind)
        sub.add_argument("name")
        sub.add_argument("--id", type=int)
    args = parser.parse_args()
    if args.command == "search":
        return search(args.term)
    if args.command == "video":
        return video(args.bvid)
    if args.command == "wiki":
        if (args.section is None) != (args.revision is None):
            parser.error("--section 和 --revision 需要一起使用")
        return article(args.title, args.section, args.revision)
    return lookup(args.command, args.name, args.id)


if __name__ == "__main__":
    try:
        print(json.dumps(main(), ensure_ascii=False, allow_nan=False))
    except (OSError, URLError, HTTPException, json.JSONDecodeError, KeyError, TypeError, AttributeError):
        sys.exit("资料暂不可用或格式已变化，请改查其他公开来源")
    except ValueError as exc:
        sys.exit(str(exc))
