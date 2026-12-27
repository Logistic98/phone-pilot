"""Synthetic responses only. No credentials, game state, or network calls."""
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

if __name__ == "__main__" and not __package__:
    import sys
    from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parents[3]))

from skills.genshin.scripts import guide


class PublicDataTests(unittest.TestCase):
    def test_video_parts_and_metadata_only(self):
        public_id = "BV" + "X" * 10
        with patch.object(guide, "get") as fetch:
            with self.assertRaises(ValueError):
                guide.video(public_id + "?share=private")
            fetch.assert_not_called()
            fetch.return_value = {"code": 0, "data": {
                "bvid": public_id, "title": "合集", "owner": {"name": "测试作者", "mid": 1},
                "pubdate": 1, "pages": [{"page": 2, "part": "章节", "duration": 40, "cid": 1}]}}
            result = guide.video(public_id)
            self.assertEqual(result["author"], "测试作者")
            self.assertEqual(result["parts"], [{"part": 2, "title": "章节", "seconds": 40,
                                                "url": result["source"] + "?p=2"}])
            self.assertNotIn("mid", str(result))
            fetch.return_value = {"code": -1}
            with self.assertRaises(ValueError):
                guide.video(public_id)

    def test_wiki_search_does_not_send_identifiers(self):
        with patch.object(guide, "get") as fetch:
            for term in ("  ", "UID", "账号信息", "0" * 9, "https://invalid.test", "a@b"):
                with self.assertRaises(ValueError):
                    guide.search(term)
            fetch.assert_not_called()
            fetch.return_value = {"query": {"search": [
                {"title": "条目", "pageid": 1, "snippet": "<b>可见</b><script>隐藏</script>"}]}}
            matches = guide.search("内容 & 分类")["matches"]
            url = urlsplit(fetch.call_args.args[0])
            self.assertEqual(url.hostname, "wiki.biligame.com")
            self.assertEqual(parse_qs(url.query)["srsearch"], ["内容 & 分类"])
            self.assertEqual(matches[0]["snippet"], "可见")

    def test_pin_wiki_revision(self):
        meta = {"title": "条目", "revid": 9}
        toc = {"parse": {**meta, "sections": [{"line": "机制", "index": "3"}]}}
        body = {"parse": {**meta, "text": {"*": '<div id="toc"><div>目录</div></div><p>正文</p>'}}}
        with patch.object(guide, "wiki", side_effect=[toc, body, body, body]) as read:
            title = guide.article("别名")
            self.assertEqual(title["sections"][0]["index"], "3")
            result = guide.article(title["title"], 3, title["revision"])
            self.assertEqual(result["text"], "正文")
            self.assertEqual(read.call_args.kwargs["oldid"], 9)
            for name, rev in [("错页", 9), ("条目", 7)]:
                with self.assertRaises(ValueError):
                    guide.article(name, 3, rev)

    def test_catalog_selection_and_resistance(self):
        items = {key: {"name": "目标"} for key in ("1", "2")}
        catalog = {"data": {"items": items}}
        detail = {"data": {"id": 2, "name": "目标", "entries": {
            "1": {"id": 1, "resistance": {"iceSubHurt": -.1, "fireSubHurt": 0}},
            "2": {"id": 2, "resistance": {"iceSubHurt": .2}}}}}
        with patch.object(guide, "get", side_effect=[catalog, catalog, catalog, detail]) as fetch:
            options = guide.lookup("enemy", "目标")
            self.assertEqual(len(options["candidates"]), 2)
            with self.assertRaises(ValueError):
                guide.lookup("enemy", "目标", 3)
            variants = guide.lookup("enemy", "目标", 2)["variants"]
            self.assertEqual(variants[0]["baseResistancePct"], {"冰": -10, "火": 0})
            self.assertEqual(variants[1]["baseResistancePct"], {"冰": 20})
            for call in fetch.call_args_list:
                self.assertNotIn("目标", call.args[0])
                self.assertFalse(urlsplit(call.args[0]).query)

    def test_character_and_wrong_detail(self):
        catalog = {"data": {"items": {"1": {"name": "角色"}}}}
        detail = {"data": {"name": "角色", "id": 1, "element": "Water", "talent": {
            "3": {"name": "技能", "cooldown": 10, "cost": 50, "description": "<b>文字</b>"}}}}
        with patch.object(guide, "get", side_effect=[catalog, detail, catalog, {"data": {"id": 2}}]):
            who = guide.lookup("character", "角色")
            self.assertEqual(who["element"], "水")
            self.assertEqual(who["talents"][0], {"name": "技能", "effect": "文字",
                                                 "cooldown": 10, "cost": 50})
            with self.assertRaises(ValueError):
                guide.lookup("character", "角色")


if __name__ == "__main__":
    unittest.main()
