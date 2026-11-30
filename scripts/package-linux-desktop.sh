#!/usr/bin/env bash
# 复用经过验证的 Flutter AOT 安全打包流程。
set -euo pipefail
[[ $# -ge 2 && $# -le 3 ]] || { echo "用法: $0 <bundle> <输出.deb> [version]" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="$(realpath "$1")"
OUTPUT="$(realpath -m "$2")"
VERSION="${3:-0.0.0+ci}"
dpkg --validate-version "$VERSION"
test -x "$BUNDLE/sindredesk-dual"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bash "$ROOT/scripts/package-linux-host.sh" "$BUNDLE" "$tmp/runtime.tar.gz"
root="$tmp/deb"
install -d "$root/DEBIAN" "$root/usr/lib/sindredesk-dual" "$root/usr/bin" "$root/usr/share/applications" "$root/usr/share/icons/hicolor/128x128/apps" "$root/lib/systemd/system" "$root/usr/share/doc/sindredesk"
cp -a "$BUNDLE/." "$root/usr/lib/sindredesk-dual/"
install -m 0644 "$ROOT/deploy/sindredesk-dual.service" "$root/lib/systemd/system/sindredesk-dual.service"
install -m 0644 "$BUNDLE/data/flutter_assets/assets/sindredesk_icon.png" "$root/usr/share/icons/hicolor/128x128/apps/sindredesk.png"
install -m 0644 "$ROOT/LICENSE" "$root/usr/share/doc/sindredesk/copyright"
cat > "$root/usr/bin/sindredesk-dual" <<'EOF'
#!/bin/sh
exec /usr/lib/sindredesk-dual/start-sindredesk-dual "$@"
EOF
chmod 0755 "$root/usr/bin/sindredesk-dual"
cat > "$root/DEBIAN/control" <<EOF
Package: sindredesk
Version: $VERSION
Architecture: amd64
Maintainer: SindreDesk
Depends: libgtk-3-0t64 | libgtk-3-0, libayatana-appindicator3-1, libasound2t64 | libasound2, libpulse0, libxdo3 | libxdo4, libxtst6, libegl1, libegl-mesa0, libgl1, libgl1-mesa-dri, libglx-mesa0, libxfixes3, libxcb-randr0, libxcb-shape0, libxcb-xfixes0, libx11-6, libpam0g, libva2, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, libunwind8, libgcc-s1, libssl3t64 | libssl3
Description: SindreDesk remote desktop, host and controller
EOF
cat > "$root/usr/share/applications/sindredesk.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=SindreDesk
Comment=Remote desktop
Exec=/usr/bin/sindredesk-dual
Icon=sindredesk
Categories=Network;
Terminal=false
EOF
cat > "$root/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ -d /run/systemd/system ]; then systemctl daemon-reload; fi
EOF
cat > "$root/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
  systemctl disable --now sindredesk-dual.service || true
fi
EOF
chmod 0755 "$root/DEBIAN/postinst" "$root/DEBIAN/prerm"
mkdir -p "$(dirname "$OUTPUT")"
dpkg-deb --root-owner-group --build "$root" "$OUTPUT"
dpkg-deb --info "$OUTPUT"
sha256sum "$OUTPUT"
