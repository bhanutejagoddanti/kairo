#!/usr/bin/env bash
# Creates a release keystore in android/keystore/ and android/key.properties
# (both git-ignored). Run once:  ./scripts/make_keystore.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
mkdir -p android/keystore
if [ -f android/keystore/release.jks ]; then echo "Keystore exists"; exit 0; fi
PASS="$(openssl rand -hex 16)"
keytool -genkeypair -v -keystore android/keystore/release.jks -storetype PKCS12 \
  -alias kairo -keyalg RSA -keysize 2048 -validity 10000 \
  -storepass "$PASS" -keypass "$PASS" -dname "CN=Kairo Smart To-Do, O=Kairo, C=US" >/dev/null 2>&1
cat > android/key.properties <<PROPS
storeFile=keystore/release.jks
storePassword=$PASS
keyPassword=$PASS
keyAlias=kairo
PROPS
echo "Release keystore created at android/keystore/release.jks (back it up!)"
