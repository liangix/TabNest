#!/bin/bash
# Sign a packaged app. Local configured identity is never used implicitly by CI/DMG.
set -euo pipefail
APP_DIR="${1:?Usage: sign_app.sh APP_DIR [BUNDLE_ID]}"
BUNDLE_ID="${2:-com.menubar.browser}"
SIGNING_CONFIG="${TABNEST_LOCAL_SIGNING_CONFIG:-${HOME}/Library/Application Support/TabNest/Signing/identity.sha1}"
SIGNING_IDENTITY="${TABNEST_SIGNING_IDENTITY:-}"
LOCAL_IDENTITY=0

if [[ -z "${SIGNING_IDENTITY}" ]]; then
    case "${CI:-}" in
        ''|0|false)
            if [[ "${TABNEST_DISTRIBUTION_BUILD:-0}" != "1" && -f "${SIGNING_CONFIG}" ]]; then
                SIGNING_IDENTITY="$(tr -d '\r\n' < "${SIGNING_CONFIG}")"
                if [[ ! "${SIGNING_IDENTITY}" =~ ^[0-9A-F]{40}$ ]]; then
                    echo "Invalid local signing configuration: ${SIGNING_CONFIG}" >&2
                    exit 1
                fi
                LOCAL_IDENTITY=1
            fi
            ;;
    esac
fi
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"

if [[ "${LOCAL_IDENTITY}" == "1" ]]; then
    echo "==> 固定本机证书签名（${SIGNING_IDENTITY}）"
    # A stable, narrowly scoped requirement across builds; never identify by CDHash.
    codesign --force --sign "${SIGNING_IDENTITY}" --timestamp=none \
        --requirements "=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${SIGNING_IDENTITY}\"" \
        "${APP_DIR}"
else
    echo "==> 签名（${SIGNING_IDENTITY}）"
    codesign --force --sign "${SIGNING_IDENTITY}" "${APP_DIR}"
fi
codesign --verify --deep --strict "${APP_DIR}"
