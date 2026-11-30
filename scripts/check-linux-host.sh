#!/usr/bin/env bash
# 在构建环境及干净 Ubuntu 容器中校验同一个发布包。
set -euo pipefail
export LC_ALL=C
[[ $# -eq 1 ]] || { echo "用法: bash scripts/check-linux-host.sh <bundle>" >&2; exit 2; }
bundle="$(realpath "$1")"
runtime="$bundle/lib/runtime"
APP=sindredesk-host
if [[ -x "$bundle/sindredesk-dual" ]]; then APP=sindredesk-dual; fi
test -x "$bundle/$APP"
test -x "$bundle/start-$APP"
test -s "$bundle/lib/librustdesk.so"
test -s "$bundle/lib/libapp.so"
test -s "$bundle/lib/libflutter_linux_gtk.so"
test -s "$runtime/libstdc++.so.6"
test -s "$runtime/libgcc_s.so.1"
bash -n "$bundle/start-sindredesk-host"
count=0
consumers=0
while IFS= read -r -d '' file; do
  readelf -h "$file" >/dev/null 2>&1 || continue
  # 检查版本需求而不是库自身提供的符号版本。
  requirements="$(readelf --version-info "$file" | awk '/Version needs section/{need=1} need && /Name: GLIBC_[0-9]/{for(i=1;i<=NF;i++)if($i=="Name:")print $(i+1)}' | sort -Vu)"
  if [[ -n "$requirements" ]]; then
    max="$(printf '%s\n' "$requirements" | tail -n 1)"
    if [[ "$(printf '%s\n' GLIBC_2.35 "$max" | sort -V | tail -n 1)" != GLIBC_2.35 ]]; then
      echo "glibc 版本超出 Ubuntu 22.04 基线: $file ($max)" >&2
      exit 1
    fi
  fi
  dynamic="$(readelf -d "$file")"
  [[ "$dynamic" == *'(NEEDED)'* ]] || continue
  output="$(env -u LD_LIBRARY_PATH -u LD_PRELOAD ldd "$file" 2>&1)" || {
    printf '%s\n' "$output" >&2; exit 1;
  }
  if [[ "$output" == *'not found'* ]]; then
    printf '依赖缺失: %s\n%s\n' "$file" "$output" >&2; exit 1
  fi
  for lib in libstdc++.so.6 libgcc_s.so.1; do
    resolved="$(awk -v name="$lib" '$1 == name && $2 == "=>" {print $3}' <<< "$output")"
    if [[ -n "$resolved" ]]; then
      [[ "$(realpath "$resolved")" == "$runtime/$lib" ]] || {
        echo "未加载包内运行库: $file -> $resolved" >&2; exit 1;
      }
      if [[ "$lib" == libstdc++.so.6 ]]; then
        consumers=$((consumers+1))
      fi
    fi
  done
  count=$((count+1))
done < <(find "$bundle" -type f \( -name '*.so' -o -name '*.so.*' -o -name "$APP" \) -print0)
[[ "$count" -gt 0 && "$consumers" -gt 0 ]]
echo "ELF 依赖校验通过: $count 个，C++ 运行库使用者: $consumers"
