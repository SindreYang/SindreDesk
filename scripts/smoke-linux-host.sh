#!/usr/bin/env bash
# Launch the actual Flutter Host in a virtual X11 display and require Dart main
# to run. ELF dependency inspection alone cannot detect a mismatched AOT snapshot.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "用法: bash scripts/smoke-linux-host.sh <Flutter bundle 目录>" >&2; exit 2; }
BUNDLE="$(cd "$1" && pwd)"
APP_NAME=sindredesk-host
if [[ -x "$BUNDLE/sindredesk-dual" ]]; then APP_NAME=sindredesk-dual; fi
BINARY="$BUNDLE/$APP_NAME"
LAUNCHER="$BUNDLE/start-$APP_NAME"
[[ -x "$BINARY" ]] || { echo "缺少 Host 可执行文件: $BINARY" >&2; exit 1; }
command -v xvfb-run >/dev/null || { echo "缺少 xvfb-run" >&2; exit 1; }
command -v timeout >/dev/null || { echo "缺少 timeout" >&2; exit 1; }

if [[ -x "$LAUNCHER" ]]; then
  APP="$LAUNCHER"
else
  APP="$BINARY"
fi

CACHE_DIR="${RUNNER_TEMP:-/tmp}/sindredesk-host-font-cache"
mkdir -p "$CACHE_DIR"
export XDG_CACHE_HOME="$CACHE_DIR"
export GDK_BACKEND=x11
export LIBGL_ALWAYS_SOFTWARE=1
export LC_ALL=C.UTF-8
fc-cache -f >/dev/null 2>&1 || true

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT
set +e
timeout --signal=TERM --kill-after=5s 20s \
  xvfb-run -a -s "-screen 0 1280x800x24" "$APP" >"$LOG" 2>&1
STATUS=$?
set -e

cat "$LOG"
if grep -Eq 'Invalid vm isolate snapshot seen|Error while initializing the Dart VM|VM initialization failed' "$LOG"; then
  echo "Flutter Dart VM failed to load its AOT snapshot" >&2
  exit 1
fi
if ! grep -Eq 'flutter: launch args:|flutter: initializing FFI main|flutter: _globalFFI init' "$LOG"; then
  echo "Host did not reach the Dart application entry point (exit=$STATUS)" >&2
  exit 1
fi
if [[ "$STATUS" -ne 124 && "$STATUS" -ne 137 && "$STATUS" -ne 143 ]]; then
  echo "Host exited before the smoke-test timeout (exit=$STATUS)" >&2
  exit 1
fi

echo "Linux Host smoke test passed: Dart application initialized and remained running."
