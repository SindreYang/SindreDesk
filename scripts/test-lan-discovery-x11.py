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


def capture_labels(window_id):
    frame = subprocess.check_output(["import", "-window", window_id, "png:-"], timeout=8)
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


def run(phase, peer_ip):
    wid = wait_for(lambda: next(iter(windows()), None), "SindreDesk 桌面窗口未出现")
    if phase == "initial":
        subprocess.run(["xdotool", "windowactivate", "--sync", wid], check=True, timeout=8)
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
    run(sys.argv[1], sys.argv[2])
