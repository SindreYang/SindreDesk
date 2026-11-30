#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "用法: bash scripts/package-linux-host.sh <Flutter bundle 目录> <输出 tar.gz>" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE_INPUT="$1"
ARCHIVE_INPUT="$2"

[[ "$(uname -m)" == "x86_64" ]] || { echo "仅支持 Linux x86_64 构建环境" >&2; exit 1; }
[[ -d "$BUNDLE_INPUT" ]] || { echo "Flutter bundle 不存在: $BUNDLE_INPUT" >&2; exit 1; }

BUNDLE="$(cd "$BUNDLE_INPUT" && pwd)"
BINARY="$BUNDLE/sindredesk-host"
[[ -x "$BINARY" ]] || { echo "缺少 Host 可执行文件: $BINARY" >&2; exit 1; }
[[ -s "$BUNDLE/lib/librustdesk.so" ]] || { echo "缺少 RustDesk 原生库" >&2; exit 1; }

command -v gcc-13 >/dev/null
command -v g++-13 >/dev/null
command -v patchelf >/dev/null
command -v readelf >/dev/null
command -v strings >/dev/null
command -v ldd >/dev/null

LIBSTDCPP="$(realpath "$(g++-13 -print-file-name=libstdc++.so.6)")"
LIBGCC="$(realpath "$(gcc-13 -print-file-name=libgcc_s.so.1)")"
[[ -s "$LIBSTDCPP" && -s "$LIBGCC" ]] || { echo "GCC 13 运行库不存在" >&2; exit 1; }
strings "$LIBSTDCPP" | grep -Fxq GLIBCXX_3.4.32 || {
  echo "随包 libstdc++.so.6 不包含 GLIBCXX_3.4.32" >&2
  exit 1
}

RUNTIME_DIR="$BUNDLE/lib/runtime"
LICENSE_DIR="$BUNDLE/THIRD_PARTY_LICENSES"
mkdir -p "$RUNTIME_DIR" "$LICENSE_DIR"
install -m 0755 "$LIBSTDCPP" "$RUNTIME_DIR/libstdc++.so.6"
install -m 0755 "$LIBGCC" "$RUNTIME_DIR/libgcc_s.so.1"

STDCPP_COPYRIGHT="$(dpkg-query -L libstdc++6 | awk '/\/copyright$/ { print; exit }')"
GCC_COPYRIGHT="$(dpkg-query -L gcc-13-base | awk '/\/copyright$/ { print; exit }')"
[[ -s "$STDCPP_COPYRIGHT" && -s "$GCC_COPYRIGHT" ]] || {
  echo "缺少 GCC 运行库版权文件" >&2
  exit 1
}
grep -Fqi 'GCC Runtime Library Exception' "$STDCPP_COPYRIGHT" "$GCC_COPYRIGHT" || {
  echo "GCC 版权文件未包含 Runtime Library Exception 文本" >&2
  exit 1
}
install -m 0644 "$STDCPP_COPYRIGHT" "$LICENSE_DIR/libstdc++6-copyright"
install -m 0644 "$GCC_COPYRIGHT" "$LICENSE_DIR/gcc-13-base-copyright"

SOURCE_PACKAGE="$(dpkg-query -W -f='${source:Package}' libstdc++6)"
SOURCE_VERSION="$(dpkg-query -W -f='${source:Version}' libstdc++6)"
[[ -n "$SOURCE_PACKAGE" && -n "$SOURCE_VERSION" ]] || {
  echo "无法确定 GCC 运行库对应的源代码包版本" >&2
  exit 1
}
cat > "$LICENSE_DIR/GCC_RUNTIME_SOURCE.txt" <<SOURCE_NOTICE
GCC runtime source package
Package: $SOURCE_PACKAGE
Version: $SOURCE_VERSION
Archive: Ubuntu Toolchain Test PPA (Jammy)
Source package files and checksums:
https://launchpad.net/~ubuntu-toolchain-r/+archive/ubuntu/test/+sourcefiles/$SOURCE_PACKAGE/$SOURCE_VERSION

