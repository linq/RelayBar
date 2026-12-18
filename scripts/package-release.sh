#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

default_version="$(sed -n 's/.*public static let current = "\([^"]*\)".*/\1/p' "${REPO_ROOT}/Sources/RelayCore/RelayCore.swift" | head -n 1)"
release_version="${1:-${default_version:-0.1.0}}"

version_pattern='^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9][A-Za-z0-9.-]*)?$'
if [[ ! "${release_version}" =~ ${version_pattern} ]]; then
    printf 'error: release version must be X.Y.Z or X.Y.Z-prerelease (got: %s)\n' "${release_version}" >&2
    exit 1
fi

app_version="${release_version%%-*}"
if [[ -n "${APP_BUILD_NUMBER:-}" ]]; then
    build_number="${APP_BUILD_NUMBER}"
elif git -C "${REPO_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    build_number="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 1)"
else
    build_number="1"
fi

if [[ ! "${build_number}" =~ ^[0-9]+$ ]]; then
    printf 'error: APP_BUILD_NUMBER must be numeric (got: %s)\n' "${build_number}" >&2
    exit 1
fi

"${SCRIPT_DIR}/package-app.sh" \
    --output "${REPO_ROOT}/dist" \
    --arch arm64 \
    --version "${app_version}" \
    --build-number "${build_number}"

app="${REPO_ROOT}/dist/RelayBar.app"
lipo "${app}/Contents/MacOS/RelayBarApp" -verify_arch arm64

release_dir="${REPO_ROOT}/dist/releases"
rm -rf "${release_dir}"
mkdir -p "${release_dir}"

asset_name="RelayBar-${release_version}-arm64"
zip_path="${release_dir}/${asset_name}.zip"
dmg_path="${release_dir}/${asset_name}.dmg"
sha_path="${release_dir}/${asset_name}.sha256"

# ditto preserves bundle executable permissions and metadata.
ditto -c -k --sequesterRsrc --keepParent "${app}" "${zip_path}"

dmg_stage="$(mktemp -d "${TMPDIR:-/tmp}/relaybar-dmg.XXXXXX")"
trap 'rm -rf "${dmg_stage}"' EXIT
ditto "${app}" "${dmg_stage}/RelayBar.app"
ln -s /Applications "${dmg_stage}/Applications"
hdiutil create -volname "RelayBar" -srcfolder "${dmg_stage}" -format UDZO -ov -o "${dmg_path}"
hdiutil verify "${dmg_path}"

(
    cd "${release_dir}"
    shasum -a 256 "${asset_name}.zip" "${asset_name}.dmg" > "${asset_name}.sha256"
    shasum -a 256 -c "${asset_name}.sha256"
)

printf 'Packaged:\n  %s\n  %s\n  %s\n' "${zip_path}" "${dmg_path}" "${sha_path}"
