#!/bin/bash
# Android telefonlara MTP ile erişim için libmtp ve libusb'yi kaynaktan, evrensel (arm64 + x86_64) ve macOS 15 uyumlu
# dinamik kitaplık olarak derler. İkisi de LGPL-2.1; uygulamaya Contents/Frameworks altında ayrı dosya olarak girer
# (bkz. scripts/build_app.sh, Resources/ThirdPartyNotices.txt). Sürümler ve özetler sabittir; yükseltirken ikisini
# birlikte değiştirin.
#
#   scripts/build_libmtp.sh          # build/vendor/lib içinde yoksa ya da sürüm değiştiyse derler
#   FORCE=1 scripts/build_libmtp.sh  # yeniden derler
#
# Çıktı: build/vendor/lib/libmtp.9.dylib, build/vendor/lib/libusb-1.0.0.dylib, build/vendor/licenses/
set -euo pipefail
cd "$(dirname "$0")/.."

LIBUSB_VERSION=1.0.30
LIBUSB_URL="https://github.com/libusb/libusb/releases/download/v$LIBUSB_VERSION/libusb-$LIBUSB_VERSION.tar.bz2"
LIBUSB_SHA256=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
LIBMTP_VERSION=1.1.23
LIBMTP_URL="https://downloads.sourceforge.net/project/libmtp/libmtp/$LIBMTP_VERSION/libmtp-$LIBMTP_VERSION.tar.gz"
LIBMTP_SHA256=74a2b6e8cb4a0304e95b995496ea3ac644c29371649b892b856e22f12a0bdeed
MIN_MACOS=15.0

VENDOR="$PWD/build/vendor"
OUT="$VENDOR/lib"
STAMP="$VENDOR/.stamp"
WANT="libusb $LIBUSB_VERSION, libmtp $LIBMTP_VERSION, macOS $MIN_MACOS"
if [[ "${FORCE:-0}" != "1" && -f "$OUT/libmtp.9.dylib" && -f "$OUT/libusb-1.0.0.dylib" && "$(cat "$STAMP" 2>/dev/null)" == "$WANT" ]]; then
  exit 0
fi

# Xcode'un derleyicisi ve SDK'sı (Command Line Tools'un SDK'sı yeni Xcode bağlayıcısıyla uyuşmayabiliyor).
DEV="$(xcode-select -p)"
CC="$DEV/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
[[ -x "$CC" ]] || CC="$(xcrun -f clang)"
SDK="$DEV/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
[[ -d "$SDK" ]] || SDK="$(xcrun --sdk macosx --show-sdk-path)"

SRC="$VENDOR/src"
rm -rf "$VENDOR"
mkdir -p "$SRC" "$OUT" "$VENDOR/licenses"

# libmtp'nin configure betiği pkg-config ister; libusb'nin yolları ortam değişkenleriyle verildiği için yalnızca sürümü
# söyleyen küçük bir yerine-geçen yeter (pkg-config kurmak gerekmesin).
cat > "$VENDOR/pkg-config" <<SHIM
#!/bin/sh
case "\$*" in *--modversion*) echo $LIBUSB_VERSION ;; esac
exit 0
SHIM
chmod +x "$VENDOR/pkg-config"

fetch() {   # url sha256 hedef
  echo "▸ İndiriliyor: $1"
  curl -fsSL --retry 3 -o "$3" "$1"
  local sum
  sum=$(shasum -a 256 "$3" | cut -d' ' -f1)
  if [[ "$sum" != "$2" ]]; then
    echo "✘ Özet tutmuyor: $3 ($sum)" >&2
    exit 1
  fi
}
fetch "$LIBUSB_URL" "$LIBUSB_SHA256" "$SRC/libusb.tar.bz2"
fetch "$LIBMTP_URL" "$LIBMTP_SHA256" "$SRC/libmtp.tar.gz"

