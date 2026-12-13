#!/usr/bin/env python3
"""通过 Linux 窗口截图及真实输入验收已安装客户端的配置落盘。"""

import csv
import io
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time


SERVER_OPTIONS = {
    "custom-rendezvous-server": "127.0.0.1:21116",
    "relay-server": "127.0.0.1:21117",
    "api-server": "http://127.0.0.1:21114",
    "key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    "sindre-server-address": "127.0.0.1",
    "sindre-server-fingerprint": "sha256:" + "0" * 64,
}
OTHER_OPTIONS = {"sindre-lan-compat": "N"}


def wait_for(fn, reason):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        result = fn()
        if result is not None and result is not False:
            return result
        time.sleep(0.2)
    raise AssertionError(reason)


def label_key(text):
    return re.sub(r"\W+", "", text)


def capture_window(window_id, *convert_args):
    """只用 import 取帧；图像运算交给 convert。"""
    frame = subprocess.check_output(
        ["import", "-window", window_id, "png:-"], timeout=8)
    return subprocess.check_output(
        ["convert", "png:-", *convert_args], input=frame, timeout=8)


def screenshot_labels(window_id, *crop):
    """通过截图识别真实渲染的标签；不保存或上传完整窗口。"""
    frame = capture_window(window_id, *crop, "-resize", "300%", "png:-")
    tsv = subprocess.check_output(
        ["tesseract", "stdin", "stdout", "-l", "chi_sim+eng", "--psm", "11", "tsv"],
        input=frame, stderr=subprocess.DEVNULL, timeout=10).decode()
    lines = {}
    for row in csv.DictReader(io.StringIO(tsv), delimiter="\t"):
        text = label_key(row.get("text") or "")
        if row["level"] != "5" or not text:
            continue
        key = tuple(row[k] for k in ("page_num", "block_num", "par_num", "line_num"))
        x, y, w, h = (int(row[k]) for k in ("left", "top", "width", "height"))
        lines.setdefault(key, []).append((text, x, y, x + w, y + h))
    labels = []
    for words in lines.values():
        words.sort(key=lambda w: w[1])
        # OCR 可以把同一中文按钮拆成多个词；不要将相隔很远的按钮连成一个。
        groups = []
        for word in words:
            if not groups or word[1] - groups[-1][-1][3] > 36:
                groups.append([])
            groups[-1].append(word)
        for group in groups:
            name = "".join(w[0] for w in group)
            x = (group[0][1] + group[-1][3]) // 6
            y = (min(w[2] for w in group) + max(w[4] for w in group)) // 6
            labels.append((name, x, y))
    return labels


def click_at(window_id, x, y):
    subprocess.run(
        ["xdotool", "mousemove", "--window", window_id, str(x), str(y), "sleep", "0.15", "click", "1"],
        check=True, timeout=5)


def matching(labels, label, *, partial=False):
    key = label_key(label)
    return [item for item in labels if (key in item[0] if partial else key == item[0])]


def find_unique(window_id, label, *, partial=False):
    hits = matching(screenshot_labels(window_id), label, partial=partial)
    return hits[0] if len(hits) == 1 else None


def click_label(window_id, label, *, partial=False):
    _, x, y = wait_for(lambda: find_unique(window_id, label, partial=partial),
                       f"expected one visible label: {label}")
    click_at(window_id, x, y)


