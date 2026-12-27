"""Optional Genshin helpers. Only standard library and PhonePilot's public CLI."""
import argparse
from contextlib import closing, contextmanager
import json
import math
from pathlib import Path
import select
import struct
import subprocess
import sys
import time
import unicodedata
from urllib.parse import urlencode

CLI = Path.home() / "Library/Application Support/PhonePilot/bin/phonectl"


def searches(task, series="", version="", stage="", *, author=""):
    """Optionally search a public creator's posts before the full site."""
    task, series, stage = task.strip(), series.strip(), stage.strip()
    if not task:
        raise ValueError("需要当前目标或任务名")
    names = [task]
    if stage and stage not in task:
        names.insert(0, f"{task} {stage}")
    if series:
        names.append(series)
    results = []
    for creator in dict.fromkeys((author.strip(), "")):
        for name in dict.fromkeys(names):
            query = " ".join(filter(None, ("原神", name, version.strip(), creator)))
            entry = {
                "author": creator or None,
                "query": query,
                "webQuery": "site:bilibili.com/video/ " + query,
                "url": "https://search.bilibili.com/all?" + urlencode({"keyword": query}),
            }
            if name == series and series != task:
                # Parts may be listed only in a collection or another video's description.
                terms = ['"' + v.replace('"', '') + '"' for v in (series, task)]
                entry["seriesQuery"] = "site:bilibili.com/video/ " + " ".join(
                    filter(None, (*terms, version.strip(), creator)))
            results.append(entry)
    return results


def progress(distances, level="unknown", aligned=False):
    """Assess recent readings from one waypoint. Never select a direction blindly."""
    if level not in ("above", "below", "same", "unknown"):
        raise ValueError("高低提示无效")
    if not distances or any(type(d) not in (int, float) or not math.isfinite(d) or d < 0
                            for d in distances[-3:]):
        return "unknown"
    if aligned and level in ("above", "below"):
        return "locate_" + level
    if len(distances) < 3:
        return "unknown"
    a, b, c = distances[-3:]
    if c - a >= 3 and c >= b >= a:
        return "diverging"
    if max(a, b, c) - min(a, b, c) <= 2:
        return "stalled"
    return "closer" if a >= b >= c else "recheck"


def pointer_alignment(width, height, targets, observed):
    """Require two independent hover readings in the same landscape preview."""
    if width <= height or height <= 0 or len(targets) != 2 or len(observed) != 2:
        return "unknown"
    if any(not (0 <= x < width and 0 <= y < height) for x, y in (*targets, *observed)):
        return "unknown"
    if any(abs(a - b) < .2 * height for a, b in zip(*targets)):
        return "unknown"
    def matches(points):
        return all(math.dist(a, b) <= .04 * height for a, b in zip(points, observed))
    if matches(targets):
        return "aligned"
    if matches([(width - 1 - x, height - 1 - y) for x, y in targets]):
        return "opposite"
    return "unknown"


def turn_plan(width, height, origin, drag, before, current, target):
    """Calibrate a single horizontal camera drag from visible compass headings."""
    if not all(math.isfinite(v) and 0 <= v < 360 for v in (before, current, target)):
        raise ValueError("方位角应在 0 度至 360 度之间，不含 360 度")
    x, y = origin
    if not (width > height > 0 and .24 <= x/width <= .76 and .25 <= y/height <= .62):
        raise ValueError("请在横屏画面中部重新选择无控件的起点")
    if not .02 <= abs(drag)/width <= .25:
        raise ValueError("校准距离应为画面宽度的 2% 至 25%")
    measured = (current - before + 180) % 360 - 180
    remaining = (target - current + 180) % 360 - 180
    if abs(remaining) <= 3:
        return {"state": "aligned"}
    if not 4 <= abs(measured) <= 90:
        return {"state": "recheck"}
    # Never extrapolate beyond the observed drag. Recalibrate after every turn.
    step = math.copysign(min(abs(remaining), abs(measured), 45), remaining)
    end = max(.20, min(.80, (x + drag * step / measured) / width))
    if abs(end - x/width)*width < 2:
        return {"state": "recheck"}
    return {"state": "turn", "remainingDegrees": remaining,
            "swipe": {"x": x/width, "y": y/height, "toX": end, "toY": y/height, "duration": .25}}


