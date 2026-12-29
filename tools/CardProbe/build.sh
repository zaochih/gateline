#!/bin/bash
# 不用 Gradle，直接调 SDK 工具。产物：build/CardProbe/CardProbe.apk
# 需要 platforms/android-34 与 build-tools/34.0.0，以及 JDK 17。
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/34.0.0"
platform="$sdk/platforms/android-34/android.jar"
out="$here/../../build/CardProbe"
JAVA_HOME="$(/usr/libexec/java_home -v 17)"
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"

mkdir -p "$out/classes" "$out/dex"
"$tools/aapt2" link -o "$out/base.apk" -I "$platform" --manifest "$here/AndroidManifest.xml"
javac -encoding UTF-8 -source 11 -target 11 -Xlint:-options -classpath "$platform" -d "$out/classes" \
  "$here"/src/com/zaochih/gateline/probe/*.java
"$tools/d8" --min-api 26 --lib "$platform" --output "$out/dex" "$out"/classes/com/zaochih/gateline/probe/*.class
(cd "$out/dex" && zip -q -u ../base.apk classes.dex || [ $? -eq 12 ])
"$tools/zipalign" -f 4 "$out/base.apk" "$out/aligned.apk"

# 仅供本机调试的签名
keystore="$out/debug.keystore"
[ -f "$keystore" ] || keytool -genkeypair -keystore "$keystore" -storepass android -keypass android -alias debug \
  -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug" 2>/dev/null
"$tools/apksigner" sign --ks "$keystore" --ks-pass pass:android --out "$out/CardProbe.apk" "$out/aligned.apk"
echo "$out/CardProbe.apk"
