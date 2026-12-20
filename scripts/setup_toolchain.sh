#!/usr/bin/env bash
# Installs the project-local toolchain into .toolchain/ (inside this folder):
#   - Temurin JDK 21
#   - Android command-line tools + platform-tools, platform 36, build-tools 36
#   - Gradle 8.10.2 wrapper distribution (pre-fetched with curl; some networks
#     block Java from reaching GitHub's release CDN)
# Flutter itself is expected at ~/flutter (or on PATH).
# Deleting the project folder removes everything installed here.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
TC="$ROOT/.toolchain"
mkdir -p "$TC"
source "$ROOT/env.sh"

if [ ! -x "$JAVA_HOME/bin/java" ]; then
  echo "→ JDK 21"
  ARCH=$( [ "$(uname -m)" = arm64 ] && echo aarch64 || echo x64 )
  curl -sSL -o "$TC/jdk.tar.gz" "https://api.adoptium.net/v3/binary/latest/21/ga/mac/$ARCH/jdk/hotspot/normal/eclipse"
  mkdir -p "$TC/jdk" && tar -xzf "$TC/jdk.tar.gz" -C "$TC/jdk" --strip-components=1 && rm "$TC/jdk.tar.gz"
fi

if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  echo "→ Android command-line tools"
  curl -sSL -o "$TC/cmdtools.zip" https://dl.google.com/android/repository/commandlinetools-mac-13114758_latest.zip
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  unzip -q "$TC/cmdtools.zip" -d "$ANDROID_HOME/cmdline-tools"
  mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm "$TC/cmdtools.zip"
fi

echo "→ Android SDK packages"
yes | sdkmanager --licenses >/dev/null 2>&1 || true
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0" >/dev/null

URL="$(grep distributionUrl android/gradle/wrapper/gradle-wrapper.properties | cut -d= -f2 | sed 's/\\:/:/g')"
NAME="$(basename "$URL" .zip)"
HASH="$(python3 -c "
import hashlib,sys
d=int.from_bytes(hashlib.md5(sys.argv[1].encode()).digest(),'big')
s='';a='0123456789abcdefghijklmnopqrstuvwxyz'
while d: d,r=divmod(d,36); s=a[r]+s
print(s)" "$URL")"
DIST="$GRADLE_USER_HOME/wrapper/dists/$NAME/$HASH"
if [ ! -f "$DIST/$NAME.zip" ]; then
  echo "→ Gradle ($NAME)"
  mkdir -p "$DIST"
  curl -sSL -o "$DIST/$NAME.zip" "$URL"
fi

# Point Gradle at the local JDK via the project-local Gradle home (not committed).
mkdir -p "$GRADLE_USER_HOME"
echo "org.gradle.java.home=$JAVA_HOME" > "$GRADLE_USER_HOME/gradle.properties"

flutter pub get
echo "✓ Toolchain ready. Next: source env.sh && ./scripts/build_release.sh"