def hud_anchors(width, height, samples):
    """Convert pixel positions and iphone_sample colours to flow conditions."""
    if not samples:
        return []
    if not 2 <= len(samples) <= 6 or not width > height > 0:
        raise ValueError("请在同一横屏画面内选择 2 至 6 个标记点")
    anchors, positions = [], set()
    for sx, sy, rgb, threshold in samples:
        x, y, tolerance = float(sx), float(sy), int(threshold)
        if not (0 <= x < width and 0 <= y < height) or (x, y) in positions:
            raise ValueError("标记点需在画面内且不能重复")
        if (len(rgb) != 6 or any(c not in "0123456789abcdefABCDEF" for c in rgb)
                or not 0 <= tolerance <= 64):
            raise ValueError("标记颜色应为 6 位十六进制，容差为 0 至 64 的整数")
        positions.add((x, y))
        anchors.append({"x": x / width, "y": y / height, "rgb": rgb, "tolerance": tolerance})
    return anchors


def move_plan(width, height, origin, direction, hold, anchors=(), *, edge=False, climb=False):
    """Turn a confirmed joystick position and visual direction into one press."""
    x, y = origin
    if not (width > height > 0 and 0 < x < width * .42 and height * .55 < y < height):
        raise ValueError("请在当前横屏画面的左下方重新定位摇杆")
    if not (0.2 <= hold <= 8 and math.isfinite(direction)):
        raise ValueError("保持时间应在 0.2 到 8 秒之间，方向必须是有限数")
    if edge and climb:
        raise ValueError("先确认角色已进入攀爬状态，窄路与攀爬模式不能同时使用")
    if edge:
        hold = min(hold, .35)
    if climb:
        # Ample time to see slow progress, short enough to reassess stamina.
        hold = min(hold, 3.5)
    angle = math.radians(direction)
    radius = min(.12 * height, .9 * min(x, height - y))
    end = {"x": (x + radius * math.sin(angle)) / width,
           "y": (y - radius * math.cos(angle)) / height, "duration": .17, "hold": hold}
    step = {"x": x / width, "y": y / height, "path": [end], "steerable": True}
    if anchors:
        step["stopWhenGone"] = list(anchors)
    plan = {"steps": [step]}
    if climb and hold >= 1.6:
        plan.update(stopIfStill=min(hold, 2.75),
                    motionRegion={"x": .42, "y": .37, "width": .16, "height": .35})
    elif hold >= 1.6:
        plan.update(stopIfStill=1.6, motionRegion={"x": .21, "y": .27, "width": .53, "height": .38})
    return plan


def dialogue_state(pixels, width, height):
    """Classify the default landscape HUD in a packed BGRA stream. No text/UID output."""
    if len(pixels) != width * height * 4 or width <= height or height < 240:
        return "unknown"
    # Wide phones inset the dialogue controls and place the speaker higher.
    # Evaluate each layout separately so unrelated highlights cannot combine.
    if width / height > 16 / 9:
        scale = height / 360
        state = _dialogue_layout(pixels, width, height, scale, (width-640*scale)/2,
                                 height-92*scale, height-22*scale)
        if state != "unknown":
            return state
    scale = height / 480
    return _dialogue_layout(pixels, width, height, scale, 0, height*.82, height-15*scale)


def _dialogue_layout(pixels, width, height, scale, inset, speaker, indicator):

    def count(cx, cy, rx, ry, gold=False):
        hits = 0
        for y in range(max(0, round(cy-ry*scale)), min(height, round(cy+ry*scale))):
            for x in range(max(0, round(cx-rx*scale)), min(width, round(cx+rx*scale))):
                i = (y * width + x) * 4
                b, g, r = pixels[i:i+3]
                if gold:
                    hits += int(r > 168 and g > 122 and b < 119 and r - b > 88)
                else:
                    hits += int(min(r, g, b) > 165)
        return hits / (scale * scale)

    # Yellow scenery and a white minimap icon can mimic the name and
    # diamond together. Require the text next to the playback icon and
    # a compact highlight on the shaded lower dialogue panel.
    if count(inset+54*scale, 20*scale, 11, 7) < 22:
        return "unknown"
    if not 14 <= count(width/2, speaker, 62, 11, True) <= 670:
        return "unknown"
    if count(inset+30*scale, 20*scale, 9, 9) < 43:
        return "unknown"
    center = count(width/2, indicator, 5, 8, True)
    total = count(width/2, indicator, 9, 9, True)
    if not (4 <= total <= 87 and center >= .75*total):
        return "waiting"
    return "ready"


class DialogueGate:
    """Emit once, then require the indicator to disappear before rearming."""

    def __init__(self):
        self.last = None
        self.ready = 0
        self.misses = 0
        self.armed = True

    def update(self, frame_id, state):
        if self.last is not None and frame_id <= self.last:
            return False
        self.last = frame_id
        if state != "ready":
            self.ready = 0
            self.misses += 1
            if self.misses >= 2:
                self.armed = True
            return False
        self.misses = 0
        self.ready += 1
        if self.armed and self.ready >= 2:
            self.armed = False
            return True
        return False


