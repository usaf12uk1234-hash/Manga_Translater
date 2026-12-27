#!/bin/bash
# 추가(2026-12): ONNX Runtime 을 Microsoft 공식 NuGet 패키지에서 받아 정적 라이브러리 xcframework 로 만든다.
#
# - Swift 패키지 저장소와 download.onnxruntime.ai 는 2026-12 현재 쓸 수 없다
#   (microsoft/onnxruntime 이슈 34408, 34861).
# - 1.28.0 고정 이유: 1.32.0 iOS 판에는 사용 통계를 Microsoft 로 보내는 코드가 들어 있고 기본으로 켜져 있다.
#   버전을 올릴 때는 아래 검사가 통과하는지 확인할 것.
set -euo pipefail

VERSION="1.28.0"
SHA256="769d1d3ea8ab6cd69f737c9dd4d4462aa4ad0ccfa106eaf506efc40d7bead5db"
OUTPUT="$(cd "$(dirname "$0")/../.." && pwd)/Packages/MangaOCR/Frameworks/onnxruntime.xcframework"

if [ -d "$OUTPUT" ]; then
  echo "이미 있음: $OUTPUT"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL --retry 4 --retry-delay 5 -o "$WORK/ort.nupkg" \
  "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$VERSION/microsoft.ml.onnxruntime.$VERSION.nupkg"
echo "$SHA256  $WORK/ort.nupkg" | shasum -a 256 -c -

unzip -q "$WORK/ort.nupkg" runtimes/ios/native/onnxruntime.xcframework.zip -d "$WORK"
unzip -q "$WORK/runtimes/ios/native/onnxruntime.xcframework.zip" -d "$WORK/source"

arguments=()
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
  framework="$WORK/source/onnxruntime.xcframework/$slice/onnxruntime.framework"
  if LC_ALL=C grep -aq "events.data.microsoft.com" "$framework/onnxruntime"; then
    echo "::error::ONNX Runtime $VERSION 에 외부 전송 코드가 들어 있음"
    exit 1
  fi
  mkdir -p "$WORK/$slice"
  cp "$framework/onnxruntime" "$WORK/$slice/libonnxruntime.a"
  arguments+=(-library "$WORK/$slice/libonnxruntime.a" -headers "$framework/Headers")
done

mkdir -p "$(dirname "$OUTPUT")"
xcodebuild -create-xcframework "${arguments[@]}" -output "$OUTPUT"
