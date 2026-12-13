#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="AgentStatusBar"
BUNDLE_ID="com.garrett.agent-statusbar"
INSTALL_PATH="/Applications/${APP_NAME}.app"
STAGING_DIR="$(mktemp -d)"
STAGE_APP="${STAGING_DIR}/${APP_NAME}.app"

trap 'rm -rf "${STAGING_DIR}"' EXIT

echo "→ Building release binary..."
cd "${REPO_ROOT}"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
  echo "✗ Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "→ Bundling ${APP_NAME}.app..."
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Resources"
cp "${BIN_PATH}" "${STAGE_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGE_APP}/Contents/MacOS/${APP_NAME}"

cat > "${STAGE_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

echo "→ Ad-hoc signing..."
codesign --force --deep --sign - "${STAGE_APP}" >/dev/null

echo "→ Stopping running ${APP_NAME} (if any)..."
if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
  pkill -TERM -x "${APP_NAME}" || true
  for _ in {1..20}; do
    pgrep -x "${APP_NAME}" >/dev/null 2>&1 || break
    sleep 0.1
  done
  pkill -KILL -x "${APP_NAME}" 2>/dev/null || true
fi

echo "→ Installing to ${INSTALL_PATH}..."
rm -rf "${INSTALL_PATH}"
mv "${STAGE_APP}" "${INSTALL_PATH}"

echo "→ Refreshing LaunchServices registration..."
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -f "${INSTALL_PATH}" >/dev/null 2>&1 || true
fi

echo "→ Ensuring lifecycle hooks are installed..."
"${REPO_ROOT}/scripts/install-hooks.sh"

echo "→ Launching ${INSTALL_PATH}..."
open -n "${INSTALL_PATH}"
echo "✓ Installed and launched ${INSTALL_PATH}"
