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


def screenshot_labels(window_id):
    """通过截图识别真实渲染的标签；不保存或上传完整窗口。"""
    frame = capture_window(window_id, "-resize", "300%", "png:-")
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


def locate_server_field(labels):
    # 必须使用固定的表单文字；测试中会把地址内容清空。
    field = matching(labels, "服务器IP域名")
    if len(field) == 1:
        _, x, y = field[0]
        # 点同一 TextField 的文字区域，避开右侧独立的重置按钮。
        return x, y + 13
    intro = matching(labels, "其他连接配置自动完成", partial=True)
    note = matching(labels, "首次连接会保存服务器身份", partial=True)
    if len(intro) == len(note) == 1:
        _, x, top = intro[0]
        _, _, bottom = note[0]
        if 32 <= bottom - top <= 110:
            # 输入框位于说明和首次连接提示之间，两者都是真实识别的锚点。
            return min(x, 195), (top + bottom) // 2
    return None


def focus_server_field(window_id):
    x, y = wait_for(lambda: locate_server_field(screenshot_labels(window_id)),
                    "visible server field anchors were not recognized")
    click_at(window_id, x, y)


def open_reset_confirmation(window_id):
    """输入框的下一处键盘焦点是其右侧重置按钮。"""
    reset = find_unique(window_id, "重置")
    if reset:
        _, x, y = reset
        click_at(window_id, x, y)
    else:
        focus_server_field(window_id)
        subprocess.run(["xdotool", "key", "Tab", "sleep", "0.2", "space"],
                       check=True, timeout=5)
    wait_for(lambda: find_unique(window_id, "重置服务器配置", partial=True),
             "reset confirmation did not open from the server field")
    print("Reset confirmation is visible.", flush=True)


def confirm_action(window_id, label):
    def buttons():
        labels = screenshot_labels(window_id)
        title = matching(labels, "重置服务器配置", partial=True)
        if len(title) != 1:
            return None
        cancel = matching(labels, "取消")
        reset = matching(labels, "重置")
        pairs = [(c, r) for c in cancel for r in reset
                 if title[0][2] < c[2] and abs(c[2] - r[2]) <= 4 and 12 < r[1] - c[1] < 115]
        return pairs[0] if len(pairs) == 1 else None

    cancel, reset = wait_for(buttons, "reset confirmation buttons were not visually identifiable")
    _, x, y = cancel if label == "取消" else reset
    click_at(window_id, x, y)


def disk_options(path):
    data = path.read_text()
    match = re.search(r"^\[options\]\s*\n((?:[^\[].*\n?)*)", data, re.M)
    if not match:
        return {}
    return dict(re.findall(r"^([\w-]+)\s*=\s*['\"]([^'\"]*)['\"]\s*$", match[1], re.M))


def run(root):
    config = root / "config" / "sindredesk" / "SindreDesk2.toml"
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
            wait_for(lambda: not matching(screenshot_labels(window_id), "重置服务器配置", partial=True)
                     and find_unique(window_id, "局域网兼容模式", partial=True),
                     "cancel did not return to server settings")
            assert all(disk_options(config).get(k) == v for k, v in fixture.items()), "cancel changed settings"
            print("PASS cancel retains all six server values and unrelated preference", flush=True)

            focus_server_field(window_id)
            subprocess.run(["xdotool", "key", "ctrl+a", "BackSpace"], check=True, timeout=5)
            click_label(window_id, "保存")
            wait_for(lambda: find_unique(window_id, "清除原配置", partial=True),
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
                    # 仅在已识别设置弹窗时保留局部合成表单；完整窗口只留在内存。
                    if find_unique(window_id, "局域网兼容模式", partial=True) and width == 420:
                        form = capture_window(window_id, "-crop", "330x270+45+85",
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