def health_state(pixels, width, height):
    """Conservative colour guard, not an HP or character identifier."""
    if len(pixels) != width * height * 4 or width <= height or height < 240:
        return "unknown"
    # The HUD has a wider layout on phones. Sample the ends of the
    # coloured segment, not the digits or the background below the bar.
    scale = min(width / 640, height / 360)
    # Check the start and the first third of the bar. Avoid the white digits.
    def stripe(y, scale, offset, span):
        start = round(width/2 - offset*scale)
        danger = green = 0
        for x in range(start, start+max(2, round(span*scale))):
            i = (y*width+x)*4
            b, g, r = pixels[i:i+3]
            danger += int(r > 177 and r-g > 65 and r-b > 85)
            green += int(108 < r < 196 and g > 174 and g-r > 34 and b < 105)
        return danger, green
    healthy = False
    for size in (scale, height / 480):
        y = round(height - 29*size)
        red, start = stripe(y, size, 62, 7)
        if red >= 2:
            return "low"
        if start >= round(4*size) and stripe(y, size, 28, 7)[1] >= round(4*size):
            healthy = True
    return "green" if healthy else "unknown"


def read_frame(stream, timeout=1.0):
    deadline = time.monotonic() + timeout

    def exact(size):
        data = bytearray()
        while len(data) < size:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([stream], [], [], remaining)[0]:
                raise TimeoutError("实时画面超时")
            part = stream.read(size - len(data))
            if not part:
                raise EOFError("实时画面已关闭")
            data.extend(part)
        return data

    tag, width, height = struct.unpack(">4sHH", exact(8))
    if tag != b"BGRA" or not 0 < height < width <= 640:
        raise ValueError("画面格式变化，需重新确认横屏")
    return exact(width * height * 4), width, height


@contextmanager
def subscription(cli):
    process = subprocess.Popen([cli, "video", "--local"], stdout=subprocess.PIPE, bufsize=0)
    try:
        yield process.stdout
    finally:
        process.stdout.close()
        if process.poll() is None:
            process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def link_ready(status):
    return (status.get("enabled") is True and status.get("live") is True
            and status.get("usbConnected") is True and status.get("multipleDevices") is False
            and status.get("peers") == 1 and status.get("pointerReady") is True
            and 0 <= status.get("frameAgeMs", -1) < 500)


def ready_to_read(cli):
    return link_ready(json.loads(subprocess.check_output([cli, "status"], timeout=1)))


def confirm_label(after, label, seconds=3, cli=CLI):
    """Read only. Require one unique label in two fresh observations of the same view."""
    def normalize(text):
        return "".join(unicodedata.normalize("NFKC", text).casefold().split())

    expected = normalize(label)
    if not expected or len(label) > 128 or not 0 <= after <= 10**12 or not 0 < seconds <= 10:
        raise ValueError("请提供有效的回执帧号、目标文字和最长等待时间")
    deadline = time.monotonic() + seconds

    def read(*args):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        return json.loads(subprocess.check_output([cli, *args], timeout=remaining))

    def session():
        status = read("status")
        if not link_ready(status) or status.get("frames", -1) < after:
            return None
        return (status.get("size"), status.get("pointerMapping"), status.get("reconnectCount"))

    try:
        start = session()
        if start is None:
            return {"state": "recheck"}
        previous = None
        while time.monotonic() < deadline:
            params = {"after": after, "timeout": max(0, deadline - time.monotonic())}
            obs = read("observe", json.dumps(params))
            if obs.get("timeout"):
                break
            if obs.get("error") or obs.get("ocrFrame", -1) <= after:
                return {"state": "recheck"}
            after = obs["ocrFrame"]
            matches = [box for box in obs.get("elements", [])
                       if normalize(box.get("text", "")) == expected]
            if len(matches) > 1:
                return {"state": "ambiguous"}
            if not matches or matches[0].get("confidence", 0) < .7:
                previous = None
                continue
            point = (matches[0]["x"], matches[0]["y"])
            if previous and math.dist(point, previous) <= .035:
                if session() != start:
                    return {"state": "recheck"}
                return {"state": "visible", "ocrFrame": after}
            previous = point
    except (TimeoutError, subprocess.TimeoutExpired):
        pass
    return {"state": "timeout"}


