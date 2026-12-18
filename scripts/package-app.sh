#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

OUTPUT_DIR="${REPO_ROOT}/dist"
INSTALL_TO_APPLICATIONS=false
BUNDLE_ID="dev.relaybar.app"
APP_NAME="RelayBar"
EXECUTABLE_NAME="RelayBarApp"
VERSION=""
BUILD_NUMBER=""
ARCH=""

usage() {
    cat <<'EOF'
Usage: scripts/package-app.sh [options]

Build a Release RelayBar.app bundle, generate and embed AppIcon.icns,
ad-hoc sign it, and validate the bundle signature.

Options:
  --output <dir>         Directory where RelayBar.app is written (default: ./dist)
  --install              Copy signed RelayBar.app to /Applications/RelayBar.app
  --version <ver>        CFBundleShortVersionString (default: parsed from RelayCore.swift)
  --build-number <num>   CFBundleVersion (default: git commit count or 1)
  --bundle-id <id>       CFBundleIdentifier (default: dev.relaybar.app)
  --arch <arch>          Target architecture passed to swift build (e.g. arm64)
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output)
            [[ $# -ge 2 ]] || { echo "error: --output requires a directory argument" >&2; exit 1; }
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --install)
            INSTALL_TO_APPLICATIONS=true
            shift
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "error: --version requires a value" >&2; exit 1; }
            VERSION="$2"
            shift 2
            ;;
        --build-number)
            [[ $# -ge 2 ]] || { echo "error: --build-number requires a value" >&2; exit 1; }
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --bundle-id)
            [[ $# -ge 2 ]] || { echo "error: --bundle-id requires a value" >&2; exit 1; }
            BUNDLE_ID="$2"
            shift 2
            ;;
        --arch)
            [[ $# -ge 2 ]] || { echo "error: --arch requires a value" >&2; exit 1; }
            ARCH="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "${VERSION}" ]]; then
    VERSION="$(sed -n 's/.*public static let current = "\([^"]*\)".*/\1/p' "${REPO_ROOT}/Sources/RelayCore/RelayCore.swift" | head -n 1)"
    VERSION="${VERSION:-0.1.0}"
fi

if [[ -z "${BUILD_NUMBER}" ]]; then
    if git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        BUILD_NUMBER="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 1)"
    else
        BUILD_NUMBER="1"
    fi
fi

TMP_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/relaybar-package.XXXXXX")"
cleanup() {
    rm -rf "${TMP_WORK_DIR}"
}
trap cleanup EXIT

echo "==> Building ${EXECUTABLE_NAME} (release)..."
ARCH_FLAGS=()
if [[ -n "${ARCH}" ]]; then
    ARCH_FLAGS+=(--arch "${ARCH}")
fi
BUILD_FLAGS=(-c release "${ARCH_FLAGS[@]}" --product "${EXECUTABLE_NAME}")
if [[ -f "${REPO_ROOT}/Package.resolved" ]]; then
    BUILD_FLAGS+=(--only-use-versions-from-resolved-file)
fi

(
    cd "${REPO_ROOT}"
    swift build "${BUILD_FLAGS[@]}"
)

BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"
BUILT_BINARY="${BIN_DIR}/${EXECUTABLE_NAME}"
if [[ ! -x "${BUILT_BINARY}" ]]; then
    echo "error: expected release binary at ${BUILT_BINARY}" >&2
    exit 1
fi

echo "==> Generating AppIcon.icns..."
ICON_GEN_BIN="${TMP_WORK_DIR}/generate-app-icon"
swiftc -O -o "${ICON_GEN_BIN}" "${SCRIPT_DIR}/generate-app-icon.swift"
ICNS_PATH="${TMP_WORK_DIR}/AppIcon.icns"
"${ICON_GEN_BIN}" --output-icns "${ICNS_PATH}"

mkdir -p "${OUTPUT_DIR}"
OUTPUT_DIR_ABS="$(cd "${OUTPUT_DIR}" && pwd)"
APP_BUNDLE="${OUTPUT_DIR_ABS}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp -f "${BUILT_BINARY}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod 755 "${MACOS_DIR}/${EXECUTABLE_NAME}"
cp -f "${ICNS_PATH}" "${RESOURCES_DIR}/AppIcon.icns"
printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

/usr/bin/plutil -lint "${CONTENTS_DIR}/Info.plist"

echo "==> Ad-hoc code signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

if [[ "${INSTALL_TO_APPLICATIONS}" == true ]]; then
    INSTALL_DEST="/Applications/${APP_NAME}.app"
    echo "==> Installing to ${INSTALL_DEST}..."
    rm -rf "${INSTALL_DEST}"
    ditto "${APP_BUNDLE}" "${INSTALL_DEST}"
    codesign --verify --deep --strict --verbose=2 "${INSTALL_DEST}"
    echo "==> Installed ${INSTALL_DEST}"
fi

echo "==> Done: ${APP_BUNDLE} (v${VERSION}, build ${BUILD_NUMBER})"
