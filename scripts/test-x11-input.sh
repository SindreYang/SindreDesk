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

# 在安装包的真实双角色客户端上核对主窗口尺寸和 X11 原生尺寸约束。
xvfb-run -a -s '-screen 0 1280x800x24' bash -s <<'WINDOW_TEST'
set -euo pipefail
scratch="$(mktemp -d)"
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
export HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/config" XDG_CACHE_HOME="$scratch/cache"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
export GDK_BACKEND=x11 GDK_SCALE=1 GDK_DPI_SCALE=1 LIBGL_ALWAYS_SOFTWARE=1 LC_ALL=C.UTF-8
timeout --signal=TERM --kill-after=2s 45s sindredesk-dual >"$scratch/client.log" 2>&1 &
pid=$!

for ((i=0; i<40; i++)); do
  kill -0 "$pid" 2>/dev/null || break
  windows="$(xdotool search --onlyvisible --name '^SindreDesk$' 2>/dev/null || true)"
  if [[ -n "$windows" ]]; then
    window="${windows%%$'\n'*}"
    geometry="$(xdotool getwindowgeometry "$window" 2>/dev/null || true)"
    hints="$(xprop -id "$window" WM_NORMAL_HINTS 2>/dev/null || true)"
    if grep -Eq 'Geometry: 420x480([[:space:]]|$)' <<<"$geometry" &&
       grep -Eq 'minimum size: 420 by 480([[:space:]]|$)' <<<"$hints" &&
       grep -Eq 'maximum size: 420 by 480([[:space:]]|$)' <<<"$hints"; then
      printf '%s\n%s\n' "$geometry" "$hints"
      echo 'SindreDesk main window and X11 size constraints: fixed 420x480 (1x).'
      exit 0
    fi
  fi
  sleep 0.5
done
printf '%s\n%s\n' "${geometry:-No main-window geometry}" "${hints:-No X11 sizing hints}" >&2
cat "$scratch/client.log" >&2
exit 1
WINDOW_TEST
