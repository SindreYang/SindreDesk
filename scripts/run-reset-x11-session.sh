#!/usr/bin/env bash
# 在隔离的 Xvfb 会话用真实窗口管理器处理激活、焦点与鼠标输入。
set -euo pipefail
openbox --sm-disable &
wm=$!
trap 'kill "$wm" 2>/dev/null || true; wait "$wm" 2>/dev/null || true' EXIT
for _ in $(seq 1 40); do
  # xprop 通常用 # 打印 WINDOW 类型属性，不是 =。
  if xprop -root _NET_SUPPORTING_WM_CHECK | grep -Eq '^_NET_SUPPORTING_WM_CHECK\(WINDOW\):[[:space:]]*window id [#=][[:space:]]*0x0*[1-9a-fA-F][0-9a-fA-F]*[[:space:]]*
    /usr/bin/python3 /checks/test-server-reset-x11.py
    exit 0
  fi
  kill -0 "$wm"
  sleep 0.25
done
echo "Openbox did not register an X11 window manager" >&2
exit 1
; then
    /usr/bin/python3 /checks/test-server-reset-x11.py
    exit 0
  fi
  kill -0 "$wm"
  sleep 0.25
done
echo "Openbox did not register an X11 window manager" >&2
exit 1
