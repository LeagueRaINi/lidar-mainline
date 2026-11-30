#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the AirPlay receiver: Shairport Sync (AirPlay 2) and NQPTP, its PTP
# timing companion, for aarch64 musl against the Alpine sysroot.
#
# Runs inside the lidar-build container (what mk-testimg.sh calls):
#   build.sh <out-dir> <alpine-sysroot>
# The sysroot needs alsa-lib-dev, openssl-dev, libplist-dev, libsodium-dev,
# libgcrypt-dev, libconfig-dev, popt-dev, avahi-dev, util-linux-dev (uuid)
# and glib-dev (the D-Bus interface); the container plistutil, xxd and
# gdbus-codegen (Shairport Sync compiles its plists and D-Bus code with
# them) and autotools.
#
# <out-dir> receives shairport-sync, nqptp and licenses/.
#
# Everything is fetched once into /src, pinned by tag and commit:
# - Shairport Sync (MIT; parts BSD-3-Clause and ISC, see its LICENSES),
#   configured for AirPlay 2, ALSA, Avahi, OpenSSL and its native D-Bus
#   interface (remote control: the Echo's volume to the sender, pause);
# - NQPTP (GPL-2.0-only), the PTP clock AirPlay 2 needs (UDP 319/320);
# - FFmpeg (LGPL-2.1-or-later, no GPL parts), reduced to what Shairport
#   Sync uses: the AAC, ALAC and PCM decoders and the resampler, linked in
#   statically. Alpine's FFmpeg is built with every codec and would bring
#   some 60 MB of video libraries along.
set -euo pipefail
shopt -s inherit_errexit	# fetch() runs in $(...)
OUT=${1:?usage: build.sh <out-dir> <alpine-sysroot>}
SYSROOT=${2:?usage: build.sh <out-dir> <alpine-sysroot>}

SPS_TAG=5.6.3
SPS_COMMIT=7ce90d89529dd760488f20592a7cbff626672f6c
NQPTP_TAG=1.2.9
NQPTP_COMMIT=ab8fb67483411640fd7f1e193889482f2421c37c
FFMPEG_TAG=n8.1.3
FFMPEG_COMMIT=1041abdc962f4cc4f394aa8de9dc5236c0c3b9e7

