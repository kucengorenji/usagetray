#!/bin/bash
set -euo pipefail

# Creates a local, self-signed code-signing certificate for Dropover Clone.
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
# Then:       ./build.sh   (picks the identity up automatically)

CERT_NAME="${CERT_NAME:-DropoverCloneDev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCCONFIG="${REPO_ROOT}/Signing.xcconfig"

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

openssl pkcs12 -export \
  -inkey "${WORK_DIR}/key.pem" \
  -in "${WORK_DIR}/cert.pem" \
  -out "${WORK_DIR}/identity.p12" \
  -name "$CERT_NAME" \
  -passout pass:

echo "📥 Importing it into your login keychain..."
# -A plus an explicit -T for codesign: without it, every build stops on a
# "codesign wants to use your keychain" dialog.
security import "${WORK_DIR}/identity.p12" -k "$KEYCHAIN" -P "" -A -T /usr/bin/codesign >/dev/null

# Newer macOS also gates key use behind a partition list; updating it needs
# the login keychain password. Not fatal if it's skipped — you'd just get a
# one-time "Always Allow" dialog on the first build instead.
echo "🔓 Authorising codesign to use the key (your *login password* — press Return to skip)..."
read -r -s -p "   Login password: " KEYCHAIN_PASSWORD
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
  echo "🎉 '${CERT_NAME}' is ready. ./build.sh and Xcode will both use it from now on."
  echo
  echo "⚠️  One-time step: the app's code identity has changed, so macOS treats it"
  echo "    as a new app — and the old grants are pinned to the previous build's"
  echo "    code hash, which is why a switch can look on while the app disagrees."
  echo "    Clear them, rebuild, then grant once more:"
  echo
  echo "      tccutil reset Accessibility com.mikelrisyad.dropover-clone"
  echo "      tccutil reset ListenEvent com.mikelrisyad.dropover-clone"
  echo "      ./build.sh && open build/DropoverClone.app"
else
  echo "❌ The identity still isn't visible to codesign. Fall back to Keychain Access →"
  echo "   Certificate Assistant → Create a Certificate…: name '${CERT_NAME}', identity"
  echo "   type 'Self Signed Root', certificate type 'Code Signing'."
  exit 1
fi