def reset_label_bounds(pixels):
    # 两版 Ubuntu 实拍中，重置是服务器字段右端唯一的蓝色双字。
    width, height = 48, 112
    if len(pixels) != width * height * 3:
        return None
    hits = []
    for i in range(width * height):
        r, g, b = pixels[3 * i:3 * i + 3]
        if b - r >= 45 and b - g >= 10 and g - r >= 10:
            hits.append((i % width, i // width))
    if len(hits) < 35:
        return None
    xs, ys = zip(*hits)
    if not 18 <= max(xs) - min(xs) <= 38 or not 8 <= max(ys) - min(ys) <= 23:
        return None
    return 304 + (min(xs) + max(xs)) // 2, 112 + (min(ys) + max(ys)) // 2


def settings_field_row(window_id):
    def locate():
        geometry = subprocess.check_output(
            ["xdotool", "getwindowgeometry", "--shell", window_id], text=True, timeout=5)
        if not re.search(r"^WIDTH=420$", geometry, re.M) or not re.search(r"^HEIGHT=480$", geometry, re.M):
            return None
        return reset_label_bounds(capture_window(
            window_id, "-crop", "48x112+304+112", "+repage",
            "-colorspace", "sRGB", "-depth", "8", "rgb:-"))
    return wait_for(locate, "blue reset control not found in the actual settings field row")


def focus_server_field(window_id):
    _, y = settings_field_row(window_id)
    click_at(window_id, 120, y)


def reset_confirmation_buttons(pixels):
    """识别两版 Ubuntu 实拍中的白色确认框、文字取消和实心重置。"""
    width, height = 330, 308
    if len(pixels) != width * height * 3:
        return None

    def light(x, y):
        return min(pixels[3 * (y * width + x):3 * (y * width + x) + 3])

    # 这两处在弹窗内，另外两处落在变暗的背景上。
    if min(light(15, 61), light(175, 200)) < 235:
        return None
    if max(light(175, 36), light(175, 280)) > 155:
        return None
    cancel, reset = [], []
    for y in range(205, 258):
        for x in range(200, width):
            i = 3 * (y * width + x)
            r, g, b = pixels[i:i + 3]
            if b - r >= 65 and b - g >= 25 and g - r >= 45:
                (cancel if x < 250 else reset).append((x, y))
    if not (90 <= len(cancel) <= 360 and 1000 <= len(reset) <= 2100):
        return None

    def center(hits):
        xs, ys = zip(*hits)
        return ((min(xs) + max(xs)) // 2 + 45, (min(ys) + max(ys)) // 2 + 86)

    left, right = center(cancel), center(reset)
    return (left, right) if 48 <= right[0] - left[0] <= 85 and abs(left[1] - right[1]) <= 5 else None


def visible_reset_confirmation(window_id):
    return reset_confirmation_buttons(capture_window(
        window_id, "-crop", "330x308+45+86", "+repage",
        "-colorspace", "sRGB", "-depth", "8", "rgb:-"))


def open_reset_confirmation(window_id):
    x, y = settings_field_row(window_id)
    click_at(window_id, x, y)
    wait_for(lambda: visible_reset_confirmation(window_id),
             "reset confirmation did not open from the server field")
    print("Reset confirmation and both real buttons are visible.", flush=True)


def confirm_action(window_id, label):
    cancel, reset = wait_for(lambda: visible_reset_confirmation(window_id),
                             "reset confirmation buttons were not visually identifiable")
    click_at(window_id, *(cancel if label == "取消" else reset))


def filled_action_center(pixels, width, height):
    """识别设置页末尾唯一实心蓝按钮，不匹配文字按钮或输入边框。"""
    if len(pixels) != width * height * 3:
        return None
    hits = []
    for i in range(width * height):
        r, g, b = pixels[3 * i:3 * i + 3]
        if b - r >= 65 and b - g >= 25 and g - r >= 45:
            hits.append((i % width, i // width))
    if not 850 <= len(hits) <= 2400:
        return None
    xs, ys = zip(*hits)
    w, h = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
    if not (42 <= w <= 92 and 28 <= h <= 40 and len(hits) >= 0.55 * w * h):
        return None
    return (min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2


def click_settings_save(window_id):
    def locate():
        if visible_reset_confirmation(window_id):
            return None
        return filled_action_center(capture_window(
            window_id, "-crop", "120x175+290+275", "+repage",
            "-colorspace", "sRGB", "-depth", "8", "rgb:-"), 120, 175)
    x, y = wait_for(locate, "the filled Save button was not visible in server settings")
    click_at(window_id, x + 290, y + 275)
    print("Clicked the visible filled Save button in server settings.", flush=True)


def blank_save_warning(window_id):
    # 说明会折成多行；只识别真实提示区域，不依赖按钮文字或精确行分组。
    labels = screenshot_labels(window_id, "-crop", "324x170+48+140", "+repage")
    warning = "".join(item[0] for item in sorted(labels, key=lambda p: (p[2] // 5, p[1])))
    return "清除原配置" in warning or ("请输入服务器" in warning and "请点击" in warning)


def disk_options(path):
    data = path.read_text()
    match = re.search(r"^\[options\]\s*\n((?:[^\[].*\n?)*)", data, re.M)
    if not match:
        return {}
    return dict(re.findall(r"^([\w-]+)\s*=\s*['\"]([^'\"]*)['\"]\s*$", match[1], re.M))


def run(root):
    config = root / "config" / "sindredesk-dual" / "sindredesk-dual2.toml"
    config.parent.mkdir(parents=True)
    fixture = SERVER_OPTIONS | OTHER_OPTIONS
    config.write_text("[options]\n" + "".join(f'{k} = "{v}"\n' for k, v in fixture.items()))
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(root / "config"),
               XDG_CACHE_HOME=str(root / "cache"), XDG_DATA_HOME=str(root / "data"),
               GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1", GDK_SCALE="1", GDK_DPI_SCALE="1")
    log_path = root / "app.log"
    with log_path.open("wb") as log:
        app = subprocess.Popen(["/usr/bin/sindredesk-dual"], env=env, stdout=log, stderr=log)
        window_id = None
        try:
            def desktop_window():
                if app.poll() is not None:
                    raise RuntimeError(f"desktop client exited before the first window: {app.returncode}")
                r = subprocess.run(
                    ["xdotool", "search", "--onlyvisible", "--name", "^SindreDesk$"],
                    capture_output=True, text=True, timeout=3,
                )
                return r.stdout.splitlines()[0] if r.returncode == 0 and r.stdout.strip() else None

            window_id = wait_for(desktop_window, "SindreDesk X11 window never appeared")
            subprocess.run(["xwininfo", "-id", window_id], check=True, timeout=5)
            subprocess.run(["xdotool", "windowactivate", "--sync", window_id], check=True, timeout=5)
            print("SindreDesk X11 window is visible and focused.", flush=True)
            def window_size():
                info = subprocess.check_output(
                    ["xdotool", "getwindowgeometry", "--shell", window_id], text=True, timeout=5)
                return tuple(int(re.search(rf"^{key}=(\d+)$", info, re.M)[1])
                             for key in ("WIDTH", "HEIGHT"))

            last_size = None
            last_change = time.monotonic()

            def ready_gear():
                nonlocal last_size, last_change
                size = window_size()
                if size != last_size:
                    print(f"Window geometry now {size[0]}x{size[1]}.", flush=True)
                    last_size, last_change = size, time.monotonic()
                    return None
                # Flutter 从启动窗口切换为固定尺寸，不能缓存启动时的坐标。
                if time.monotonic() - last_change < 1.2:
                    return None
                width, _ = size
                right = min(width - 20, (width + 440) // 2)
                light_ratio = capture_window(
                    window_id, "-crop", f"26x26+{right-33}+27", "+repage",
                    "-colorspace", "gray", "-threshold", "55%", "-format", "%[fx:mean]", "info:")
                if window_size() != size or not 0.55 < float(light_ratio) < 0.99:
                    return None
                return right - 20, 40

            x, y = wait_for(ready_gear, "settings gear was not painted in stable window")
            print(f"Settings gear pixels rendered at {x},{y} in stable window.", flush=True)
            click_at(window_id, x, y)
            wait_for(lambda: find_unique(window_id, "局域网兼容模式", partial=True),
                     "settings did not visibly open after clicking the gear")
            print("Settings dialog is visible after clicking the gear.", flush=True)
            open_reset_confirmation(window_id)
            confirm_action(window_id, "取消")
            wait_for(lambda: not visible_reset_confirmation(window_id)
                     and find_unique(window_id, "局域网兼容模式", partial=True),
                     "cancel did not return to server settings")
            assert all(disk_options(config).get(k) == v for k, v in fixture.items()), "cancel changed settings"
            print("PASS cancel retains all six server values and unrelated preference", flush=True)

            focus_server_field(window_id)
            subprocess.run(["xdotool", "key", "ctrl+a", "BackSpace"], check=True, timeout=5)
            click_settings_save(window_id)
            wait_for(lambda: blank_save_warning(window_id),
                     "blank ordinary save did not show its warning")
            assert all(disk_options(config).get(k) == v for k, v in fixture.items()), "blank save changed settings"
            print("PASS blank save keeps existing server configuration", flush=True)

            open_reset_confirmation(window_id)
            confirm_action(window_id, "重置")
            wait_for(lambda: all(not disk_options(config).get(k) for k in SERVER_OPTIONS),
                     "confirmed reset did not clear all six persisted options")
            wait_for(lambda: not matching(screenshot_labels(window_id), "局域网兼容模式", partial=True),
                     "settings stayed open after reset")
            assert all(disk_options(config).get(k) == v for k, v in OTHER_OPTIONS.items()), "reset altered unrelated settings"
            print("PASS confirmed reset clears only server configuration", flush=True)
        except Exception:
            # 只截右上角工具栏，不保存可能含设备标识的完整窗口。
            diagnostics = os.environ.get("SINDREDESK_TEST_DIAGNOSTICS")
            if window_id and diagnostics:
                try:
                    window = subprocess.check_output(
                        ["xdotool", "getwindowgeometry", "--shell", window_id], text=True, timeout=5)
                    width = int(re.search(r"^WIDTH=(\d+)$", window, re.M)[1])
                    # 桌面正文最大宽 440，居中且两侧至少留 20；工具栏与窗口右边并不对齐。
                    right = min(width - 20, (width + 440) // 2)
                    crop = f"128x76+{max(0, right - 128)}+0"
                    print(f"Capturing centered content toolbar crop {crop} in {width}px window", flush=True)
                    pixels = capture_window(window_id, "-crop", crop, "+repage", "png:-")
                    (Path(diagnostics) / "settings-toolbar.png").write_bytes(pixels)
                    # 两层弹窗会将主页角落二次变暗。只截独立测试确认框的中央区域。
                    edge = float(capture_window(window_id, "-crop", "6x8+393+12",
                                 "+repage", "-colorspace", "gray", "-format", "%[fx:mean]", "info:"))
                    if width == 420 and edge < 0.27:
                        popup = capture_window(window_id, "-crop", "330x308+45+86",
                                               "+repage", "png:-")
                        (Path(diagnostics) / "reset-confirmation.png").write_bytes(popup)
                    # 仅在已识别设置弹窗时保留局部合成表单；完整窗口只留在内存。
                    if find_unique(window_id, "局域网兼容模式", partial=True) and width == 420:
                        form = capture_window(window_id, "-crop", "350x365+35+55",
                                              "+repage", "png:-")
                        (Path(diagnostics) / "settings-form.png").write_bytes(form)
                except (OSError, TypeError, ValueError, subprocess.SubprocessError) as exc:
                    print(f"Could not capture toolbar: {exc}", flush=True)
            print(f"Desktop client exit status: {app.poll()}", flush=True)
            print("Desktop client startup output:", flush=True)
            print(log_path.read_text(errors="replace")[-6000:], flush=True)
            subprocess.run(["xwininfo", "-root", "-tree"], check=False, timeout=5)
            raise
        finally:
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="sindredesk-reset-") as tmp:
        run(Path(tmp))
