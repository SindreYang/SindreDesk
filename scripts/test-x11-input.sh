#!/usr/bin/env bash
# 验证 XDO 动态库实际向 X11 窗口发送鼠标按下/释放与拖动事件。
set -euo pipefail
ldconfig -p | grep -E 'libxdo\.so\.(3|4)' >/dev/null
xvfb-run -a -s '-screen 0 800x600x24' bash -euc '
  log="$(mktemp)"
  stdbuf -oL xev -name sindre-x11-input -geometry 350x350+10+10 >"$log" 2>&1 &
  pid=$!
  trap '\''kill "$pid" 2>/dev/null || true; rm -f "$log"'\'' EXIT
  window="$(timeout 10 xdotool search --sync --onlyvisible --name "^sindre-x11-input$" | head -n 1)"
  xdotool mousemove --window "$window" 100 100
  xdotool click 1
  xdotool click 3
  xdotool mousedown 1 mousemove --window "$window" 200 200 mouseup 1
  sleep 1
  cat "$log"
  python3 - "$log" <<PY
import re, sys
s = open(sys.argv[1]).read()
blocks = re.split(r"\n\s*\n", s)
for event, button in (("ButtonPress", 1), ("ButtonRelease", 1), ("ButtonPress", 3), ("ButtonRelease", 3)):
    assert any(f"{event} event," in b and f"button {button}," in b for b in blocks), (event, button)
assert any("MotionNotify event," in b and "state 0x100" in b for b in blocks), "missing left-button drag"
print("X11 left/right press, release and drag passed")
PY
'
