#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then echo '请在 macOS 上运行'; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo '请先安装 Xcode Command Line Tools：xcode-select --install，然后重新运行。'; exit 1
fi
if [[ -n "${NETFAIRY_APP_PATH:-}" ]]; then
  APP="$NETFAIRY_APP_PATH"
elif [[ -w /Applications ]]; then
  APP="/Applications/NetFairy.app"
else
  APP="$PWD/NetFairy.app"
fi
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/netfairy-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
mkdir -p "$STAGING/NetFairy.app/Contents/MacOS" "$STAGING/NetFairy.app/Contents/Resources"
install -m 644 Info.plist "$STAGING/NetFairy.app/Contents/Info.plist"
install -m 644 Assets/*.png "$STAGING/NetFairy.app/Contents/Resources/"
/usr/bin/ditto Assets/Motion "$STAGING/NetFairy.app/Contents/Resources/Motion"
MIN_OS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Info.plist)
xcrun swiftc -target "$(uname -m)-apple-macosx$MIN_OS" -O -module-cache-path "$STAGING/ModuleCache" -framework Cocoa -framework Network -framework SystemConfiguration -framework QuartzCore NetMonitor.swift -o "$STAGING/NetFairy.app/Contents/MacOS/NetFairy"
codesign --force --sign - "$STAGING/NetFairy.app"
# Keep the running app intact until compilation and signing have succeeded.
if [[ "${NETFAIRY_LAUNCH:-1}" == 1 ]]; then pkill -x NetFairy >/dev/null 2>&1 || true; fi
if [[ -n "$APP" && "$APP" != "/" ]]; then rm -rf "$APP"; fi
mkdir -p "$APP"
/usr/bin/ditto "$STAGING/NetFairy.app" "$APP"
if [[ "${NETFAIRY_LAUNCH:-1}" == 1 ]]; then open "$APP"; fi
echo "已构建并部署：$APP"