fetch() { # url tag commit -> source tree in /src (prints its path)
	local d=/src/$(basename "$1" .git)-$3
	if [ "$(cat "$d/.complete" 2>/dev/null)" != "$3" ]; then
		rm -rf "$d"
		git init -q "$d"
		git -C "$d" remote add origin "$1"
		git -C "$d" fetch -q --depth 1 origin "refs/tags/$2"
		git -C "$d" -c advice.detachedHead=false checkout -q FETCH_HEAD
		[ "$(git -C "$d" rev-parse HEAD)" = "$3" ] ||
			{ echo "$(basename "$1" .git) $2 is no longer $3" >&2; exit 1; }
		echo "$3" > "$d/.complete"
	fi
	echo "$d"
}
SPS=$(fetch https://github.com/mikebrady/shairport-sync.git $SPS_TAG $SPS_COMMIT)
NQPTP=$(fetch https://github.com/mikebrady/nqptp.git $NQPTP_TAG $NQPTP_COMMIT)
FFMPEG=$(fetch https://github.com/FFmpeg/FFmpeg.git $FFMPEG_TAG $FFMPEG_COMMIT)

for p in libplist-2.0 libsodium libgcrypt libconfig popt avahi-client uuid gio-unix-2.0 alsa openssl; do
	[ -e "$SYSROOT/usr/lib/pkgconfig/$p.pc" ] ||
		{ echo "build.sh: $SYSROOT lacks $p (pkg-config)" >&2; exit 1; }
done

CPU=-mcpu=cortex-a35
CC="clang --target=aarch64-alpine-linux-musl --sysroot=$SYSROOT -fuse-ld=lld $CPU"
CXX="clang++ --target=aarch64-alpine-linux-musl --sysroot=$SYSROOT -fuse-ld=lld $CPU"
CROSS=aarch64-linux-gnu-
B=/src/build/airplay-$(basename "$SYSROOT")
mkdir -p "$B" "$OUT/licenses"
log=$OUT/airplay.log
: > "$log"
run() { "$@" >> "$log" 2>&1 || { tail -n 40 "$log" >&2; exit 1; }; }

# FFmpeg, static, kept between runs (rebuilt when the pin or this file changes)
FB=$B/ffmpeg
FKEY="$FFMPEG_COMMIT $(sha256sum < "$0" | cut -c1-16)"
if [ "$(cat "$FB/.complete" 2>/dev/null)" != "$FKEY" ]; then
	rm -rf "$FB"
	mkdir -p "$FB/build"
	(cd "$FB/build" && run "$FFMPEG/configure" --prefix="$FB/install" \
		--enable-cross-compile --arch=aarch64 --target-os=linux --cc="$CC" \
		--ar=${CROSS}ar --ranlib=${CROSS}ranlib --nm=${CROSS}nm --strip=${CROSS}strip \
		--pkg-config=false --disable-autodetect --disable-everything --disable-programs \
		--disable-doc --disable-network --disable-avdevice --disable-avfilter --disable-swscale \
		--disable-debug --enable-static --disable-shared --enable-pic \
		--enable-decoder=aac,alac,pcm_s16be --enable-swresample &&
	 run make -j"$(nproc)" install)
	echo "$FKEY" > "$FB/.complete"
fi
F=$FB/install

# Autotools builds in a fresh copy of the tree each time
export PKG_CONFIG=pkg-config
export PKG_CONFIG_LIBDIR=$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig
export PKG_CONFIG_SYSROOT_DIR=$SYSROOT
HOST=(--host=aarch64-alpine-linux-musl --build=x86_64-linux-gnu)

rm -rf "$B/nqptp"
cp -a "$NQPTP" "$B/nqptp"
rm -rf "$B/nqptp/.git"	# the version string is the release's, not git describe's
(cd "$B/nqptp" && run autoreconf -fi &&
 run ./configure "${HOST[@]}" CC="$CC" AR=${CROSS}ar RANLIB=${CROSS}ranlib CFLAGS="-O2" LDFLAGS="-s" \
	ac_cv_func_malloc_0_nonnull=yes &&
 run make -j"$(nproc)")
install -m755 "$B/nqptp/nqptp" "$OUT/nqptp"
install -m644 "$NQPTP/LICENSE" "$OUT/licenses/LICENSE.nqptp"

rm -rf "$B/shairport-sync"
cp -a "$SPS" "$B/shairport-sync"
rm -rf "$B/shairport-sync/.git"
# FFmpeg from above, not through pkg-config: static, in the order the
# linker needs
(cd "$B/shairport-sync" && run autoreconf -fi &&
 run ./configure "${HOST[@]}" CC="$CC" CXX="$CXX" AR=${CROSS}ar RANLIB=${CROSS}ranlib \
	CFLAGS="-O2 -Wno-nullability-completeness" CXXFLAGS="-O2 -Wno-nullability-completeness" LDFLAGS="-s" \
	libavutil_CFLAGS="-I$F/include" libavutil_LIBS="$F/lib/libavutil.a -lm" \
	libavcodec_CFLAGS="-I$F/include" libavcodec_LIBS="$F/lib/libavcodec.a" \
	libavformat_CFLAGS="-I$F/include" libavformat_LIBS="$F/lib/libavformat.a" \
	libswresample_CFLAGS="-I$F/include" libswresample_LIBS="$F/lib/libswresample.a" \
	--sysconfdir=/etc --without-configfiles --with-alsa --with-avahi --with-ssl=openssl \
	--with-airplay-2 --with-dbus-interface &&
 run make -j"$(nproc)")
install -m755 "$B/shairport-sync/shairport-sync" "$OUT/shairport-sync"
install -m644 "$SPS/LICENSES" "$OUT/licenses/LICENSES.shairport-sync"
install -m644 "$SPS/tinyhttp/LICENSE" "$OUT/licenses/LICENSE.shairport-sync-tinyhttp"
install -m644 "$FFMPEG/COPYING.LGPLv2.1" "$OUT/licenses/COPYING.LGPLv2.1.ffmpeg"
install -m644 "$FFMPEG/LICENSE.md" "$OUT/licenses/LICENSE.md.ffmpeg"
rm "$log"