def live_frames(seconds, cli=CLI):
    """Read only. On a single bounded resubscription invalidate all action state."""
    end = time.monotonic() + seconds
    size = None
    for attempt in range(2):
        with subscription(cli) as stream:
            first = True
            while (remaining := end - time.monotonic()) > 0:
                try:
                    frame = read_frame(stream, timeout=min(1, remaining))
                except (EOFError, TimeoutError) as error:
                    if isinstance(error, TimeoutError) and size and time.monotonic() >= end:
                        return
                    if first or attempt:
                        raise
                    break
                recheck = (first and attempt == 1) or (size is not None and frame[1:] != size)
                first = False
                size = frame[1:]
                yield frame, recheck
            else:
                return
        # Never concatenate a partial payload with a new stream or re-enable control.
        if time.monotonic() >= end or not ready_to_read(cli):
            raise EOFError("视频中断，请重新核对设备和控制状态")


def watch(seconds):
    """Subscribe only if a controller has not already opened the video channel."""
    gate, last = DialogueGate(), None
    with closing(live_frames(seconds)) as frames:
        for serial, (frame, recheck) in enumerate(frames, 1):
            if recheck:
                return {"dialogue": "unknown", "recheck": True, "size": frame[1:]}
            last = dialogue_state(*frame)
            if gate.update(serial, last):
                return {"dialogue": last, "size": frame[1:]}
    return {"dialogue": "waiting" if last == "waiting" else "unknown"}


def main():
    parser = argparse.ArgumentParser(description="原神攻略检索、路线检查、摇杆规划和字幕状态检测，不发送控制输入")
    commands = parser.add_subparsers(dest="command", required=True)
    lookup = commands.add_parser("search")
    lookup.add_argument("task")
    lookup.add_argument("--series", default="")
    lookup.add_argument("--version", default="")
    lookup.add_argument("--stage", default="")
    lookup.add_argument("--author", default="", help="仅本次优先检索的公开作者名，留空时搜索全站")
    route = commands.add_parser("progress")
    route.add_argument("distances", nargs="+", type=float)
    route.add_argument("--level", choices=("above", "below", "same", "unknown"), default="unknown")
    route.add_argument("--aligned", action="store_true")
    turn = commands.add_parser("turn", help="根据一次试转前后的方位角规划下一次转镜头")
    turn.add_argument("--size", nargs=2, type=int, required=True)
    turn.add_argument("--origin", nargs=2, type=float, required=True)
    turn.add_argument("--drag", type=float, required=True)
    turn.add_argument("--headings", nargs=3, type=float, required=True, metavar=("BEFORE", "NOW", "TARGET"))
    confirm = commands.add_parser("confirm", help="只读核对动作后连续两次识别的目标文字")
    confirm.add_argument("--after", type=int, required=True)
    confirm.add_argument("--label", required=True)
    confirm.add_argument("--seconds", type=float, default=3)
    move = commands.add_parser("move")
    move.add_argument("--size", nargs=2, type=int, required=True, metavar=("W", "H"))
    move.add_argument("--stick", nargs=2, type=float, required=True, metavar=("X", "Y"))
    move.add_argument("--angle", type=float, required=True)
    move.add_argument("--hold", type=float, required=True)
    move.add_argument("--anchor", nargs=4, action="append", metavar=("X", "Y", "RGB", "TOLERANCE"),
                      help="重复传入 2 至 6 个同一状态的标记点，全部消失时提前松手")
    terrain = move.add_mutually_exclusive_group()
    terrain.add_argument("--edge", action="store_true", help="窄路或崖边仅移动一次，保持最多 0.35 秒")
    terrain.add_argument("--climb", action="store_true", help="已在攀爬时缩小画面检测区域，单次保持最多 3.5 秒")
    align = commands.add_parser("alignment")
    align.add_argument("--size", nargs=2, type=int, required=True)
    for flag in ("--target", "--observed"):
        align.add_argument(flag, nargs=2, type=float, required=True, action="append")
    talk = commands.add_parser("dialogue")
    talk.add_argument("--seconds", type=int, choices=range(1, 11), default=3)
    args = parser.parse_args()
    if args.command == "search":
        result = searches(args.task, args.series, args.version, args.stage, author=args.author)
    elif args.command == "progress":
        result = {"progress": progress(args.distances, args.level, args.aligned)}
    elif args.command == "turn":
        result = turn_plan(*args.size, args.origin, args.drag, *args.headings)
    elif args.command == "confirm":
        result = confirm_label(args.after, args.label, args.seconds)
    elif args.command == "move":
        anchors = hud_anchors(*args.size, args.anchor)
        result = move_plan(*args.size, args.stick, args.angle, args.hold, anchors,
                           edge=args.edge, climb=args.climb)
    elif args.command == "alignment":
        result = {"alignment": pointer_alignment(*args.size, args.target, args.observed)}
    else:
        result = watch(args.seconds)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, EOFError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
