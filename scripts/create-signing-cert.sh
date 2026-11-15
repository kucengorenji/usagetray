#!/bin/bash
set -euo pipefail

# Creates a local, self-signed code-signing certificate for UsageTray.app.
#
# Why this exists: macOS keys TCC permission grants (Accessibility, Input
# Monitoring) to the app's *code identity*. An ad-hoc signature (`codesign
# --sign -`) has no certificate, so that identity comes down to the code
# hash — which changes on literally every rebuild. The result is that both
# permissions have to be granted again after every single build, and the
# shake gesture silently stops working until you do.
#
# Signing with a stable certificate instead makes the designated requirement
# stable too, so the grants survive rebuilds. This needs no paid Apple
# Developer account — the certificate never leaves this Mac.
#
# Run once:   ./scripts/create-signing-cert.sh
# Then:       ./install.sh --app, or apps/macos/build.sh (both pick it up)

CERT_NAME="${CERT_NAME:-UsageTrayDev}"
# Made under the app's earlier names, and still perfectly good identities:
# reusing one avoids a second certificate in the keychain.
for legacy in DropsiniDev DropoverCloneDev; do
  if ! security find-identity -v -p codesigning | grep -q "$CERT_NAME" \
     && security find-identity -v -p codesigning | grep -q "$legacy"; then
    CERT_NAME="$legacy"
  fi
done
# Overridable so the import can be exercised against a throwaway keychain
# rather than the real login one.
KEYCHAIN="${KEYCHAIN:-${HOME}/Library/Keychains/login.keychain-db}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCCONFIG="${REPO_ROOT}/apps/macos/Signing.xcconfig"
[ -f "$XCCONFIG" ] || cp "${XCCONFIG}.template" "$XCCONFIG"

# Points both build paths at the certificate. build.sh reads the identity
# itself, but a build started from Xcode only sees this file — leave it at
# "-" and Xcode keeps producing ad-hoc bundles whose grants die on every
# rebuild, which is the whole problem this script exists to end.
point_xcconfig_at_certificate() {
  sed -i '' "s/^LOCAL_CODE_SIGN_IDENTITY *=.*/LOCAL_CODE_SIGN_IDENTITY = ${CERT_NAME}/" "$XCCONFIG"
  echo "✏️  ${XCCONFIG} now signs with '${CERT_NAME}' (Xcode builds included)."
}

if security find-identity -v -p codesigning | grep -q "$CERT_NAME"; then
  echo "✅ Code-signing identity '${CERT_NAME}' already exists."
  point_xcconfig_at_certificate
  exit 0
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "🔑 Generating a self-signed code-signing certificate ('${CERT_NAME}')..."
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "${WORK_DIR}/key.pem" \
  -out "${WORK_DIR}/cert.pem" \
  -subj "/CN=${CERT_NAME}" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  2>/dev/null

# The PBE algorithms are pinned rather than left to openssl's defaults.
#
# OpenSSL 3 defaults PKCS#12 to AES-256-CBC with a SHA-256 MAC, and macOS's
# Security framework cannot read that — `security import` fails with
# "MAC verification failed during PKCS12 import (wrong password?)", which
# reads like a password problem and isn't one. Homebrew's openssl usually
# comes first in PATH, so this bites even though the system's LibreSSL would
# have produced a readable file. 3DES + a SHA-1 MAC is what macOS expects,
# and every openssl that matters here can still write it.
#
# A real (ephemeral, never stored) password rather than an empty one: an
# empty-password p12 is its own source of import quirks, and there's no
# benefit to it when the file is deleted seconds later.
P12_PASSWORD="$(openssl rand -hex 16)"
openssl pkcs12 -export \
  -inkey "${WORK_DIR}/key.pem" \
  -in "${WORK_DIR}/cert.pem" \
  -out "${WORK_DIR}/identity.p12" \
  -name "$CERT_NAME" \
  -certpbe PBE-SHA1-3DES \
  -keypbe PBE-SHA1-3DES \
  -macalg sha1 \
  -passout "pass:${P12_PASSWORD}"

echo "📥 Importing it into your login keychain..."
# -A plus an explicit -T for codesign: without it, every build stops on a
# "codesign wants to use your keychain" dialog.
if ! security import "${WORK_DIR}/identity.p12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -A -T /usr/bin/codesign >/dev/null; then
  echo "❌ Import failed. If this says \"MAC verification failed\", the p12 was written"
  echo "   in a format macOS can't read — check that the -certpbe/-keypbe/-macalg"
  echo "   flags above survived, and that \`openssl\` is one that honours them:"
  echo "     $(command -v openssl) -> $(openssl version)"
  exit 1
fi

# Newer macOS also gates key use behind a partition list; updating it needs
# the login keychain password. Not fatal if it's skipped — you'd just get a
# one-time "Always Allow" dialog on the first build instead.
echo "🔓 Authorising codesign to use the key (your *login password* — press Return to skip)..."
# `|| true`: read returns non-zero at EOF, which under `set -e` would kill
# the script here rather than take the documented skip path.
KEYCHAIN_PASSWORD=""
read -r -s -p "   Login password: " KEYCHAIN_PASSWORD || true
echo
if [ -n "$KEYCHAIN_PASSWORD" ]; then
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null 2>&1 \
    && echo "   ✅ Done." \
    || echo "   ⚠️  Couldn't update the partition list — you'll get an 'Always Allow' prompt on the first build instead."
else
  echo "   ⏭  Skipped — expect an 'Always Allow' prompt on the first build."
fi

echo "🔏 Marking the certificate as trusted for code signing..."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "${WORK_DIR}/cert.pem" 2>/dev/null \
  || echo "   ⚠️  Couldn't set trust automatically. Open Keychain Access → login → Certificates → ${CERT_NAME} → Get Info → Trust → Code Signing: Always Trust."

if security find-identity -v -p codesigning | grep -q "$CERT_NAME"; then
  point_xcconfig_at_certificate
  echo
  echo "🎉 '${CERT_NAME}' is ready. install.sh, build.sh and Xcode will all use it from now on."
  echo
  echo "⚠️  One-time step: the app's code identity has changed, so macOS treats it"
  echo "    as a new app — and the old grants are pinned to the previous build's"
  echo "    code hash, which is why a switch can look on while the app disagrees."
  echo "    Clear them, rebuild, then grant once more:"
  echo
  echo "      tccutil reset Accessibility dev.kucengorenji.usagetray"
  echo "      tccutil reset ListenEvent dev.kucengorenji.usagetray"
  echo "      ./install.sh --app"
else
  echo "❌ The identity still isn't visible to codesign. Fall back to Keychain Access →"
  echo "   Certificate Assistant → Create a Certificate…: name '${CERT_NAME}', identity"
  echo "   type 'Self Signed Root', certificate type 'Code Signing'."
  exit 1
fi