for ARCH in arm64 x86_64; do
  HOST=$([[ $ARCH == arm64 ]] && echo aarch64-apple-darwin || echo x86_64-apple-darwin)
  PREFIX="$VENDOR/$ARCH"
  FLAGS="-arch $ARCH -mmacosx-version-min=$MIN_MACOS -isysroot $SDK -O2"
  WORK="$SRC/$ARCH"
  mkdir -p "$WORK"
  tar -xjf "$SRC/libusb.tar.bz2" -C "$WORK"
  tar -xzf "$SRC/libmtp.tar.gz" -C "$WORK"

  echo "▸ libusb $LIBUSB_VERSION ($ARCH)"
  (cd "$WORK/libusb-$LIBUSB_VERSION" &&
    ./configure --host="$HOST" --prefix="$PREFIX" --disable-static CC="$CC" CFLAGS="$FLAGS" LDFLAGS="$FLAGS" >/dev/null &&
    make -j"$(sysctl -n hw.ncpu)" >/dev/null && make install >/dev/null)

  echo "▸ libmtp $LIBMTP_VERSION ($ARCH)"
  # MTPZ (eski Zune aygıtları) libgcrypt ister; telefonlar için gerekmez. pkg-config yerine yollar doğrudan verilir.
  (cd "$WORK/libmtp-$LIBMTP_VERSION" &&
    ./configure --host="$HOST" --prefix="$PREFIX" --disable-static --disable-mtpz PKG_CONFIG="$VENDOR/pkg-config" \
      LIBUSB_CFLAGS="-I$PREFIX/include/libusb-1.0" LIBUSB_LIBS="-L$PREFIX/lib -lusb-1.0" \
      CC="$CC" CFLAGS="$FLAGS" LDFLAGS="$FLAGS" >/dev/null &&
    make -C src -j"$(sysctl -n hw.ncpu)" >/dev/null && make -C src install >/dev/null)
done

echo "▸ Evrensel kitaplıklar"
for LIB in libusb-1.0.0.dylib libmtp.9.dylib; do
  lipo -create "$VENDOR/arm64/lib/$LIB" "$VENDOR/x86_64/lib/$LIB" -output "$OUT/$LIB"
done
# Kimlikler ve bağımlılık: libmtp, libusb'yi kendi yanında arar (uygulamada ikisi de Contents/Frameworks'te).
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$OUT/libusb-1.0.0.dylib"
install_name_tool -id "@rpath/libmtp.9.dylib" "$OUT/libmtp.9.dylib"
for ARCH in arm64 x86_64; do
  OLD=$(otool -arch "$ARCH" -L "$OUT/libmtp.9.dylib" | awk '/libusb-1.0/ {print $1; exit}')
  [[ -n "$OLD" ]] && install_name_tool -change "$OLD" "@loader_path/libusb-1.0.0.dylib" "$OUT/libmtp.9.dylib" 2>/dev/null || true
done
# Başlık dosyası depoda Sources/CMTP/include/libmtp.h olarak durur (uygulama kitaplığı açılışta dlopen ile yükler,
# derlemede yalnızca türler gerekir); sürüm yükseltilince oraya kopyalanmalı.
mkdir -p "$VENDOR/include"
cp "$VENDOR/arm64/include/libmtp.h" "$VENDOR/include/libmtp.h"
if ! cmp -s "$VENDOR/include/libmtp.h" Sources/CMTP/include/libmtp.h; then
  echo "⚠ Sources/CMTP/include/libmtp.h bu sürümün başlığından farklı: cp build/vendor/include/libmtp.h Sources/CMTP/include/" >&2
fi
cp "$SRC/arm64/libusb-$LIBUSB_VERSION/COPYING" "$VENDOR/licenses/libusb-COPYING.txt"
cp "$SRC/arm64/libmtp-$LIBMTP_VERSION/COPYING" "$VENDOR/licenses/libmtp-COPYING.txt"
rm -rf "$SRC" "$VENDOR/arm64" "$VENDOR/x86_64" "$VENDOR/pkg-config"
echo "$WANT" > "$STAMP"

# Denetim: iki mimari, macOS 15, libmtp yalnızca sistem kitaplıklarına ve yanındaki libusb'ye bağlı.
for LIB in "$OUT"/*.dylib; do
  [[ "$(lipo -archs "$LIB")" == *arm64* && "$(lipo -archs "$LIB")" == *x86_64* ]] || { echo "✘ Evrensel değil: $LIB" >&2; exit 1; }
  if otool -L "$LIB" | grep -E "^\s" | grep -vE "^\s+(/usr/lib/|/System/|@rpath/|@loader_path/)" | grep -q .; then
    echo "✘ Beklenmeyen bağımlılık: $LIB" >&2; otool -L "$LIB" >&2; exit 1
  fi
done
echo "✔ $OUT ($WANT)"
