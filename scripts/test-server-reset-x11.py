#!/usr/bin/env python3
"""通过 Linux 无障碍树点击已安装客户端，检查隔离配置的实际落盘。"""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

import pyatspi
from gi.repository import Gio, GLib


SERVER_OPTIONS = {
    "custom-rendezvous-server": "127.0.0.1:21116",
    "relay-server": "127.0.0.1:21117",
    "api-server": "http://127.0.0.1:21114",
    "key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    "sindre-server-address": "127.0.0.1",
    "sindre-server-fingerprint": "sha256:" + "0" * 64,
}
OTHER_OPTIONS = {"sindre-lan-compat": "N"}


def descendants(node):
    """遍历包含当前弹窗的无障碍节点。"""
    yield node
    for child in node:
        if child is not None:
            yield from descendants(child)


def wait_for(fn, reason):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        try:
            result = fn()
        except GLib.Error:
            # Flutter 可能在两次读取间更新无障碍树。
            time.sleep(0.1)
            continue
        if result is not None and result is not False:
            return result
        time.sleep(0.1)
    raise AssertionError(reason)


def visible(node):
    state = node.getState()
    return state.contains(pyatspi.STATE_SHOWING) and state.contains(pyatspi.STATE_VISIBLE)


def action_nodes(label, role=None):
    """只返回有可见区域的已渲染控件。"""
    for node in descendants(pyatspi.Registry.getDesktop(0)):
        if (node.name or "").strip().split("\n")[0] != label or (role is not None and node.getRole() != role) or not visible(node):
            continue
        try:
            bounds = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
        except NotImplementedError:
            continue
        if bounds.width > 0 and bounds.height > 0:
            yield node, bounds


def click(label):
    def last_visible_button():
        # Flutter/GTK 在不同版本上可能把有动作的控件标为 panel。
        matches = list(action_nodes(label, pyatspi.ROLE_PUSH_BUTTON)) or list(action_nodes(label))
        return matches[-1] if matches else None

    _, box = wait_for(last_visible_button, f"missing button: {label}")
    subprocess.run(
        ["xdotool", "mousemove", str(box.x + box.width // 2), str(box.y + box.height // 2), "click", "1"],
        check=True,
    )


def text_visible(text):
    return any(text in (node.name or "") and visible(node)
               for node in descendants(pyatspi.Registry.getDesktop(0)))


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
               GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1", GTK_MODULES="atk-bridge")
    env.pop("NO_AT_BRIDGE", None)
    # Minimal Xvfb sessions do not start a desktop accessibility client.
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                  GLib.Variant("(ssv)", ("org.a11y.Status", "ScreenReaderEnabled", GLib.Variant("b", True))),
                  None, Gio.DBusCallFlags.NONE, 5000, None)
    pyatspi.Registry.getDesktop(0)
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
            subprocess.run(["xdotool", "windowfocus", "--sync", window_id], check=True, timeout=5)
            print("SindreDesk X11 window is visible and focused; checking accessibility separately.", flush=True)
            click("设置")
            wait_for(lambda: text_visible("首次连接会保存服务器身份"), "settings modal never opened")
            click("重置")
            wait_for(lambda: text_visible("重置服务器配置？"), "reset dialog never opened")
            click("取消")
            wait_for(lambda: not text_visible("重置服务器配置？"), "reset dialog did not close")
            assert all(disk_options(config).get(k) == v for k, v in fixture.items()), "cancel changed settings"
            print("PASS cancel retains all six server values and unrelated preference", flush=True)

            # 通过真实输入框的键盘事件清空地址，不直接写配置。
            find_entry = lambda: next(action_nodes("服务器 IP / 域名", pyatspi.ROLE_TEXT), None) or next(
                action_nodes("服务器 IP / 域名", pyatspi.ROLE_ENTRY), None)
            _, entry = wait_for(find_entry, "server address entry not accessible")
            subprocess.run(["xdotool", "mousemove", str(entry.x + 10), str(entry.y + entry.height // 2),
                            "click", "1", "key", "ctrl+a", "BackSpace"], check=True)
            click("保存")
            wait_for(lambda: text_visible("清除原配置请点击"), "blank ordinary save did not show its warning")
            assert all(disk_options(config).get(k) == v for k, v in fixture.items()), "blank save changed settings"
            print("PASS blank save keeps existing server configuration", flush=True)

            click("重置")
            wait_for(lambda: text_visible("重置服务器配置？"), "second reset dialog never opened")
            click("重置")
            wait_for(lambda: all(not disk_options(config).get(k) for k in SERVER_OPTIONS),
                     "confirmed reset did not clear all six persisted options")
            wait_for(lambda: not text_visible("首次连接会保存服务器身份"), "settings stayed open after reset")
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
                    subprocess.run(["import", "-window", window_id, "-crop", crop, "+repage",
                                    str(Path(diagnostics) / "settings-toolbar.png")], check=True, timeout=5)
                except (OSError, TypeError, ValueError, subprocess.SubprocessError) as exc:
                    print(f"Could not capture toolbar: {exc}", flush=True)
            print(f"Desktop client exit status: {app.poll()}", flush=True)
            print("Desktop client startup output:", flush=True)
            print(log_path.read_text(errors="replace")[-6000:], flush=True)
            subprocess.run(["xwininfo", "-root", "-tree"], check=False, timeout=5)
            desktop = pyatspi.Registry.getDesktop(0)
            print(f"Accessibility desktop application count: {desktop.childCount}", flush=True)
            print("Named accessibility nodes (including hidden):", flush=True)
            for node in descendants(desktop):
                if node.name:
                    print(node.getRoleName(), repr(node.name), f"visible={visible(node)}", flush=True)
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