This source package corresponds to the bundled libstdc++6 runtime and libgcc_s runtime.
SOURCE_NOTICE
install -m 0644 "$ROOT/THIRD_PARTY_NOTICES.md" "$BUNDLE/THIRD_PARTY_NOTICES.md"
install -m 0644 "$ROOT/deploy/sindredesk-host.service" "$BUNDLE/sindredesk-host.service"

append_rpath() {
  local target="$1"
  local suffix="$2"
  local current
  current="$(patchelf --print-rpath "$target" 2>/dev/null || true)"
  if [[ -n "$current" ]]; then
    patchelf --set-rpath "$current:$suffix" "$target"
  else
    patchelf --set-rpath "$suffix" "$target"
  fi
}

# Keep the ELF executable name unchanged: RustDesk uses current_exe() for
# service/session helpers, so a shell wrapper must never replace the binary.
append_rpath "$BINARY" '$ORIGIN/lib/runtime:$ORIGIN/lib'
append_rpath "$RUNTIME_DIR/libstdc++.so.6" '$ORIGIN'
append_rpath "$RUNTIME_DIR/libgcc_s.so.1" '$ORIGIN'
while IFS= read -r candidate; do
  append_rpath "$candidate" '$ORIGIN/runtime:$ORIGIN'
done < <(find "$BUNDLE/lib" -maxdepth 1 -type f \( -name '*.so' -o -name '*.so.*' \) -print)

LAUNCHER="$BUNDLE/start-sindredesk-host"
cat > "$LAUNCHER" <<'LAUNCHER_SCRIPT'
#!/usr/bin/env bash
set -eo pipefail

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
RUNTIME_DIR="$APP_DIR/lib/runtime"

# Prefer the application-bundled C++ runtime for the main process and plugins.
export LD_LIBRARY_PATH="$RUNTIME_DIR:$APP_DIR/lib:$LD_LIBRARY_PATH"
exec "$APP_DIR/sindredesk-host" "$@"
LAUNCHER_SCRIPT
chmod 0755 "$LAUNCHER"
bash -n "$LAUNCHER"

BUNDLED_LIBSTDCPP="$(realpath "$RUNTIME_DIR/libstdc++.so.6")"
RUNTIME_CONSUMERS=0
while IFS= read -r candidate; do
  if ! readelf -d "$candidate" 2>/dev/null | grep -Fq 'libstdc++.so.6'; then
    continue
  fi
  # Verify ELF RUNPATH independently of the launcher environment.
  output="$(env -u LD_LIBRARY_PATH ldd "$candidate")"
  if grep -q 'not found' <<< "$output"; then
    echo "动态依赖未解析: $candidate" >&2
    echo "$output" >&2
    exit 1
  fi
  resolved="$(awk '/libstdc\+\+\.so\.6 =>/ { print $3; exit }' <<< "$output")"
  [[ -n "$resolved" ]] || { echo "无法解析 libstdc++.so.6: $candidate" >&2; exit 1; }
  [[ "$(realpath "$resolved")" == "$BUNDLED_LIBSTDCPP" ]] || {
    echo "未优先加载包内 libstdc++.so.6: $candidate -> $resolved" >&2
    exit 1
  }
  RUNTIME_CONSUMERS=$((RUNTIME_CONSUMERS + 1))
done < <(find "$BUNDLE" -type f \( -name '*.so' -o -name '*.so.*' -o -name 'sindredesk-host' \) -print)

[[ "$RUNTIME_CONSUMERS" -gt 0 ]] || {
  echo "未找到依赖 libstdc++.so.6 的 Host/插件 ELF 文件" >&2
  exit 1
}

mkdir -p "$(dirname "$ARCHIVE_INPUT")"
ARCHIVE_DIR="$(cd "$(dirname "$ARCHIVE_INPUT")" && pwd)"
ARCHIVE="$ARCHIVE_DIR/$(basename "$ARCHIVE_INPUT")"
tar -C "$BUNDLE" -czf "$ARCHIVE" .
echo "Linux Host package: $ARCHIVE"
echo "Bundled runtime: $RUNTIME_DIR/libstdc++.so.6"
echo "Verified plugin/runtime consumers: $RUNTIME_CONSUMERS"
