"""Synthetic checks only. No network, recorded game data, or device required."""
import json
import os
import struct
import unittest
from contextlib import nullcontext
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

if __name__ == "__main__" and not __package__:
    import sys
    from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parents[3]))

from skills.genshin.scripts import pilot


class SkillTests(unittest.TestCase):
    def test_camera_turn(self):
        for width, height in ((640, 296), (640, 480)):
            def turn(dx, start, now, goal):
                return pilot.turn_plan(width, height, (320, height/2), dx, start, now, goal)
            right = turn(64, 350, 10, 20)["swipe"]
            self.assertAlmostEqual(right["toX"], .55)
            left = turn(64, 10, 350, 20)["swipe"]
            self.assertAlmostEqual(left["toX"], .4)
            self.assertEqual(left["toY"], left["y"])
            self.assertEqual(turn(64, 35, 35, 200)["state"], "recheck")
            self.assertEqual(turn(-64, 24, 359, 1)["state"], "aligned")
            self.assertEqual(turn(64, 5, 105, 250)["state"], "recheck")
            with self.assertRaises(ValueError):
                turn(0, 0, 30, 50)
            with self.assertRaises(ValueError):
                turn(64, 0, float("nan"), 50)

    def test_confirm_fresh_unique_and_same_session(self):
        status = dict(enabled=True, live=True, usbConnected=True, multipleDevices=False,
                      pointerReady=True, peers=1, frames=10, frameAgeMs=1, size=[4, 2],
                      reconnectCount=0)
        box = dict(text="Ａ 目标", confidence=.9, x=.2, y=.3)
        def frame(index, *rows):
            return {"ocrFrame": index, "elements": rows}

        def run(*responses):
            with patch.object(pilot.subprocess, "check_output",
                              side_effect=[json.dumps(row) for row in responses]) as cmd:
                res = pilot.confirm_label(2, "a目标")
                self.assertTrue(all(c.args[0][1] in ("status", "observe") for c in cmd.call_args_list))
                return res["state"]

        good = (status, frame(3, box), frame(4, box))
        self.assertEqual(run(*good, status), "visible")
        self.assertEqual(run(status, frame(3, box, box)), "ambiguous")
        self.assertEqual(run(status, frame(2, box)), "recheck")
        self.assertEqual(run({**status, "enabled": False}), "recheck")
        for change in ({"size": [2, 4]}, {"reconnectCount": 1}, {"enabled": False}):
            self.assertEqual(run(*good, {**status, **change}), "recheck")
        for change in ({"confidence": .2}, {"text": "a目标二"}, {"x": .6}):
            self.assertEqual(run(status, frame(3, box), frame(4, {**box, **change}),
                                 {"timeout": True}), "timeout")

    def test_hud_guard_uses_preview_coordinates(self):
        for height in (296, 480):
            samples = [("512", "210", "FBFFFA", "35"), ("514", "214", "abcdef", "0")]
            markers = pilot.hud_anchors(640, height, samples)
            plan = pilot.move_plan(640, height, (110, height*.75), 0, 6, markers, climb=True)
            self.assertEqual(plan["steps"][0]["stopWhenGone"], [
                {"x": .8, "y": 210/height, "rgb": "FBFFFA", "tolerance": 35},
                {"x": 514/640, "y": 214/height, "rgb": "abcdef", "tolerance": 0}])
            self.assertIn("stopIfStill", plan)
        self.assertEqual(pilot.hud_anchors(640, 296, None), [])
        for rows in (samples[:1], samples * 4, samples[:1] * 2):
            with self.assertRaises(ValueError):
                pilot.hud_anchors(640, 296, rows)
        for row in [("nan", "4", "123456", "0"), ("2", "296", "abcdef", "30"),
                    ("2", "4", "#FFFFFF", "0"), ("2", "4", "FFFZZZ", "0"),
                    ("2", "4", "ffffff", "65"), ("2", "4", "ffffff", "1.5")]:
            with self.assertRaises(ValueError):
                pilot.hud_anchors(640, 296, [samples[0], row])

    def test_hover_direction(self):
        for width, height in [(640, 296), (640, 480)]:
            points = [(145, 80), (433, 208)]
            opposite = [(width-x-1, height-y-1) for x, y in points]
            for observed, result in (
                ([(143, 81), (431, 212)], "aligned"), (opposite, "opposite"),
                ([points[0], opposite[1]], "unknown"), (points[:1], "unknown"),
                ([(145, 80), (float("nan"), 208)], "unknown"),
            ):
                self.assertEqual(pilot.pointer_alignment(width, height, points, observed), result)
            self.assertEqual(pilot.pointer_alignment(width, height, points*2, points*2), "unknown")
            self.assertEqual(pilot.pointer_alignment(width, height, points[:1]*2, points[:1]*2), "unknown")

    def test_edge_step(self):
        for hold in (.2, .35, 2, 8):
            plan = pilot.move_plan(640, 296, (110, 226), 25, hold, edge=True)
            self.assertEqual(len(plan["steps"]), 1)
            self.assertEqual(plan["steps"][0]["path"][0]["hold"], min(.35, hold))
            self.assertNotIn("stopIfStill", plan)

    def test_lookup_priority(self):
        results = pilot.searches("关卡 & 分支", "活动", "版本", author=" 测试作者 ")
        self.assertEqual([r["query"] for r in results], [
            "原神 关卡 & 分支 版本 测试作者", "原神 活动 版本 测试作者",
            "原神 关卡 & 分支 版本", "原神 活动 版本"])
        for result in results:
            self.assertEqual(result["webQuery"], "site:bilibili.com/video/ " + result["query"])
            link = urlsplit(result["url"])
            self.assertEqual(link.hostname, "search.bilibili.com")
            self.assertEqual(parse_qs(link.query), {"keyword": [result["query"]]})
        self.assertEqual(len(pilot.searches("活动", "活动")), 1)
        with self.assertRaises(ValueError):
            pilot.searches(" ")

    def test_author_is_not_persisted(self):
        pilot.searches("任务", author="测试作者")
        default = pilot.searches("任务", "系列")
        self.assertEqual(default, pilot.searches("任务", "系列", author="  "))
        self.assertEqual([r["query"] for r in default], ["原神 任务", "原神 系列"])
        self.assertTrue(all(r["author"] is None for r in default))

    def test_stage_before_series_and_other_authors(self):
        plans = pilot.searches("活动", "系列", "本期", "关卡", author="测试作者")
        self.assertEqual([p["author"] for p in plans], ["测试作者"] * 3 + [None] * 3)
        self.assertEqual(plans[0]["query"], "原神 活动 关卡 本期 测试作者")
        self.assertEqual(plans[3]["query"], "原神 活动 关卡 本期")
        self.assertEqual(plans[2]["seriesQuery"], 'site:bilibili.com/video/ "系列" "活动" 本期 测试作者')
        self.assertEqual(plans[-1]["seriesQuery"], 'site:bilibili.com/video/ "系列" "活动" 本期')
        self.assertTrue(all("本期" in p["query"] for p in plans))
        self.assertEqual(len(pilot.searches("活动关卡", "活动关卡", stage="关卡")), 1)

    def test_progress(self):
        self.assertEqual(pilot.progress([60, 61, 59], "above", True), "locate_above")
        self.assertEqual(pilot.progress([8], "below", True), "locate_below")
        self.assertEqual(pilot.progress([60, 61, 59], "above"), "stalled")
        self.assertEqual(pilot.progress([8, 9, 13]), "diverging")
        self.assertEqual(pilot.progress([16, 13, 10]), "closer")
        self.assertEqual(pilot.progress([18, 7, 13]), "recheck")
        for readings in ([], [4, 5], [7, None, 4], [True, 1, 2], [1, 2, float("inf")]):
            self.assertEqual(pilot.progress(readings), "unknown")

    def test_movement(self):
        for height in (296, 480):
            for angle, dx, dy in ((0, 0, -1), (90, 1, 0), (180, 0, 1), (-90, -1, 0)):
                plan = pilot.move_plan(640, height, (100, height*.8), angle, 4)
                step = plan["steps"][0]
                end = step["path"][0]
                self.assertAlmostEqual((end["x"]-step["x"])*640, dx*height*.12)
                self.assertAlmostEqual(end["y"]-step["y"], dy*.12)
                self.assertTrue(step["steerable"])
                self.assertLess(plan["stopIfStill"], end["hold"])
        self.assertNotIn("stopIfStill", pilot.move_plan(640, 480, (90, 409), 0, .3))
        for values in ((480, 640, (80, 518), 0, 2), (640, 480, (480, 300), 0, 2),
                       (640, 480, (90, 415), 0, 9), (640, 480, (90, 400), float("nan"), 1)):
            with self.assertRaises(ValueError):
                pilot.move_plan(*values)

    def test_climb_bounds(self):
        for requested in (.35, 1.6, 2.25, 2.75, 8):
            flow = pilot.move_plan(640, 296, (126, 226), 0, requested, climb=True)
            hold = flow["steps"][0]["path"][0]["hold"]
            self.assertEqual(hold, min(requested, 3.5))
            if hold >= 1.6:
                self.assertEqual(flow["stopIfStill"], min(hold, 2.75))
                self.assertLess(flow["motionRegion"]["width"], .2)
            else:
                self.assertNotIn("stopIfStill", flow)
        with self.assertRaises(ValueError):
            pilot.move_plan(640, 296, (126, 226), 0, 2, climb=True, edge=True)

    def test_dialogue(self):
        white, gold = bytes([255]*4), bytes([50, 192, 244, 255])
        for h in (296, 480):
            w = 640
            pixels = bytearray(w*h*4)
            s = h / 480

            def mark(x, y, radius, color):
                half = round(radius*s)
                for j in range(round(y)-half, round(y)+half):
                    start = (w*j + round(x)-half)*4
                    pixels[start:start+8*half] = color*(2*half)

            self.assertEqual(pilot.dialogue_state(pixels, w, h), "unknown")
            mark(30*s, 20*s, 5, white)
            mark(w/2, h*.82, 6, gold)
            mark(w/2, h-15*s, 3, gold)
            self.assertEqual(pilot.dialogue_state(pixels, w, h), "unknown")
            mark(54*s, 20*s, 5, white)
            self.assertEqual(pilot.dialogue_state(pixels, w, h), "ready")
            mark(w/2, h-15*s, 9, gold)
            self.assertEqual(pilot.dialogue_state(pixels, w, h), "waiting")
            self.assertEqual(pilot.dialogue_state(pixels[:-1], w, h), "unknown")
            self.assertEqual(pilot.dialogue_state(pixels, h, w), "unknown")

    def test_inset_dialogue(self):
        image = bytearray(640*296*4)
        for x, y, color in ((85, 17, bytes([255]*4)), (105, 17, bytes([255]*4)),
                            (320, 220, bytes([50, 192, 244, 255]))):
            for row in range(y-4, y+4):
                index = 4*(row*640+x-4)
                image[index:index+32] = color*8
        self.assertEqual(pilot.dialogue_state(image, 640, 296), "waiting")
        for row in range(276, 280):
            index = 4*(row*640+318)
            image[index:index+16] = bytes([50, 192, 244, 255])*4
        self.assertEqual(pilot.dialogue_state(image, 640, 296), "ready")

    def test_no_repeat_on_same_dialogue(self):
        gate = pilot.DialogueGate()
        self.assertFalse(gate.update(1, "ready"))
        self.assertFalse(gate.update(1, "ready"))
        self.assertTrue(gate.update(2, "ready"))
        for idx, state in enumerate(("ready", "waiting", "ready", "ready", "unknown", "waiting", "ready"), 3):
            self.assertFalse(gate.update(idx, state))
        self.assertTrue(gate.update(10, "ready"))

    def test_health_guard(self):
        for height, s in ((296, 296/480), (480, 1), (296, 296/360)):
            pixels = bytearray(640*height*4)
            self.assertEqual(pilot.health_state(pixels, 640, height), "unknown")
            start = (round(height-29*s)*640+round(320-62*s))*4
            pixels[start:start+8] = bytes([80, 92, 221, 255])*2
            self.assertEqual(pilot.health_state(pixels, 640, height), "low")
            pixels[start:start+180] = bytes([32, 218, 153, 255])*45
            self.assertEqual(pilot.health_state(pixels, 640, height), "green")
            self.assertEqual(pilot.health_state(pixels[:-4], 640, height), "unknown")

    def test_recovery_requires_fresh_authorized_video(self):
        healthy = dict(enabled=True, live=True, usbConnected=True, multipleDevices=False,
                       peers=1, pointerReady=True, frameAgeMs=25)
        with patch.object(pilot.subprocess, "check_output", return_value=json.dumps(healthy)) as status:
            self.assertTrue(pilot.ready_to_read("phonectl"))
            for key, value in (("enabled", False), ("live", False), ("usbConnected", False),
                               ("multipleDevices", True), ("peers", 2), ("pointerReady", False),
                               ("frameAgeMs", -1), ("frameAgeMs", 500)):
                with self.subTest(key=key, value=value):
                    status.return_value = json.dumps({**healthy, key: value})
                    self.assertFalse(pilot.ready_to_read("phonectl"))

    def test_video_resize_requires_recheck(self):
        small, large = (bytes(32), 4, 2), (bytes(48), 6, 2)
        with patch.object(pilot, "subscription", return_value=nullcontext(None)), \
             patch.object(pilot, "read_frame", side_effect=[small, large, large]):
            frames = pilot.live_frames(5)
            self.assertEqual(next(frames), (small, False))
            self.assertEqual(next(frames), (large, True))
            self.assertEqual(next(frames), (large, False))
            frames.close()

    def test_video_recovery(self):
        frame = (bytes(32), 4, 2)
        with patch.object(pilot, "subscription", side_effect=lambda _: nullcontext(None)) as opened, \
             patch.object(pilot, "ready_to_read", return_value=True), \
             patch.object(pilot, "read_frame", side_effect=[frame, EOFError(), frame, EOFError()]):
            frames = pilot.live_frames(5)
            self.assertEqual(next(frames), (frame, False))
            self.assertEqual(next(frames), (frame, True))
            with self.assertRaises(EOFError):
                next(frames)
            self.assertEqual(opened.call_count, 2)
        with patch.object(pilot, "subscription", return_value=nullcontext(None)) as opened, \
             patch.object(pilot, "ready_to_read", return_value=False), \
             patch.object(pilot, "read_frame", side_effect=[frame, TimeoutError()]):
            with self.assertRaises(EOFError):
                list(pilot.live_frames(5))
            self.assertEqual(opened.call_count, 1)
        with patch.object(pilot, "live_frames", return_value=((frame, flag) for flag in (False, True))), \
             patch.object(pilot, "dialogue_state", return_value="ready"):
            self.assertTrue(pilot.watch(5)["recheck"])

    def test_stream(self):
        read, write = os.pipe()
        with os.fdopen(read, "rb", buffering=0) as reader:
            with os.fdopen(write, "wb", buffering=0) as writer:
                with self.assertRaises(TimeoutError):
                    pilot.read_frame(reader, timeout=.01)
                writer.write(struct.pack(">4sHH", b"BGRA", 4, 2)+bytes(32))
                self.assertEqual(pilot.read_frame(reader), (bytes(32), 4, 2))
                writer.write(struct.pack(">4sHH", b"BGRA", 2, 4))
                with self.assertRaises(ValueError):
                    pilot.read_frame(reader)
                writer.write(struct.pack(">4sHH", b"BGRA", 4, 2)+bytes(3))
            with self.assertRaises(EOFError):
                pilot.read_frame(reader)


if __name__ == "__main__":
    unittest.main()
