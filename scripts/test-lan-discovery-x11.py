#!/usr/bin/env python3
"""实际点击局域网设备页，验收指定测试对端的出现、消失和重发现。"""
import csv
import io
import re
import subprocess
import sys
import time


def windows():
    result = subprocess.run(
        ["xdotool", "search", "--onlyvisible", "--name", "^SindreDesk$"],
        capture_output=True, text=True, timeout=5)
    return result.stdout.splitlines()


def parse_labels(tsv):
    by_line = {}
    for row in csv.DictReader(io.StringIO(tsv), delimiter="\t"):
        if row["level"] != "5" or not row["text"].strip():
            continue
        key = tuple(row[k] for k in ("page_num", "block_num", "par_num", "line_num"))
        x, y, w, h = (int(row[k]) for k in ("left", "top", "width", "height"))
        by_line.setdefault(key, []).append((x, y, x + w, y + h, row["text"]))
    labels = []
    for words in by_line.values():
        words.sort()
        groups = []
        for word in words:
            if not groups or word[0] - groups[-1][-1][2] > 32:
                groups.append([])
            groups[-1].append(word)
        for group in groups:
            name = re.sub(r"\s+", "", "".join(word[4] for word in group))
            x = (group[0][0] + group[-1][2]) // 6
            y = (min(word[1] for word in group) + max(word[3] for word in group)) // 6
            labels.append((name, x, y))
    return labels


def capture_window(window_id):
    return subprocess.check_output(["import", "-window", window_id, "png:-"], timeout=8)


def crop_window(window_id, crop, *args):
    return subprocess.check_output(["convert", "png:-", "-crop", crop, "+repage", *args],
                                   input=capture_window(window_id), timeout=8)


def capture_labels(window_id):
    frame = capture_window(window_id)
    sized = subprocess.check_output(["convert", "png:-", "-resize", "300%", "png:-"],
                                    input=frame, timeout=8)
    tsv = subprocess.check_output(
        ["tesseract", "stdin", "stdout", "-l", "chi_sim+eng", "--psm", "11", "tsv"],
        input=sized, stderr=subprocess.DEVNULL, timeout=10)
    return parse_labels(tsv.decode())


def wait_for(check, message, seconds=30):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        result = check()
        if result:
            return result
        time.sleep(0.35)
    raise AssertionError(message)


def click_label(window_id, label):
    def find():
        hits = [(x, y) for name, x, y in capture_labels(window_id) if label in name]
        return hits[0] if len(hits) == 1 else None
    x, y = wait_for(find, f"真实窗口中未识别到唯一的 {label}")
    subprocess.run(["xdotool", "mousemove", "--window", window_id, str(x), str(y),
                    "sleep", "0.15", "click", "1"], check=True, timeout=5)


def switch_control_role(window_id):
    def locate():
        out = subprocess.check_output(["xdotool", "getwindowgeometry", "--shell", window_id],
                                      text=True, timeout=4)
        if not re.search(r"^WIDTH=420$", out, re.M) or not re.search(r"^HEIGHT=480$", out, re.M):
            return None
        width, height = 48, 26
        crop = crop_window(window_id, "48x26+307+27", "-colorspace", "gray", "-depth", "8", "gray:-")
        if len(crop) != width * height:
            return None
        points = [(i % width, i // width) for i, shade in enumerate(crop) if shade < 110]
        if not 24 <= len(points) <= 280:
            return None
        xs, ys = zip(*points)
        if not 11 <= max(xs) - min(xs) <= 25 or not 6 <= max(ys) - min(ys) <= 23:
            return None
        return 307 + (min(xs) + max(xs)) // 2, 27 + (min(ys) + max(ys)) // 2

    # 双角色包默认是被控端。切换图标紧邻设置左侧，实际出现控制端标签才算成功。
    x, y = wait_for(locate, "双角色界面未找到切换图标")
    subprocess.run(["xdotool", "mousemove", "--window", window_id, str(x), str(y),
                    "sleep", "0.15", "click", "1"], check=True, timeout=5)
    print("Clicked the visible dual-role switch.", flush=True)


def run(phase, peer_ip):
    wid = wait_for(lambda: next(iter(windows()), None), "SindreDesk 桌面窗口未出现")
    if phase == "initial":
        subprocess.run(["xdotool", "windowactivate", "--sync", wid], check=True, timeout=8)
        switch_control_role(wid)
        click_label(wid, "局域网设备")
    click_label(wid, "刷新设备")
    def observed():
        labels = [label for label, _, _ in capture_labels(wid)]
        peer_visible = any(re.search(rf"(?<![\d.]){re.escape(peer_ip)}(?![\d.])", label)
                           for label in labels)
        if phase == "disconnected":
            return not peer_visible and any("暂未发现设备" in label for label in labels)
        return peer_visible

    wait_for(observed, f"{phase}: 实际刷新后对端列表不符合预期")
    print(f"PASS LAN {phase}: checked the real client device list", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "diagnostic":
        wid = next(iter(windows()), None)
        if wid:
            # 仅输出右上导航局部，测试实例的设备编号与其余配置不随工件上传。
            sys.stdout.buffer.write(crop_window(wid, "135x184+275+8", "png:-"))
    else:
        run(sys.argv[1], sys.argv[2])
