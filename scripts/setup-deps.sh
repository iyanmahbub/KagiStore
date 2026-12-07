#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "KagiStore build dependencies require macOS and Xcode." >&2
  exit 1
fi

if ! command -v brew >/dev/null 2>&1; then
  echo "Install Homebrew first: https://brew.sh" >&2
  exit 1
fi

brew install xcodegen swiftlint xz

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="${ROOT_DIR}/Vendor"
ZSIGN_DIR="${VENDOR_DIR}/Zsign"
ELLEKIT_DIR="${VENDOR_DIR}/ElleKit"
ELLEKIT_DEB_URL="https://raw.githubusercontent.com/dhinakg/ellekit-official/main/pool/ellekit_1.2_iphoneos-arm64.deb"

mkdir -p "${VENDOR_DIR}"

if [[ ! -d "${ZSIGN_DIR}/.git" ]]; then
  git clone --depth 1 --branch package https://github.com/faroukbmiled/zsign.git "${ZSIGN_DIR}"
else
  git -C "${ZSIGN_DIR}" fetch --depth 1 origin package
  git -C "${ZSIGN_DIR}" reset --hard FETCH_HEAD
fi

if [[ ! -d "${ELLEKIT_DIR}/CydiaSubstrate.framework" ]]; then
  TMP_DEB_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DEB_DIR}"' EXIT
  curl -fsSL "${ELLEKIT_DEB_URL}" -o "${TMP_DEB_DIR}/ellekit.deb"
  (
    cd "${TMP_DEB_DIR}"
    ar -x ellekit.deb
    mkdir -p unpacked
    if [[ -f data.tar.xz ]]; then
      tar -xJf data.tar.xz -C unpacked
    elif [[ -f data.tar.gz ]]; then
      tar -xzf data.tar.gz -C unpacked
    elif [[ -f data.tar.bz2 ]]; then
      tar -xjf data.tar.bz2 -C unpacked
    fi
  )
  rm -rf "${ELLEKIT_DIR}"
  mkdir -p "${ELLEKIT_DIR}"
  if [[ -d "${TMP_DEB_DIR}/unpacked/var/jb/Library/Frameworks/CydiaSubstrate.framework" ]]; then
    cp -R "${TMP_DEB_DIR}/unpacked/var/jb/Library/Frameworks/CydiaSubstrate.framework" "${ELLEKIT_DIR}/"
  elif [[ -d "${TMP_DEB_DIR}/unpacked/Library/Frameworks/CydiaSubstrate.framework" ]]; then
    cp -R "${TMP_DEB_DIR}/unpacked/Library/Frameworks/CydiaSubstrate.framework" "${ELLEKIT_DIR}/"
  fi
fi
