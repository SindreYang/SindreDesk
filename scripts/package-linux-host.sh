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
APP=sindredesk-host
if [[ -x "$BUNDLE/sindredesk-dual" ]]; then APP=sindredesk-dual; fi
BINARY="$BUNDLE/$APP"
[[ -x "$BINARY" ]] || { echo "缺少 Host 可执行文件: $BINARY" >&2; exit 1; }
[[ -s "$BUNDLE/lib/librustdesk.so" ]] || { echo "缺少 RustDesk 原生库" >&2; exit 1; }
[[ -s "$BUNDLE/lib/libapp.so" && -s "$BUNDLE/lib/libflutter_linux_gtk.so" ]] || {
  echo "缺少 Flutter AOT snapshot 或 Flutter engine" >&2
  exit 1
}
# Flutter AOT snapshot / engine are a matched pair. Never rewrite their ELF
# program headers: patchelf on libapp.so can invalidate Dart VM snapshot loading.
FLUTTER_APP_SHA256="$(sha256sum "$BUNDLE/lib/libapp.so" | awk '{print $1}')"
FLUTTER_ENGINE_SHA256="$(sha256sum "$BUNDLE/lib/libflutter_linux_gtk.so" | awk '{print $1}')"

command -v gcc-13 >/dev/null
command -v g++-13 >/dev/null
command -v patchelf >/dev/null
command -v readelf >/dev/null
command -v strings >/dev/null
command -v ldd >/dev/null

LIBSTDCPP="$(realpath "$(g++-13 -print-file-name=libstdc++.so.6)")"
LIBGCC="$(realpath "$(gcc-13 -print-file-name=libgcc_s.so.1)")"
[[ -s "$LIBSTDCPP" && -s "$LIBGCC" ]] || { echo "GCC 13 运行库不存在" >&2; exit 1; }
strings "$LIBSTDCPP" | grep -Fx GLIBCXX_3.4.32 >/dev/null || {
  echo "随包 libstdc++.so.6 不包含 GLIBCXX_3.4.32" >&2
  exit 1
}

RUNTIME_DIR="$BUNDLE/lib/runtime"
LICENSE_DIR="$BUNDLE/THIRD_PARTY_LICENSES"
mkdir -p "$RUNTIME_DIR" "$LICENSE_DIR"
install -m 0755 "$LIBSTDCPP" "$RUNTIME_DIR/libstdc++.so.6"
install -m 0755 "$LIBGCC" "$RUNTIME_DIR/libgcc_s.so.1"

# Record the installed runtime packages, not just the GCC compiler major version.
for package in libstdc++6 libgcc-s1; do
  copyright="/usr/share/doc/$package/copyright"
  test -s "$copyright"
  install -m 0644 "$copyright" "$LICENSE_DIR/$package-copyright"
done
grep -Fi 'GCC Runtime Library Exception' "$LICENSE_DIR/"*-copyright >/dev/null || {
  echo "缺少 GCC Runtime Library Exception 声明" >&2
  exit 1
}
install -m 0644 /usr/share/common-licenses/GPL-3 "$LICENSE_DIR/GPL-3"
{
  for package in libstdc++6 libgcc-s1; do
    source="$(dpkg-query -W -f='${source:Package}' "$package")"
    version="$(dpkg-query -W -f='${source:Version}' "$package")"
    test -n "$source" && test -n "$version"
    dpkg-query -W -f='Binary: ${Package}\nVersion: ${Version}\nSource: ${source:Package}\nSource version: ${source:Version}\n' "$package"
    echo "Source archive: https://launchpad.net/~ubuntu-toolchain-r/+archive/ubuntu/test/+sourcefiles/$source/$version"
    apt-cache policy "$package"
    echo
  done
} > "$LICENSE_DIR/GCC_RUNTIME_SOURCE.txt"
install -m 0644 "$ROOT/THIRD_PARTY_NOTICES.md" "$BUNDLE/THIRD_PARTY_NOTICES.md"
install -m 0644 "$ROOT/deploy/$APP.service" "$BUNDLE/$APP.service"

# 保留主程序名称；避免绝对构建路径或空路径进入动态库搜索路径。
patchelf --set-rpath '$ORIGIN/lib/runtime:$ORIGIN/lib' "$BINARY"
patchelf --set-rpath '$ORIGIN' "$RUNTIME_DIR/libstdc++.so.6"
patchelf --set-rpath '$ORIGIN' "$RUNTIME_DIR/libgcc_s.so.1"
while IFS= read -r -d '' candidate; do
  case "$(basename "$candidate")" in libapp.so|libflutter_linux_gtk.so) continue;; esac
  dynamic="$(readelf -d "$candidate" 2>/dev/null || true)"
  # Only C++ consumers need the bundled runtime. Do not patchelf libapp.so
  # or libflutter_linux_gtk.so: Flutter's AOT snapshot and engine must remain
  # byte-for-byte identical to the matched output of flutter build.
  if grep -Eq 'Shared library: \[(libstdc\+\+\.so\.6|libgcc_s\.so\.1)\]' <<< "$dynamic"; then
    patchelf --set-rpath '$ORIGIN/runtime:$ORIGIN' "$candidate"
  fi
done < <(find "$BUNDLE/lib" -maxdepth 1 -type f \( -name '*.so' -o -name '*.so.*' \) -print0)

[[ "$(sha256sum "$BUNDLE/lib/libapp.so" | awk '{print $1}')" == "$FLUTTER_APP_SHA256" ]] || {
  echo "Flutter AOT snapshot was modified during packaging" >&2
  exit 1
}
[[ "$(sha256sum "$BUNDLE/lib/libflutter_linux_gtk.so" | awk '{print $1}')" == "$FLUTTER_ENGINE_SHA256" ]] || {
  echo "Flutter engine was modified during packaging" >&2
  exit 1
}

LAUNCHER="$BUNDLE/start-$APP"
cat > "$LAUNCHER" <<'LAUNCHER_SCRIPT'
#!/usr/bin/env bash
set -eo pipefail

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
RUNTIME_DIR="$APP_DIR/lib/runtime"

# Prefer the application-bundled C++ runtime for the main process and plugins.
export LD_LIBRARY_PATH="$RUNTIME_DIR:$APP_DIR/lib"
APP_NAME="$(basename "$0")"
APP_NAME="${APP_NAME#start-}"
case "$APP_NAME" in sindredesk-host|sindredesk-dual) ;; *) exit 2;; esac
exec "$APP_DIR/$APP_NAME" "$@"
LAUNCHER_SCRIPT
chmod 0755 "$LAUNCHER"
bash -n "$LAUNCHER"

bash "$ROOT/scripts/check-linux-host.sh" "$BUNDLE"

mkdir -p "$(dirname "$ARCHIVE_INPUT")"
ARCHIVE_DIR="$(cd "$(dirname "$ARCHIVE_INPUT")" && pwd)"
ARCHIVE="$ARCHIVE_DIR/$(basename "$ARCHIVE_INPUT")"
tar -C "$BUNDLE" -czf "$ARCHIVE" .
echo "Linux Host package: $ARCHIVE"
echo "Bundled runtime: $RUNTIME_DIR/libstdc++.so.6"
