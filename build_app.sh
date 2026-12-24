#!/bin/zsh
# 세미나 기록 앱 빌드 → dist/SemRec.app, dist/SemRec.zip (다른 사람에게 줄 파일)
# 지우는 것: 이 스크립트가 예전에 만든 dist/SemRec.app 하나뿐 (경로를 정확히 확인한 뒤). 기록은 dist/build/semrec_build.log
set -e
cd "$(dirname "$0")"
HERE="$PWD"
OUT="$HERE/dist"; B="$OUT/build"; APP="$OUT/SemRec.app"; NEW="$B/SemRec.app"
LOG="$B/semrec_build.log"
mkdir -p "$B" "$(dirname "$LOG")"

ARCHS=(arm64 x86_64)
# 주의: Mac 파일 이름은 대소문자를 구분하지 않으므로 중간 파일 이름을 engine / ui 로 나눈다
echo "1/4·2/4 엔진·화면 빌드 (4개 동시에)"
ENG=(main MeetingWatch Lang SystemTap Notes Multi Mic Reactions Sounds SlideCrop SlideDedupe Material FileJob Report)
rm -f "$B"/engine-{arm64,x86_64} "$B"/ui-{arm64,x86_64}   # 예전 결과가 새것인 척하지 않게 (이 스크립트가 만든 중간 파일만)
for a in $ARCHS; do
  mkdir -p "$B/strings/eng-$a" "$B/strings/app-$a"
  swiftc -O -swift-version 5 -target $a-apple-macos26.0 ${ENG/%/.swift} -o "$B/engine-$a" -emit-localized-strings -emit-localized-strings-path "$B/strings/eng-$a" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist > "$B/engine-$a.log" 2>&1 &
  swiftc -O -parse-as-library -target $a-apple-macos26.0 app/SemRecApp.swift app/Onboarding.swift app/Settings.swift app/DogBite.swift app/Look.swift -o "$B/ui-$a" -emit-localized-strings -emit-localized-strings-path "$B/strings/app-$a" > "$B/ui-$a.log" 2>&1 &
done
wait
for x in engine ui; do
  for a in $ARCHS; do [ -f "$B/$x-$a" ] || { grep -A3 "error:" "$B/$x-$a.log"; echo "빌드 실패: $x-$a"; exit 1; }; done
  lipo -create "$B/$x-arm64" "$B/$x-x86_64" -output "$B/$x"
done

echo "3/4 아이콘"
if [ ! -f "$B/AppIcon.icns" ] || [ app/make_icon.swift -nt "$B/AppIcon.icns" ]; then
  swift app/make_icon.swift "$B/icon_1024.png"
  IS="$B/AppIcon.iconset"; mkdir -p "$IS"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$B/icon_1024.png" --out "$IS/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$B/icon_1024.png" --out "$IS/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$IS" -o "$B/AppIcon.icns"
fi

# 녹화 창을 무는 강아지 그림 (dog/png 은 draw_dog.swift 가 만든 것)
[ -f app/dog/png/rig.json ] || swift app/dog/draw_dog.swift app/dog/png
echo "4/4 앱 묶기·서명"
[ -e "$NEW" ] && [ "$NEW" = "$HERE/dist/build/SemRec.app" ] && rm -rf "$NEW"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp app/Info.plist "$NEW/Contents/Info.plist"
cp "$B/ui" "$NEW/Contents/MacOS/SemRec"
cp "$B/engine" "$NEW/Contents/Resources/semrec"
cp "$B/AppIcon.icns" "$NEW/Contents/Resources/AppIcon.icns"
ditto app/dog/png "$NEW/Contents/Resources/dog"
ditto app/fonts "$NEW/Contents/Resources/fonts"   # 제목 글꼴 주아 + 사용 조건(OFL)
ditto app/dog/ui "$NEW/Contents/Resources/dog/ui"   # 포근한 화면의 강아지 표정
python3 i18n/make_lproj.py "$NEW/Contents/Resources" "$B/strings"
# 서명: 키체인에 「SemRec Local Signing」 인증서가 있으면 그것으로 (매번 같은 서명 → macOS 권한이 빌드 후에도 유지됨)
#       없으면 임시 서명 (이 경우 빌드할 때마다 화면 기록 권한을 다시 묻는다)
SIGN=$(security find-identity 2>/dev/null | awk '/"SemRec Local Signing"/ {print $2; exit}')
[ -z "$SIGN" ] && SIGN="-" && echo "주의: 서명용 인증서가 없어 임시 서명합니다"
codesign --force -s "$SIGN" --identifier local.semrec "$NEW/Contents/Resources/semrec"
codesign --force -s "$SIGN" --identifier local.semrec.app "$NEW"
codesign --verify "$NEW"
# 엔진이 제대로 들어갔는지 확인 (앱 화면이 들어가면 진단이 멈춘다)
"$NEW/Contents/Resources/semrec" 2>&1 | grep -q "semrec rec" || { echo "엔진 확인 실패"; exit 1; }

if [ -e "$APP" ]; then
  if [ "$APP" = "$HERE/dist/SemRec.app" ]; then
    echo "$(date '+%F %T')\tremove-old-build\t$APP" >> "$LOG"
    rm -rf "$APP"
  else
    echo "예상과 다른 경로라 멈춤: $APP"; exit 1
  fi
fi
mv "$NEW" "$APP"

# 배포용 zip (앱 + 안내문)
PKG="$B/package"; mkdir -p "$PKG"
[ -e "$PKG/SemRec.app" ] && [ "$PKG" = "$HERE/dist/build/package" ] && rm -rf "$PKG/SemRec.app"
ditto "$APP" "$PKG/SemRec.app"
rm -f "$PKG"/*.txt(N)   # 이 스크립트가 넣었던 안내문 사본만
cp はじめにお読みください.txt "$PKG/日本語_はじめにお読みください.txt"
cp READ_ME_FIRST.txt "$PKG/English_READ_ME_FIRST.txt"
cp 설치_먼저_읽어주세요.txt "$PKG/한국어_설치_먼저_읽어주세요.txt"
cp 읽어주세요.txt "$PKG/한국어_쓰는법.txt"
ZIP="$OUT/SemRec.zip"
[ -e "$ZIP" ] && echo "$(date '+%F %T')\treplace-zip\t$ZIP" >> "$LOG"
# __MACOSX 잡동사니 없이 묶음
[ -e "$ZIP.tmp" ] && [ "$ZIP.tmp" = "$HERE/dist/SemRec.zip.tmp" ] && rm -f "$ZIP.tmp"
ditto -c -k --norsrc --noextattr --noqtn "$PKG" "$ZIP.tmp" && mv -f "$ZIP.tmp" "$ZIP"
echo "완료: $APP"
echo "배포용: $ZIP ($(du -h "$ZIP" | cut -f1))"
