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

export HOMEBREW_NO_AUTO_UPDATE="${HOMEBREW_NO_AUTO_UPDATE:-1}"
# Use Homebrew's actual prefix rather than assuming Apple Silicon's /opt/homebrew;
# this also handles runners where a formula is installed but not linked into PATH.
brew_prefix="$(brew --prefix)"
export PATH="${brew_prefix}/bin:${brew_prefix}/sbin:${PATH}"
missing_formulas=()
for formula in xcodegen swiftlint xz; do
  if ! brew list --versions "$formula" >/dev/null 2>&1; then
    missing_formulas+=("$formula")
  fi
done
if ((${#missing_formulas[@]})); then
  brew install "${missing_formulas[@]}"
fi
for formula in xcodegen swiftlint xz; do
  formula_prefix="$(brew --prefix "$formula")"
  if [[ -d "${formula_prefix}/bin" ]]; then
    PATH="${formula_prefix}/bin:${PATH}"
  fi
  if ! command -v "$formula" >/dev/null 2>&1; then
    # A restored Homebrew Cellar cache can contain a formula directory without
    # a complete/linkable installation. Reinstall only that missing tool once.
    echo "Homebrew lists '$formula' but its executable is unavailable; reinstalling it."
    brew reinstall "$formula"
    formula_prefix="$(brew --prefix "$formula")"
    if [[ -d "${formula_prefix}/bin" ]]; then
      PATH="${formula_prefix}/bin:${PATH}"
    fi
  fi
done
export PATH
for executable in xcodegen swiftlint xz; do
  if ! command -v "$executable" >/dev/null 2>&1; then
    echo "Required build tool '$executable' is not available after Homebrew setup (prefix: ${brew_prefix})." >&2
    exit 1
  fi
  echo "Verified build tool: $executable ($(command -v "$executable"))"
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Install the repository's commit guards for this checkout when dependencies are set up.
git -C "${ROOT_DIR}" config --local core.hooksPath .githooks
VENDOR_DIR="${ROOT_DIR}/Vendor"
ELLEKIT_DIR="${VENDOR_DIR}/ElleKit"
ELLEKIT_DEB_PATH="${ROOT_DIR}/KagiStoreCore/Dependencies/ElleKit/ellekit_1.2_iphoneos-arm64.deb"
ELLEKIT_DEB_SHA256="e21dc91bdc1be193dc915daecfff45256239b4fe583a36861e662ab1f43906dc"

mkdir -p "${VENDOR_DIR}"

# Never download or bundle public private keys or wildcard certificates.
# Provide an explicitly trusted identity for local HTTPS; the generated
# PKCS#12 remains under ignored Vendor/ and is never committed.
TLS_CERT_FILE="${KAGISTORE_TLS_CERT_FILE:-}"
TLS_KEY_FILE="${KAGISTORE_TLS_KEY_FILE:-}"
TLS_CHAIN_FILE="${KAGISTORE_TLS_CHAIN_FILE:-}"
TLS_P12_PASSWORD="${KAGISTORE_TLS_P12_PASSWORD:-}"
if [[ -n "${TLS_CERT_FILE}" || -n "${TLS_KEY_FILE}" ]]; then
  if [[ -z "${TLS_CERT_FILE}" || -z "${TLS_KEY_FILE}" || -z "${TLS_P12_PASSWORD}" ]]; then
    echo "Set KAGISTORE_TLS_CERT_FILE, KAGISTORE_TLS_KEY_FILE, and KAGISTORE_TLS_P12_PASSWORD together." >&2
    exit 1
  fi
  if [[ ! -f "${TLS_CERT_FILE}" || ! -f "${TLS_KEY_FILE}" ]]; then
    echo "The supplied TLS certificate and private key must be regular files." >&2
    exit 1
  fi
  if [[ -n "${TLS_CHAIN_FILE}" && ! -f "${TLS_CHAIN_FILE}" ]]; then
    echo "The supplied TLS certificate chain must be a regular file." >&2
    exit 1
  fi
  openssl x509 -in "${TLS_CERT_FILE}" -noout -checkend 0
  openssl pkey -in "${TLS_KEY_FILE}" -noout
  cert_public_key="$(openssl x509 -in "${TLS_CERT_FILE}" -pubkey -noout | openssl pkey -pubin -outform DER | shasum -a 256 | awk '{print $1}')"
  key_public_key="$(openssl pkey -in "${TLS_KEY_FILE}" -pubout -outform DER | shasum -a 256 | awk '{print $1}')"
  if [[ -z "${cert_public_key}" || "${cert_public_key}" != "${key_public_key}" ]]; then
    echo "The supplied TLS certificate does not match the private key." >&2
    exit 1
  fi
  TLS_VENDOR_DIR="${VENDOR_DIR}/LocalTLS"
  export KAGISTORE_TLS_P12_PASSWORD="${TLS_P12_PASSWORD}"
  mkdir -p "${TLS_VENDOR_DIR}"
  if [[ -n "${TLS_CHAIN_FILE}" ]]; then
    openssl pkcs12 -export -in "${TLS_CERT_FILE}" -inkey "${TLS_KEY_FILE}" -certfile "${TLS_CHAIN_FILE}" \
      -out "${TLS_VENDOR_DIR}/server-identity.p12" -name "Local HTTPS identity" \
      -passout env:KAGISTORE_TLS_P12_PASSWORD
  else
    openssl pkcs12 -export -in "${TLS_CERT_FILE}" -inkey "${TLS_KEY_FILE}" \
      -out "${TLS_VENDOR_DIR}/server-identity.p12" -name "Local HTTPS identity" \
      -passout env:KAGISTORE_TLS_P12_PASSWORD
  fi
  chmod 600 "${TLS_VENDOR_DIR}/server-identity.p12"
else
  echo "No local HTTPS identity supplied; configure one before starting the OTA listener." >&2
fi

if [[ ! -f "${ELLEKIT_DIR}/CydiaSubstrate.framework/CydiaSubstrate" ]]; then
  if [[ ! -f "${ELLEKIT_DEB_PATH}" ]]; then
    if [[ "${CI:-false}" == "true" || "${CI:-false}" == "1" ]]; then
      rm -rf "${ELLEKIT_DIR}"
      mkdir -p "${ELLEKIT_DIR}"
      printf '%s\n' 'CI stub: ElleKit is optional for unsigned builds and package tests.' > "${ELLEKIT_DIR}/CI-STUB.txt"
      echo "::notice title=Optional ElleKit omitted::No local ElleKit archive was present; unsigned CI builds and SwiftPM tests do not require it."
    else
      echo "Vendored ElleKit package is missing: ${ELLEKIT_DEB_PATH}." >&2
      exit 1
    fi
  else
    TMP_DEB_DIR="$(mktemp -d)"
    trap 'rm -rf "${TMP_DEB_DIR}"' EXIT
    cp "${ELLEKIT_DEB_PATH}" "${TMP_DEB_DIR}/ellekit.deb"
    actual_sha256="$(shasum -a 256 "${TMP_DEB_DIR}/ellekit.deb" | awk '{print $1}')"
    if [[ "${actual_sha256}" != "${ELLEKIT_DEB_SHA256}" ]]; then
      echo "ElleKit package SHA-256 mismatch: expected ${ELLEKIT_DEB_SHA256}, got ${actual_sha256}." >&2
      exit 1
    fi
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
      else
        echo "ElleKit archive has no supported data tarball." >&2
        exit 1
      fi
    )
    rm -rf "${ELLEKIT_DIR}"
    mkdir -p "${ELLEKIT_DIR}"
    if [[ -d "${TMP_DEB_DIR}/unpacked/var/jb/Library/Frameworks/CydiaSubstrate.framework" ]]; then
      cp -R "${TMP_DEB_DIR}/unpacked/var/jb/Library/Frameworks/CydiaSubstrate.framework" "${ELLEKIT_DIR}/"
    elif [[ -d "${TMP_DEB_DIR}/unpacked/Library/Frameworks/CydiaSubstrate.framework" ]]; then
      cp -R "${TMP_DEB_DIR}/unpacked/Library/Frameworks/CydiaSubstrate.framework" "${ELLEKIT_DIR}/"
    fi
    if [[ ! -f "${ELLEKIT_DIR}/CydiaSubstrate.framework/CydiaSubstrate" ]]; then
      if [[ "${CI:-false}" == "true" || "${CI:-false}" == "1" ]]; then
        rm -rf "${ELLEKIT_DIR}"
        mkdir -p "${ELLEKIT_DIR}"
        printf '%s\n' 'CI stub: framework missing from optional ElleKit archive.' > "${ELLEKIT_DIR}/CI-STUB.txt"
        echo "::notice title=Optional ElleKit omitted::No framework was found in the pinned archive; unsigned builds and package tests do not require it."
      else
        echo "Pinned ElleKit archive did not contain CydiaSubstrate.framework." >&2
        exit 1
      fi
    fi
  fi
fi
