# Source this file before building:  source env.sh
# Everything this project downloads or generates (JDK, Android SDK, pub packages,
# Gradle caches and daemon logs, Android user data) lives under .toolchain/,
# so deleting the project folder removes all of it. Flutter itself is the
# global SDK already installed on this machine (~/flutter).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"
export JAVA_HOME="$ROOT/.toolchain/jdk/Contents/Home"
export ANDROID_HOME="$ROOT/.toolchain/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_USER_HOME="$ROOT/.toolchain/android-user"
export PUB_CACHE="$ROOT/.toolchain/pub-cache"
export GRADLE_USER_HOME="$ROOT/.toolchain/gradle-home"
export KOTLIN_DAEMON_DIR="$ROOT/.toolchain/kotlin-daemon"
export TMPDIR="$ROOT/.toolchain/tmp/"
mkdir -p "$TMPDIR"
export PATH="$HOME/flutter/bin:$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
