#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a bring-up test filesystem for lidar: kernel + DTB + a small Alpine
# initramfs with a root shell on the debug UART (ttyS0, TM58) and on USB
# serial gadget, packed as an ext4 image that U-Boot boots via extlinux.
#
# Runs inside the lidar-build container after `build.sh linux lidar`:
#   build.sh testimg            -> /work/out/lidar-test-system.ext4
#
# Flash with U-Boot fastboot (hold Volume Up at power-on), no UART input needed:
#   fastboot flash system_b out/lidar-test-system.ext4
#   fastboot oem run:"setenv lidar_slot b; saveenv; boot"
set -euo pipefail
B=${1:-/src/build/lidar}
# The Alpine release and every package are pinned in tools/alpine.lock
# (alpine-fetch.py --update writes it)
LOCK=/work/tools/alpine.lock
read -r _ ALPINE ROOTFS_SUM < <(grep '^release ' $LOCK)
REL=https://dl-cdn.alpinelinux.org/alpine/v${ALPINE%.*}/releases/aarch64
ROOTFS=alpine-minirootfs-$ALPINE-aarch64.tar.gz
OUT=/work/out
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# Additional packages for optional companion services.
COMPANION_RUNTIME=()
COMPANION_DEVEL=()

if [ -n "${LIDAR_COMPANION:-}" ]; then
    COMPANION_RUNTIME=(libprotobuf libcurl mpg123)
    COMPANION_DEVEL=(protobuf-dev curl-dev nlohmann-json)
fi

mkdir -p "$T/initramfs" "$T/fs/boot/extlinux"
curl -fsSL "$REL/$ROOTFS" -o "$T/$ROOTFS"
echo "$ROOTFS_SUM  $T/$ROOTFS" | sha256sum -c --quiet
tar -xzf "$T/$ROOTFS" -C "$T/initramfs"
python3 /work/tools/alpine-fetch.py "$T/initramfs" alsa-utils i2c-tools evtest iw wpa_supplicant \
	wireless-regdb busybox-extras uboot-tools webrtc-audio-processing-2 socat libgpiod cjson \
	alsa-ucm-conf bluez-btmgmt bluez-btmon bluez dbus bluez-alsa bluez-alsa-utils bluez-tools e2fsprogs-extra \
	onnxruntime avahi libplist libsodium libgcrypt libconfig popt su-exec dropbear dropbear-scp tcpdump vim procps-ng \
	"${COMPANION_RUNTIME[@]}"
# Package scripts do not run here: the system bus's own user, which dbus'
# install script would add, and the one avahi-daemon drops to
grep -q '^messagebus:' "$T/initramfs/etc/passwd" ||
	echo 'messagebus:x:100:101:messagebus:/run/dbus:/sbin/nologin' >> "$T/initramfs/etc/passwd"
grep -q '^messagebus:' "$T/initramfs/etc/group" ||
	echo 'messagebus:x:101:messagebus' >> "$T/initramfs/etc/group"
grep -q '^avahi:' "$T/initramfs/etc/passwd" ||
	echo 'avahi:x:102:102:avahi:/run/avahi-daemon:/sbin/nologin' >> "$T/initramfs/etc/passwd"
grep -q '^avahi:' "$T/initramfs/etc/group" ||
	echo 'avahi:x:102:avahi' >> "$T/initramfs/etc/group"
# shairport-sync's own user (lidar-airplay starts it with su-exec), in the
# audio group for the speaker
grep -q '^shairport:' "$T/initramfs/etc/passwd" ||
	echo 'shairport:x:103:18:shairport:/run/lidar-airplay:/sbin/nologin' >> "$T/initramfs/etc/passwd"
# avahi's examples would announce an SSH server there is none of
rm -f "$T"/initramfs/etc/avahi/services/*.service
# fw_printenv/fw_setenv: U-Boot keeps its environment at the top of misc
cat > "$T/initramfs/etc/fw_env.config" <<'EOF'
/dev/disk/by-partlabel/misc 0x70000 0x10000
/dev/disk/by-partlabel/misc 0x60000 0x10000
EOF
# The release this image belongs to: release.yml passes the tag, anything
# else is a local build
echo "${LIDAR_VERSION:-local}" > "$T/initramfs/etc/lidar-release"
# MT7668 ROM patch from linux-firmware (redistributable), for Bluetooth and
# Wi-Fi alike: under mainline btmtksdio the Bluetooth firmware crashes on
# Amazon's newer patch (2025 build) at its first LE or vendor command.
LF=https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain
mkdir -p "$T/initramfs/lib/firmware/mediatek"
curl -fsSL "$LF/mediatek/mt7668pr2h.bin?h=20261019" -o "$T/initramfs/lib/firmware/mediatek/mt7668pr2h.bin"
echo "465ed634c61b46b34bb21240736f33d3d347fefec7cbfbd1cb6e63334aec4cc9  $T/initramfs/lib/firmware/mediatek/mt7668pr2h.bin" |
	sha256sum -c --quiet
mkdir -p "$T/initramfs/usr/share/licenses/linux-firmware"
curl -fsSL "$LF/LICENSES/LICENCE.mediatek?h=20261019" -o "$T/initramfs/usr/share/licenses/linux-firmware/LICENCE.mediatek"
echo "a90d3f66704d85889945fec5525ea77622549da83aced1aac99828383f8f1805  $T/initramfs/usr/share/licenses/linux-firmware/LICENCE.mediatek" |
	sha256sum -c --quiet
# the WLAN driver asks for the same patch under its own name
ln -s mediatek/mt7668pr2h.bin "$T/initramfs/lib/firmware/mt7668_patch_e2_hdr.bin"

make -C /src/linux O="$B" -s INSTALL_MOD_PATH="$T/initramfs" INSTALL_MOD_STRIP=1 modules_install
# Out-of-tree MT7668 WLAN driver, built against this exact kernel
KOBJ="$B" MOBJ="$B-wifi-mod" bash /work/lidar-wifi/build.sh modules >/dev/null
KREL=$(cat "$B/include/config/kernel.release")
install -D -m644 "$B-wifi-mod/wlan_mt76x8_sdio.ko" "$T/initramfs/lib/modules/$KREL/extra/wlan_mt76x8_sdio.ko"
depmod -b "$T/initramfs" "$KREL"
# Keep only the modules this board uses (tools/initramfs-modules.txt) and
# what they depend on; then index again.
python3 - "$T/initramfs/lib/modules/$KREL" /work/tools/initramfs-modules.txt <<'EOF'
import os, re, sys
mdir, listfile = sys.argv[1], sys.argv[2]
norm = lambda n: os.path.basename(n).split(".ko")[0].replace("-", "_")
deps, path = {}, {}
for line in open(os.path.join(mdir, "modules.dep")):
    mod, rest = line.split(":", 1)
    path[norm(mod)] = mod
    deps[norm(mod)] = [norm(d) for d in rest.split()]
for line in open(os.path.join(mdir, "modules.softdep")):
    m = re.match(r"softdep (\S+) (.*)", line)
    if m:
        deps.setdefault(norm(m[1]), []).extend(
            norm(w) for w in m[2].split() if not w.endswith(":"))
want = [norm(l.strip()) for l in open(listfile) if l.strip() and not l.strip().startswith("#")]
missing = [w for w in want if w not in path]
if missing:
    sys.exit("initramfs-modules.txt: not built: " + " ".join(missing))
whole = ("kernel/net/", "kernel/crypto/", "kernel/lib/", "kernel/arch/", "extra/")
# the whole-kept modules need their dependencies too
keep, todo = set(), list(want) + [m for m, p in path.items() if p.startswith(whole)]
while todo:
    m = todo.pop()
    if m in path and m not in keep:
        keep.add(m)
        todo += deps.get(m, [])
removed = 0
for m, p in path.items():
    if m not in keep and not p.startswith(whole):
        os.remove(os.path.join(mdir, p))
        removed += 1
for root, dirs, files in os.walk(mdir, topdown=False):
    if root != mdir and not os.listdir(root):
        os.rmdir(root)
print(f"modules: kept {len(path) - removed} of {len(path)}")
EOF
depmod -b "$T/initramfs" "$KREL"
# static arm64 builds of tools/*.c (need libc6-dev-arm64-cross)
aarch64-linux-gnu-gcc -O2 -static -o "$T/devmem" /work/tools/devmem.c
install -m755 "$T/devmem" "$T/initramfs/usr/bin/devmem"
aarch64-linux-gnu-gcc -O2 -Wall -static -o "$T/lidar-listen" /work/tools/lidar-listen.c
install -m755 "$T/lidar-listen" "$T/initramfs/usr/bin/lidar-listen"
# lidar-voice and lidar-dsp link against Alpine libraries: clang builds them
# for musl against an Alpine sysroot, cached per Alpine release in /src and
# rebuilt when the package list or the lock changes.
SYSROOT=/src/alpine-sysroot-$ALPINE

if [ -n "${LIDAR_COMPANION:-}" ]; then
    SYSROOT="${SYSROOT}-companion"
fi
SYSPKGS="musl-dev libstdc++-dev gcc alsa-lib-dev webrtc-audio-processing-2-dev cjson-dev openssl-dev onnxruntime-dev
	libplist-dev libsodium-dev libgcrypt-dev libconfig-dev popt-dev avahi-dev util-linux-dev glib-dev"
if [ "${#COMPANION_DEVEL[@]}" -gt 0 ]; then
    SYSPKGS="$SYSPKGS ${COMPANION_DEVEL[*]}"
fi

SYSKEY="$SYSPKGS $(sha256sum < $LOCK | cut -c1-16)"
if [ "$(cat "$SYSROOT/.complete" 2>/dev/null)" != "$SYSKEY" ]; then
	rm -rf "$SYSROOT"
	mkdir -p "$SYSROOT"
	tar -xzf "$T/$ROOTFS" -C "$SYSROOT"
	python3 /work/tools/alpine-fetch.py "$SYSROOT" $SYSPKGS
	echo "$SYSKEY" > "$SYSROOT/.complete"
fi
clang++ --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=c++17 -O2 -ffp-contract=fast -Wall -Wextra -Wno-nullability-completeness \
	-isystem "$SYSROOT/usr/include/webrtc-audio-processing-2" \
	-DWEBRTC_POSIX -DWEBRTC_LIBRARY_IMPL -s -o "$T/lidar-voice" /work/tools/lidar-voice.cc \
	-lwebrtc-audio-processing-2 -lasound
install -m755 "$T/lidar-voice" "$T/initramfs/usr/bin/lidar-voice"
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -ffp-contract=fast -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-dsp" /work/tools/lidar-dsp.c -lcjson -lasound -lm
install -m755 "$T/lidar-dsp" "$T/initramfs/usr/bin/lidar-dsp"
# Bluetooth headphone output worker
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-bt-output" /work/tools/lidar-bt-output.c -lasound
install -m755 "$T/lidar-bt-output" "$T/initramfs/usr/bin/lidar-bt-output"
install -m755 /work/tools/lidar-bt-supervisor.sh "$T/initramfs/usr/bin/lidar-bt-supervisor"


aarch64-linux-gnu-gcc -O2 -Wall -static -o "$T/lidar-xmodem" /work/tools/lidar-xmodem.c
install -m755 "$T/lidar-xmodem" "$T/initramfs/usr/bin/lidar-xmodem"
# HTTPS with a checked certificate, for lidar-update
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-fetch" /work/tools/lidar-fetch.c -lssl -lcrypto
install -m755 "$T/lidar-fetch" "$T/initramfs/usr/bin/lidar-fetch"
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-player" /work/tools/lidar-player.c -lasound
install -m755 "$T/lidar-player" "$T/initramfs/usr/bin/lidar-player"
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -ffp-contract=fast -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-viz" /work/tools/lidar-viz.c -lasound -lm
install -m755 "$T/lidar-viz" "$T/initramfs/usr/bin/lidar-viz"
clang --target=aarch64-alpine-linux-musl --sysroot="$SYSROOT" -fuse-ld=lld \
	-std=gnu11 -O2 -ffp-contract=fast -Wall -Wextra -Wno-nullability-completeness \
	-s -o "$T/lidar-aux" /work/tools/lidar-aux.c -lasound -lm
install -m755 "$T/lidar-aux" "$T/initramfs/usr/bin/lidar-aux"
# Optional Home Assistant and Sendspin companion services.
# Built independently against the same target Alpine sysroot.
if [ -n "${LIDAR_COMPANION:-}" ]; then
    echo "Building LIDAR companion services"

    if [ ! -x "$LIDAR_COMPANION/lidar/build-all.sh" ]; then
        echo "Invalid LIDAR_COMPANION: $LIDAR_COMPANION" >&2
        exit 1
    fi

    SYSROOT="$SYSROOT" \
        SENDSPIN_SRC="/src/sendspin-integrated-$ALPINE" \
        SENDSPIN_BUILD="/src/build/sendspin-integrated-$ALPINE" \
        bash "$LIDAR_COMPANION/lidar/build-sendspin.sh"

    SYSROOT="$SYSROOT" \
        bash "$LIDAR_COMPANION/lidar/build-all.sh"

    install -m755 \
        "$LIDAR_COMPANION/out-lidar/lidar-ha" \
        "$LIDAR_COMPANION/out-lidar/lidar-sendspin" \
        "$T/initramfs/usr/bin/"

    LICENSE_DIR="$T/initramfs/usr/share/licenses/lidar-ha-services"

    install -d "$LICENSE_DIR"

    install -m644 \
        "$LIDAR_COMPANION/LICENSE" \
        "$LIDAR_COMPANION/THIRD_PARTY_NOTICES.md" \
        "$LIDAR_COMPANION/PROVENANCE.txt" \
        "$LICENSE_DIR/"

    install -m644 \
        "$LIDAR_COMPANION"/licenses/*.txt \
        "$LICENSE_DIR/"
fi

# Wake word detector and its "Hey Jarvis" model: mk-wakeword.sh fetches the
# model and the sources of TensorFlow Lite Micro, pinned, and builds
# lidar-wakeword against the sysroot like the tools above. The licence texts
# go with the binary (Apache-2.0 and BSD-3-Clause parts) and the model.
bash /work/tools/mk-wakeword.sh "$T/wakeword" "$SYSROOT"
install -m755 "$T/wakeword/lidar-wakeword" "$T/initramfs/usr/bin/lidar-wakeword"
install -D -m644 -t "$T/initramfs/usr/share/lidar/wakeword" \
	"$T/wakeword/hey_jarvis.tflite" "$T/wakeword/hey_jarvis.json"
install -D -m644 -t "$T/initramfs/usr/share/licenses/lidar-wakeword" "$T"/wakeword/licenses/*
# Voice assistant core: grammar, timers, alarms, answers; its language files
bash /work/tools/lidar-assistant/build.sh "$T/assistant" "$SYSROOT"
install -m755 "$T/assistant/lidar-assistant" "$T/initramfs/usr/bin/lidar-assistant"
install -D -m644 -t "$T/initramfs/usr/share/lidar/assistant" /work/tools/lidar-assistant/lang/*.txt
# Claude for what the grammar does not understand (lidar-assistant -c)
bash /work/tools/lidar-claude/build.sh "$T/claude" "$SYSROOT"
install -m755 "$T/claude/lidar-claude" "$T/initramfs/usr/bin/lidar-claude"
# Speech recognition: lidar-stt on sherpa-onnx (fetched pinned, built against
# the sysroot's onnxruntime, which the image has as a package); lidar-tee
# gives it a copy of lidar-voice's audio. The licence texts of sherpa-onnx
# and of what it compiles in go with the library.
bash /work/tools/lidar-stt/build.sh "$T/stt" "$SYSROOT"
install -m755 "$T/stt/lidar-stt" "$T/stt/lidar-tee" "$T/initramfs/usr/bin/"
install -m755 "$T/stt/libsherpa-onnx-c-api.so" "$T/initramfs/usr/lib/libsherpa-onnx-c-api.so"
install -D -m644 -t "$T/initramfs/usr/share/licenses/sherpa-onnx" "$T"/stt/licenses/*
# The assistant's voice: lidar-tts (Piper voices on sherpa-onnx; phonemes
# from espeak-ng, fetched pinned and linked in) and lidar-say, which queues
# an answer for it. espeak-ng's data for English and German (about 1 MB)
# and its licence texts go beside it.
bash /work/tools/lidar-tts/build.sh "$T/tts" "$SYSROOT"
install -m755 "$T/tts/lidar-tts" "$T/tts/lidar-say" "$T/initramfs/usr/bin/"
cp -r "$T/tts/espeak-ng-data" "$T/initramfs/usr/share/espeak-ng-data"
install -D -m644 -t "$T/initramfs/usr/share/licenses/espeak-ng" "$T"/tts/licenses/*
# AirPlay receiver (airplay feature): Shairport Sync for AirPlay 2 and NQPTP,
# fetched pinned and built against the sysroot with a reduced FFmpeg linked
# in; lidar-airplay runs them with avahi-daemon. The licence texts of the
# three go beside them.
bash /work/tools/lidar-airplay/build.sh "$T/airplay" "$SYSROOT"
install -m755 "$T/airplay/shairport-sync" "$T/airplay/nqptp" "$T/initramfs/usr/bin/"
install -D -m644 -t "$T/initramfs/usr/share/licenses/airplay" "$T"/airplay/licenses/*
# Shairport Sync's D-Bus interface: its own user owns the name, root
# (lidar-volume, lidar-bluetooth) controls the sender through it
install -d "$T/initramfs/usr/share/dbus-1/system.d"
cat > "$T/initramfs/usr/share/dbus-1/system.d/shairport-sync.conf" <<'EOF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="shairport">
    <allow own="org.gnome.ShairportSync"/>
  </policy>
  <policy user="root">
    <allow send_destination="org.gnome.ShairportSync"/>
  </policy>
</busconfig>
EOF
install -D -m644 /work/tools/webui/index.html "$T/initramfs/usr/share/lidar/www/index.html"
install -D -m755 /work/tools/webui/api.cgi "$T/initramfs/usr/share/lidar/www/cgi-bin/api"
install -m755 /work/tools/lidar-radio.sh "$T/initramfs/usr/bin/lidar-radio"
install -m755 /work/tools/lidar-bluetooth.sh "$T/initramfs/usr/bin/lidar-bluetooth"
install -m755 /work/tools/lidar-regdump.sh "$T/initramfs/usr/bin/lidar-regdump"
install -m755 /work/tools/lidar-bootanim.sh "$T/initramfs/usr/bin/lidar-bootanim"
install -m755 /work/tools/lidar-feature.sh "$T/initramfs/usr/bin/lidar-feature"
install -m755 /work/tools/lidar-volume.sh "$T/initramfs/usr/bin/lidar-volume"
install -m755 /work/tools/lidar-ring.sh "$T/initramfs/usr/bin/lidar-ring"
install -m755 /work/tools/lidar-efr32.sh "$T/initramfs/usr/bin/lidar-efr32"
install -m755 /work/tools/lidar-wifi.sh "$T/initramfs/usr/bin/lidar-wifi"
install -m755 /work/tools/lidar-fireos.sh "$T/initramfs/usr/bin/lidar-fireos"
install -m755 /work/tools/lidar-time.sh "$T/initramfs/usr/bin/lidar-time"
install -m755 /work/tools/lidar-models.sh "$T/initramfs/usr/bin/lidar-models"
install -m755 /work/tools/lidar-wake.sh "$T/initramfs/usr/bin/lidar-wake"

# Home Assistant and Sendspin native service launchers
install -m755 /work/tools/lidar-ha-service.sh "$T/initramfs/usr/bin/lidar-ha-service"
install -m755 /work/tools/lidar-ha-play.sh "$T/initramfs/usr/bin/lidar-ha-play"
install -m755 /work/tools/lidar-sendspin-service.sh "$T/initramfs/usr/bin/lidar-sendspin-service"

install -m755 /work/tools/lidar-airplay.sh "$T/initramfs/usr/bin/lidar-airplay"
install -m755 /work/tools/lidar-data.sh "$T/initramfs/usr/bin/lidar-data"

# Optional, physically provisioned SSH administration
install -m755 /work/tools/lidar-ssh.sh "$T/initramfs/usr/bin/lidar-ssh"
install -m755 /work/tools/lidar-sshd.sh "$T/initramfs/usr/bin/lidar-sshd"
install -m755 /work/tools/lidar-update.sh "$T/initramfs/usr/bin/lidar-update"
install -m755 /work/tools/lidar-webadmin.sh "$T/initramfs/usr/bin/lidar-webadmin"
# Thread border router: ot-br-posix, pinned, built for musl against the
# sysroot like the tools above. Its sources (with submodules) are cached in
# /src. The vendor and product name end up in the border agent's mDNS
# record; -Wno-error=sign-compare because musl's CMSG_NXTHDR trips clang's
# -Wsign-compare. No ingress firewall: the default one drives the ipset and
# ip6tables tools with rules from ot-br-posix's setup scripts, none of which
# this system has (OTBR_NFTABLES would be the in-process alternative).
#
# The radio is shared with Zigbee (multiprotocol RCP), so otbr-agent does
# not own the UART: cpcd does, and otbr-agent reaches the RCP through
# libcpc with the Gecko SDK's CPC Spinel interface, plugged in as
# OpenThread's vendor bus. Radio URL: spinel+cpc://cpcd_0?iid=2&iid-list=0
# (OT_MULTIPAN_RCP is what makes the URL parser take iid and iid-list).
# cpc-daemon is built as a subdirectory of the same CMake build, without
# link encryption, which drops its mbedtls dependency: cpcd itself and
# libcpc.so.3, which otbr-agent needs at run time. Both keep cpc-daemon's
# default socket folder, /dev/shm, which has to exist before cpcd starts.
# cpc-daemon is under Silicon Labs' MSLA, like zigbeed and the RCP below:
# this image is for your own use, not for passing on. Releases are built
# with LIDAR_NO_SILABS=1, without any of it: no Zigbee, no Thread.
if [ -z "${LIDAR_NO_SILABS:-}" ]; then
CPCD_TAG=v4.4.6
CPCD_COMMIT=5e10b3e45ace73058327425a3fbedf06b4bcccbb
CPCD=/src/cpc-daemon
if [ "$(cat $CPCD/.complete 2>/dev/null)" != $CPCD_COMMIT ]; then
	rm -rf $CPCD
	git -c advice.detachedHead=false clone -q --depth 1 --branch $CPCD_TAG https://github.com/SiliconLabs/cpc-daemon.git $CPCD
	[ "$(git -C $CPCD rev-parse HEAD)" = $CPCD_COMMIT ] ||
		{ echo "cpc-daemon $CPCD_TAG is no longer $CPCD_COMMIT" >&2; exit 1; }
	echo $CPCD_COMMIT > $CPCD/.complete
fi
# Only the POSIX host glue of the Gecko SDK (v4.4.3, the release the RCP
# firmware is built from): a sparse, blobless checkout of that directory.
GSDK_COMMIT=d95099f4c05b3c40cece93d8a261dd471e642086
GSDK=/src/gecko_sdk
GSDK_POSIX=protocol/openthread/platform-abstraction/posix
if [ "$(cat $GSDK/.complete 2>/dev/null)" != $GSDK_COMMIT ]; then
	rm -rf $GSDK
	git init -q $GSDK
	git -C $GSDK remote add origin https://github.com/SiliconLabs/gecko_sdk.git
	git -C $GSDK sparse-checkout set --no-cone /$GSDK_POSIX/
	git -C $GSDK fetch -q --depth 1 --filter=blob:none origin $GSDK_COMMIT
	git -C $GSDK -c advice.detachedHead=false checkout -q FETCH_HEAD
	echo $GSDK_COMMIT > $GSDK/.complete
fi
OTBR_TAG=v2026.11.0
OTBR_COMMIT=76fb21d666a41050b43f8eaabc30e71d9d75d9fd
OTBR=/src/ot-br-posix
if [ "$(cat $OTBR/.complete 2>/dev/null)" != $OTBR_COMMIT ]; then
	rm -rf $OTBR
	git clone -q --depth 1 --branch $OTBR_TAG https://github.com/openthread/ot-br-posix.git $OTBR
	[ "$(git -C $OTBR rev-parse HEAD)" = $OTBR_COMMIT ] ||
		{ echo "ot-br-posix $OTBR_TAG is no longer $OTBR_COMMIT" >&2; exit 1; }
	git -C $OTBR submodule update -q --init --recursive --depth 1
	echo $OTBR_COMMIT > $OTBR/.complete
fi
# kept between runs, so ninja only rebuilds what changed
OB=/src/build/otbr-$OTBR_COMMIT-${SYSROOT##*/}
mkdir -p "$OB"
# cpc_interface.cpp was written for a 2024 OpenThread. What this one needs
# changed, applied to a copy in the build directory:
#  - US_PER_S is now OT_US_PER_S;
#  - BigEndian::ReadUint16() left the Encoding namespace, and its header is
#    no longer pulled in by the other includes;
#  - OT_ASSERT() is not declared without common/debug.hpp and compiles to
#    nothing in this build, which leaves a set-but-unused variable (an error
#    here) and failed endpoint options unnoticed: exit on them instead.
# The copy is only replaced when it changes, to keep the build incremental.
mkdir -p "$OB/cpc-vendor"
sed -e 's/\bUS_PER_S\b/OT_US_PER_S/g' \
	-e 's/Encoding::BigEndian::/BigEndian::/' \
	-e 's|^#include "common/code_utils.hpp"|&\n#include "common/encoding.hpp"|' \
	-e 's/OT_ASSERT(\(.*\));/VerifyOrDie(\1, OT_EXIT_FAILURE);/' \
	$GSDK/$GSDK_POSIX/cpc_interface.cpp > "$T/cpc_interface.cpp"
[ "$(grep -c -e OT_US_PER_S -e ' BigEndian::' -e common/encoding.hpp -e 'VerifyOrDie(.*OT_EXIT_FAILURE' \
	"$T/cpc_interface.cpp")" = 8 ] || { echo "cpc_interface.cpp: the OpenThread port no longer applies" >&2; exit 1; }
for f in "$T/cpc_interface.cpp" $GSDK/$GSDK_POSIX/cpc_interface.hpp $GSDK/$GSDK_POSIX/posix_vendor_rcp.cmake; do
	cmp -s "$f" "$OB/cpc-vendor/${f##*/}" || cp "$f" "$OB/cpc-vendor/"
done
[ -f "$OB/toolchain.cmake" ] || cat > "$OB/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_SYSROOT $SYSROOT)
set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_C_COMPILER_TARGET aarch64-alpine-linux-musl)
set(CMAKE_CXX_COMPILER_TARGET aarch64-alpine-linux-musl)
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld -s")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
# The toolchain file predates the shared libcpc, hence the linker flags
# here. -Wno-error=cpp: cpc-daemon includes <sys/errno.h>, a #warning in
# musl, and inherits OpenThread's -Werror. The vendor bus's URL scheme is a
# plain define without a CMake option. ot-ctl goes without readline: its
# probe finds any libedit the sysroot happens to carry (no headers) and
# caches it, so both the choice and the cached library are set here.
cmake -S $OTBR -B "$OB" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$OB/toolchain.cmake" \
	-DCMAKE_BUILD_TYPE=MinSizeRel "-DCMAKE_C_FLAGS=-Wno-error=sign-compare -Wno-error=cpp" \
	'-DCMAKE_CXX_FLAGS=-Wno-error=sign-compare -DOPENTHREAD_POSIX_CONFIG_SPINEL_VENDOR_INTERFACE_URL_PROTOCOL_NAME=\"spinel+cpc\"' \
	"-DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld -s" -DBUILD_TESTING=OFF \
	-DOTBR_VENDOR_NAME=lidar-mainline "-DOTBR_PRODUCT_NAME=Thread Border Router" \
	-DOTBR_REST=ON -DOTBR_NAT64=OFF -DOTBR_NOTIFY_UPSTART=OFF -DOT_FIREWALL=OFF \
	-DOT_MULTIPAN_RCP=ON -DOT_POSIX_RCP_VENDOR_BUS=ON -DOT_READLINE=OFF -DREADLINE=READLINE-NOTFOUND \
	-DOT_POSIX_CONFIG_RCP_VENDOR_INTERFACE="$OB/cpc-vendor/cpc_interface.cpp" \
	-DOT_POSIX_CONFIG_RCP_VENDOR_DEPS_PACKAGE="$OB/cpc-vendor/posix_vendor_rcp.cmake" \
	-DCPCD_SOURCE_DIR=$CPCD -DENABLE_ENCRYPTION=OFF -DCPCD_CONFIG_FILE_PATH=/etc/cpcd.conf > "$T/otbr.log" 2>&1 &&
	cmake --build "$OB" --target all cpcd >> "$T/otbr.log" 2>&1 || { tail -n 40 "$T/otbr.log" >&2; exit 1; }
install -m755 "$OB/src/agent/otbr-agent" "$T/initramfs/usr/bin/otbr-agent"
install -m755 "$OB/third_party/openthread/repo/src/posix/ot-ctl" "$T/initramfs/usr/bin/ot-ctl"
# posix_vendor_rcp.cmake adds cpc-daemon as subdirectory "build"
CB="$OB/third_party/openthread/repo/src/posix/platform/build"
install -m755 "$CB/cpcd" "$T/initramfs/usr/bin/cpcd"
install -m755 "$CB/libcpc.so.3" "$T/initramfs/usr/lib/libcpc.so.3"
# cpcd's configuration; what is not set here keeps cpc-daemon's default.
# The radio's UART has no RTS/CTS and the link is not encrypted.
cat > "$T/initramfs/etc/cpcd.conf" <<'EOF'
instance_name: cpcd_0
bus_type: UART
uart_device_file: /dev/ttyS2
uart_device_baud: 115200
uart_hardflow: false
disable_encryption: true
stdout_trace: false
EOF
# The multiprotocol RCP image comes from efr32/build.sh and zigbeed, the
# Zigbee host stack, from efr32/zigbeed.sh (their own container)
RCP=/work/out/efr32/lidar-mp-rcp.gbl
if [ -f $RCP ]; then
	install -D -m644 $RCP "$T/initramfs/usr/share/lidar/efr32/lidar-mp-rcp.gbl"
else
	echo "warning: $RCP missing (build it with efr32/build.sh): the radio cannot be flashed" >&2
fi
ZIGBEED=/work/out/zigbeed/zigbeed
if [ -f $ZIGBEED ]; then
	install -m755 $ZIGBEED "$T/initramfs/usr/bin/zigbeed"
else
	echo "warning: $ZIGBEED missing (build it with efr32/zigbeed.sh): no Zigbee" >&2
fi
else
	echo "LIDAR_NO_SILABS: no cpcd, otbr-agent, zigbeed or RCP image in this image" >&2
fi
# Feedback sounds in the speaker's native format (48 kHz, 16 bit stereo).
# - volume-tone (lidar-volume): 90 ms at 520 Hz, -10 dBFS, 20 ms
#   raised-cosine fades
# - bt-* (lidar-bluetooth): bell notes, a fundamental with three fading
#   overtones, 4 ms attack and an exponential decay; notes (Hz, start s)
#   may overlap. bt-pairing: two short A5, repeated in pairing mode;
#   bt-paired: C6 E6 G6 C7 rising; bt-timeout: G5 C5 falling
mkdir -p "$T/initramfs/usr/share/lidar"
python3 - "$T/initramfs/usr/share/lidar" <<'EOF'
import math, struct, sys, wave
fs = 48000
def save(name, x):
    with wave.open(f"{sys.argv[1]}/{name}.wav", "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(fs)
        w.writeframes(b"".join(struct.pack("<hh", s, s) for s in (int(v * 32767) for v in x)))
def tone(f, ms, db, fade_ms):
    a, n, fade = 10 ** (db / 20), fs * ms // 1000, fs * fade_ms // 1000
    return [a * (0.5 - 0.5 * math.cos(math.pi * min(1.0, i / fade, (n - 1 - i) / fade)))
            * math.sin(2 * math.pi * f * i / fs) for i in range(n)]
def bell(notes, tau, length, db):
    n, out = int(length * fs), [0.0] * int(length * fs)
    for f, start in notes:
        s = int(start * fs)
        for i in range(n - s):
            t = i / fs
            env = min(t / 0.004, 1.0) * math.exp(-t / tau)
            out[s + i] += env * sum(a * math.exp(-t * (k - 1) * 3) * math.sin(2 * math.pi * f * k * t)
                                    for k, a in ((1, 1.0), (2, 0.45), (3, 0.2), (4.2, 0.08)))
    fade = fs // 50
    for i in range(fade):
        out[n - fade + i] *= 1 - i / fade
    g = 10 ** (db / 20) / max(abs(v) for v in out)
    return [v * g for v in out]
save("volume-tone", tone(520, 90, -10, 20))
save("bt-pairing", bell([(880, 0), (880, 0.16)], 0.09, 0.6, -10))
save("bt-paired", bell([(1047, 0), (1319, 0.1), (1568, 0.2), (2093, 0.3)], 0.3, 1.3, -4))
save("bt-timeout", bell([(784, 0), (523, 0.22)], 0.25, 1.0, -8))
EOF

# The card's UCM profile (alsa-ucm-conf layout)
U="$T/initramfs/usr/share/alsa/ucm2"
install -D -m644 -t "$U/MediaTek/amazon-lidar" /work/ucm2/MediaTek/amazon-lidar/*.conf
mkdir -p "$U/conf.d/amazon-lidar"
ln -sf ../../MediaTek/amazon-lidar/amazon-lidar.conf "$U/conf.d/amazon-lidar/amazon-lidar.conf"

# Named ALSA devices: the speaker, the microphones, the speaker reference and
# the line input.
cat > "$T/initramfs/etc/asound.conf" <<'EOF'
# The speaker goes through dmix so lidar-volume's silent keep-alive stream,
# its feedback tone and every player can share it. Its shared memory is
# open to the audio group: shairport-sync (AirPlay) runs as a user of it,
# everything else as root.
pcm.lidar_dmix {
	type dmix
	ipc_key 2468
	ipc_perm 0660
	ipc_gid audio
	slave {
		pcm "hw:amazonlidar,0"
		format S16_LE
		rate 48000
		channels 2
		period_size 1024
		buffer_size 8192
	}
}
pcm.lidar_speaker {
	type plug
	slave.pcm "lidar_dmix"
}
# The microphones and the speaker reference, shared (dsnoop): lidar-voice
# and the sound display listen at the same time. Fixed at 48 kHz; whoever
# needs less decimates itself (lidar-voice: 16 kHz).
pcm.lidar_mic8 {
	type dsnoop
	ipc_key 7341
	ipc_perm 0600
	slave { pcm "hw:amazonlidar,1" channels 8 rate 48000 format S32_LE period_size 480 buffer_size 3840 }
}
pcm.lidar_ref {
	type dsnoop
	ipc_key 7342
	ipc_perm 0600
	slave { pcm "hw:amazonlidar,2" channels 2 rate 48000 format S16_LE period_size 480 buffer_size 3840 }
}
# The 3.5 mm jack as line input (while the output route is Speaker). It shares
# the codec's I2S bus with the speaker and so its sample width: S16_LE on the
# plain speaker path, S32_LE with the speaker tuning (asound-dsp.conf).
pcm.lidar_linein {
	type dsnoop
	ipc_key 7343
	ipc_perm 0600
	slave { pcm "hw:amazonlidar,3" channels 2 rate 48000 format S16_LE period_size 480 buffer_size 3840 }
}
EOF

# With the speaker tuning (dsp feature) the mix goes into snd-aloop instead,
# for lidar-dsp to process. The loopback is clocked by the codec's period
# ticks, so dmix uses lidar-dsp's period (384 frames); the buffer stays
# about as long as above.
sed -e 's|pcm "hw:amazonlidar,0"|pcm "hw:Loopback,0,0"|' \
    -e 's|period_size 1024|period_size 384|' \
    -e 's|buffer_size 8192|buffer_size 7680|' \
    -e '/hw:amazonlidar,3/s|format S16_LE|format S32_LE|' \
	"$T/initramfs/etc/asound.conf" > "$T/initramfs/usr/share/lidar/asound-dsp.conf"
grep -q 'hw:Loopback,0,0' "$T/initramfs/usr/share/lidar/asound-dsp.conf"
grep -q 'period_size 384' "$T/initramfs/usr/share/lidar/asound-dsp.conf"
grep -q 'buffer_size 7680' "$T/initramfs/usr/share/lidar/asound-dsp.conf"
grep -q 'amazonlidar,3.*S32_LE' "$T/initramfs/usr/share/lidar/asound-dsp.conf"

# Login shells on the debug UART and the USB serial gadget, respawned by
# BusyBox init, which also makes each tty the shell's controlling terminal.
cat > "$T/initramfs/etc/inittab" <<'EOF'
ttyS0::respawn:-/bin/sh
::ctrlaltdel:/sbin/reboot
::shutdown:/bin/umount -a -r
EOF

cat > "$T/initramfs/init" <<'EOF'
#!/bin/sh
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mkdir -p /dev/pts /sys/kernel/config && mount -t devpts devpts /dev/pts
mount -t configfs configfs /sys/kernel/config 2>/dev/null
mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
# Previous boot's console/oops log, if it was a warm reboot
mount -t pstore pstore /sys/fs/pstore 2>/dev/null
echo "lidar $(cat /etc/lidar-release): $(uname -r)"
# No udev: name the GPT partitions ourselves (fw_env.config uses misc, the
# service config lives on the booted slot), so this comes first.
mkdir -p /dev/disk/by-partlabel /run /media/system
# The slot that booted: U-Boot puts it on the command line through the
# extlinux append line. Its filesystem holds /etc/lidar.conf (service
# switches); it stays mounted read-only and lidar-feature remounts it only
# to write.
slot=$(sed -n 's/.*\(^\| \)lidar\.slot=\([ab]\)\( .*\)\?$/\2/p' /proc/cmdline)
for i in $(seq 1 25); do
	for u in /sys/class/block/*/uevent; do
		n=$(sed -n 's/^PARTNAME=//p' "$u")
		[ -n "$n" ] && ln -sf "/dev/$(basename "$(dirname "$u")")" "/dev/disk/by-partlabel/$n"
	done
	[ -b /dev/disk/by-partlabel/misc ] && [ -b /dev/disk/by-partlabel/system_a ] &&
		[ -b "/dev/disk/by-partlabel/system_${slot:-a}" ] && break
	sleep 0.2
done
if [ -z "$slot" ] || ! mount -o ro -t ext4 "/dev/disk/by-partlabel/system_$slot" /media/system; then
	echo "lidar: booted slot not mounted (lidar.slot='$slot'): no /etc/lidar.conf, defaults apply" > /dev/kmsg
fi
# Settings and data: on the data partition if there is one, on the slot
# otherwise; /etc/lidar.conf points at the settings from here on
lidar-data boot

# System network identity. Applied only at boot, so the kernel, DHCP
# client and mDNS services all start with the same hostname.
host=$(lidar-feature get system hostname)
host=${host:-lidar}

if hostname "$host"; then
	printf '%s\n' "$host" > /etc/hostname
	printf '127.0.0.1\tlocalhost localhost.localdomain %s\n::1\tlocalhost localhost.localdomain\n' \
		"$host" > /etc/hosts
	printf 'lidar: hostname set to %s\n' "$host" > /dev/kmsg
else
	echo "lidar: cannot set system hostname" > /dev/kmsg
fi

# Persistent, user-editable system messages. Never execute their contents.
# Keep the directory, not individual files, so sysadmins may edit them.
# Boilerplate suggestion
if lidar-feature keep /var/lib/lidar-system; then
	system_dir=/var/lib/lidar-system

	if [ ! -e "$system_dir/motd" ]; then
		printf '%s\n' \
			'Welcome to Mainline Lidar.' \
			'Amazon Echo Plus (2nd gen) running Alpine Linux.' \
			'' \
			'Configuration: lidar-feature' \
			'Web administration: lidar-webadmin start' \
			'Requires SSH forwarding of TCP port 8085.' \
			'Open http://127.0.0.1:8085/ in your browser.' \
			'Stop administration: lidar-webadmin stop' \
			'Firmware updates: lidar-update' \
			'Edit this message: /etc/motd' \
			> "$system_dir/motd"
	fi

	if [ ! -e "$system_dir/banner" ]; then
		printf '%s\n' \
			'LIDAR - Amazon Echo Plus Gen2' \
			'Mainline Linux' \
			> "$system_dir/banner"
	fi

	ln -sfn "$system_dir/motd" /etc/motd
	ln -sfn "$system_dir/banner" /etc/lidar-banner

	if [ -r /etc/lidar-banner ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			printf '<6>lidar: %s\n' "$line" > /dev/kmsg
		done < /etc/lidar-banner
	fi
else
	echo "lidar: cannot initialise persistent system messages" > /dev/kmsg
fi


# SSH is disabled until provisioned through the USB serial console.
# The supervisor recreates the persistent bind mount and starts Dropbear
# only when explicitly enabled and an authorised key exists.
echo '::respawn:/usr/bin/lidar-sshd' >> /etc/inittab
# The settings as this boot started with them: "lidar-feature pending" tells
# a change from a change undone (holds the secrets too: root only)
(umask 077; cp /etc/lidar.conf /run/lidar.conf.boot 2>/dev/null || : > /run/lidar.conf.boot)
# Light-ring animation until the last boot job touches /run/boot-done
if lidar-feature enabled bootanim; then
	lidar-bootanim /run/boot-done &
fi
# Forgotten login of the web interface: Volume up and Volume down, held
# together for 10 s starting within the first 30 s from here, remove it
# (webui auth, auth_hash, auth_kind) and end every session. Not the
# microphone button: it toggles the hardware mute latch on every press.
# Both are keys of gpio-keys (KEY_VOLUMEUP, KEY_VOLUMEDOWN), asked twice a
# second: 20 times pressed in a row. Three green flashes of the ring confirm
# it once the boot animation is over; "pair off" then has lidar-ring draw
# its own state again.
(
	ev=$(awk '/^N: Name="gpio-keys"/ { k = 1 } k && /^H: / {
		for (i = 1; i <= NF; i++) if ($i ~ /^event/) print $i; exit }' /proc/bus/input/devices)
	[ -n "$ev" ] || exit 0
	n=0 held=0
	while [ $held -lt 20 ]; do
		[ $n -lt 60 ] || [ $held -gt 0 ] || exit 0
		evtest --query /dev/input/$ev EV_KEY KEY_VOLUMEUP 2>/dev/null
		if [ $? = 10 ] && { evtest --query /dev/input/$ev EV_KEY KEY_VOLUMEDOWN 2>/dev/null; [ $? = 10 ]; }; then
			held=$((held + 1))
		else
			held=0
		fi
		n=$((n + 1))
		sleep 0.5
	done
	lidar-feature unset webui auth >/dev/null && lidar-feature unset webui auth_hash >/dev/null &&
		lidar-feature unset webui auth_kind >/dev/null || {
		echo "lidar: buttons held to remove the web interface login, but lidar.conf cannot be written" > /dev/kmsg
		exit 0
	}
	rm -rf /run/lidar-webauth
	echo "lidar: web interface login removed (both volume buttons held 10 s)" > /dev/kmsg
	[ -e /sys/class/leds/ring1:green/brightness ] || exit 0
	while [ ! -e /run/boot-done ] || pidof lidar-bootanim >/dev/null; do sleep 0.5; done
	sleep 1		# lidar-ring draws the ring once right after the boot animation
	ring() { for l in /sys/class/leds/ring*:"$1"/brightness; do echo "$2" > "$l"; done; }
	: > /run/lidar-ring.busy
	ring red 0; ring blue 0
	for i in 1 2 3; do
		ring green 120; sleep 0.3
		ring green 0; sleep 0.3
	done
	rm -f /run/lidar-ring.busy
	[ ! -p /run/lidar-ring.fifo ] || echo "pair off" 1<> /run/lidar-ring.fifo
) &
# no udev here: load the sound stack by hand (codecs before the card)
for m in snd-soc-mt8516-afe snd-soc-tlv320adc3xxx snd-soc-tlv320aic32x4-i2c mt8516-amazon-lidar; do
	modprobe $m
done
# Base audio setup from the card's UCM profile (ucm2/, BootSequence): the
# verified microphone routing (PGA +35 dB), output driver gains as on
# Amazon's firmware, speaker volume -40 dB.
alsaucm -c hw:amazonlidar set _boot ''
# Output (speaker or jack) and the speaker channel (lidar-feature settings
# speaker), on the card's controls
lidar-feature apply 2>/dev/kmsg
# Speaker tuning (dsp): decided once, here, before any sound client starts.
# Amazon's tuning for this speaker comes from the owner's Fire OS, or the
# copy lidar keeps of it (lidar-fireos); without it, or without snd-aloop,
# the speaker stays on the direct path. lidar-dsp takes the volume from
# lidar-volume, so it needs the volume service.
if lidar-feature enabled dsp && ! lidar-feature enabled volume; then
	echo "lidar: speaker tuning needs the volume service, speaker untuned" > /dev/kmsg
elif lidar-feature enabled dsp; then
	d=/run/lidar-dsp
	lidar-fireos stage dsp $d
	if lidar-dsp -c $d -k 2>/dev/kmsg &&
	   modprobe snd-aloop pcm_substreams=1 timer_source=amazonlidar.0.0; then
		cp /usr/share/lidar/asound-dsp.conf /etc/asound.conf
		touch $d/active
		echo '::respawn:/usr/bin/lidar-dsp' >> /etc/inittab
	else
		echo "lidar: no speaker tuning, speaker untuned" > /dev/kmsg
	fi
fi
# Bluetooth output must never fall back to the physical speaker.
# Protect lidar_dmix itself: Sendspin and the volume keep-alive may
# open it directly, bypassing the lidar_speaker plug PCM.
#
# Prefer clocked, silent loopback playback over an unpaced null PCM.
# If loopback is unavailable, deliberately make playback fail.
# Microphone, reference and line-input PCMs remain unchanged.
if [ "$(lidar-feature get speaker output)" = bluetooth ] &&
   [ ! -e /run/lidar-dsp/active ]; then
	if modprobe snd-aloop pcm_substreams=1 &&
	   [ -d /proc/asound/Loopback/pcm0p ]; then
		silent_pcm='hw:Loopback,0,0'
	else
		silent_pcm='hw:LidarBlocked,0'
	fi

	if awk -v pcm="$silent_pcm" '
		/^pcm\.lidar_dmix \{$/ {
			inside = 1
			blocks++
		}
		inside && /pcm "hw:amazonlidar,0"/ {
			sub(/hw:amazonlidar,0/, pcm)
			replaced++
		}
		{ print }
		inside && /^}$/ { inside = 0 }
		END {
			if (blocks != 1 || replaced != 1 || inside)
				exit 1
		}
	' /etc/asound.conf > /etc/asound.conf.new &&
	   mv /etc/asound.conf.new /etc/asound.conf; then
		echo "lidar: Bluetooth output unavailable, playback suppressed ($silent_pcm)" > /dev/kmsg
	else
		# Never retain a configuration routing named playback
		# devices to the physical speaker if suppression fails.
		rm -f /etc/asound.conf.new
		echo "lidar: cannot configure silent playback, disabling named audio PCMs" > /dev/kmsg
		rm -f /etc/asound.conf || exit 1
	fi
fi

# The sound devices (the codec's and the loopback's, all there now) for the
# audio group too, which shairport-sync's user is in
[ ! -d /dev/snd ] || { chgrp -R audio /dev/snd && chmod g+rw /dev/snd/*; }
# USB gadget on the pogo-pin port: serial shell + NCM network (169.254.7.2)
g=/sys/kernel/config/usb_gadget/lidar
if [ -d /sys/kernel/config/usb_gadget ] && [ -n "$(ls /sys/class/udc 2>/dev/null)" ]; then
	mkdir -p $g/strings/0x409 $g/configs/c.1 $g/functions/acm.usb0 $g/functions/ncm.usb0
	echo 0x1d6b > $g/idVendor; echo 0x0104 > $g/idProduct
	echo lidar-mainline > $g/strings/0x409/manufacturer
	echo "Echo Plus 2 (lidar) test" > $g/strings/0x409/product
	ln -s $g/functions/acm.usb0 $g/configs/c.1/
	ln -s $g/functions/ncm.usb0 $g/configs/c.1/
	ls /sys/class/udc | head -n1 > $g/UDC
	ip link set lo up
	ip addr add 169.254.7.2/16 dev usb0 && ip link set usb0 up
	# The USB serial console exists now: let init run a shell on it too
	echo 'ttyGS0::respawn:-/bin/sh' >> /etc/inittab
	# Optional recovery shell, physically connected USB network only.
	# Never expose unauthenticated Telnet over Wi-Fi.
	if lidar-feature enabled telnet; then
		echo '::respawn:/usr/bin/lidar-listen usb0 23 busybox-extras telnetd -i -l /bin/sh' \
			>> /etc/inittab
	fi
fi
# The clock (no RTC on this board): the last saved time now, NTP once the
# network is up
lidar-time restore
echo '::respawn:/usr/bin/lidar-time daemon' >> /etc/inittab
# System volume and LED ring: init owns the daemons and restarts them
if lidar-feature enabled volume; then
	lidar-feature keep /var/lib/lidar-volume >/dev/null 2>&1 ||
		echo "lidar: volume state will not persist across reboots" > /dev/kmsg
	echo '::respawn:/usr/bin/lidar-volume daemon' >> /etc/inittab
fi
if lidar-feature enabled ring && [ -e /sys/class/leds/ring1:red/brightness ]; then
	echo '::respawn:/usr/bin/lidar-ring daemon' >> /etc/inittab
fi
# Sound display on the ring: after the boot animation, as lidar-ring; it
# keeps off the ring while lidar-ring shows something
if lidar-feature enabled visualizer && [ -e /sys/class/leds/ring1:red/brightness ]; then
	# the style is read at every start: a change restarts lidar-viz (lidar-feature)
	echo '::respawn:/bin/sh -c '\''while [ ! -e /run/boot-done ] || pidof lidar-bootanim >/dev/null; do sleep 0.5; done; exec /usr/bin/lidar-viz -s $(lidar-feature get visualizer style)'\''' \
		>> /etc/inittab
fi
# Line input on the speaker: once the boot is done, when the speaker path
# (tuned or plain) and with it lidar_linein's sample width are settled.
# The mode is read at every start: a change restarts lidar-aux (lidar-feature)
if lidar-feature enabled aux; then
	echo '::respawn:/bin/sh -c '\''while [ ! -e /run/boot-done ]; do sleep 0.5; done; exec /usr/bin/lidar-aux -m $(lidar-feature get aux mode)'\''' \
		>> /etc/inittab
fi
# Wake word: lidar-voice into lidar-wakeword, once the boot is done (the
# microphones and the speaker reference are shared, dsnoop)
if lidar-feature enabled voice; then
	echo "::respawn:/bin/sh -c 'while [ ! -e /run/boot-done ]; do sleep 0.5; done; exec /usr/bin/lidar-wake daemon'" \
		>> /etc/inittab
fi
# Voice assistant: alarms and speech models are kept on the booted slot (too
# large for RAM); local time from voice timezone (a checked POSIX TZ string)
lidar-feature keep /var/lib/lidar-models >/dev/null 2>&1 ||
	echo "lidar: /var/lib/lidar-models not kept: no speech models" > /dev/kmsg
if lidar-feature enabled voice &&
   lidar-feature enabled homeassistant &&
   [ -x /usr/bin/lidar-ha ]; then
	echo '::respawn:/usr/bin/lidar-ha-service' >> /etc/inittab
elif lidar-feature enabled voice &&
     lidar-feature enabled assistant; then
	lidar-feature keep /var/lib/lidar-assistant >/dev/null 2>&1 ||
		echo "lidar: /var/lib/lidar-assistant not kept: alarms are lost at reboot" > /dev/kmsg
	# its voice (lidar-tts, see Speech output) once the boot is done; the
	# assistant and Claude hand it the answers through lidar-say
	echo "::respawn:/bin/sh -c 'while [ ! -e /run/boot-done ]; do sleep 0.5; done; exec /usr/bin/lidar-tts'" \
		>> /etc/inittab
	echo '::respawn:/bin/sh -c '\''export TZ=$(lidar-feature get voice timezone); exec /usr/bin/lidar-assistant -l $(lidar-feature get voice language) -m $(lidar-feature get voice ring_volume) -y /usr/bin/lidar-say -c /usr/bin/lidar-claude >/dev/null'\''' \
		>> /etc/inittab
fi
# The EFR32 radio serves Zigbee and Thread at once (multi-PAN RCP): cpcd
# multiplexes it, zigbee runs zigbeed and its TCP bridge, thread runs
# otbr-agent; either or both.
if lidar-feature enabled zigbee || lidar-feature enabled thread; then
	echo '::respawn:/usr/bin/lidar-radio cpcd' >> /etc/inittab
fi
if lidar-feature enabled zigbee; then
	echo '::respawn:/usr/bin/lidar-radio zigbee' >> /etc/inittab
fi
if lidar-feature enabled thread; then
	echo '::respawn:/usr/bin/lidar-radio thread' >> /etc/inittab
	# usb: otbr-agent's REST API sits on a unix socket, and only
	# connections arriving on usb0 reach it (SO_BINDTODEVICE, as telnet)
	if [ "$(lidar-feature get thread listen)" != any ] && [ -e /sys/class/net/usb0 ]; then
		echo '::respawn:/usr/bin/lidar-listen usb0 8081 socat STDIO UNIX-CONNECT:/run/otbr-rest.sock' \
			>> /etc/inittab
	fi
fi
# The D-Bus system bus, shared by Bluetooth, AirPlay and Sendspin
if lidar-feature enabled bluetooth || lidar-feature enabled airplay ||
   lidar-feature enabled sendspin; then
	mkdir -p /run/dbus
	dbus-uuidgen --ensure
	echo '::respawn:/usr/bin/dbus-daemon --system --nofork --nopidfile' >> /etc/inittab
fi
# Bluetooth speaker: bluetoothd, bluealsa and its player, and
# lidar-bluetooth's daemon (pairing, action button, volume); each waits for
# the one before, bluetoothd for the bus and the driver loaded below.
if lidar-feature enabled bluetooth; then
	for s in 'lidar-bluetooth bluetoothd' 'lidar-bluetooth bluealsa' 'lidar-bluetooth aplay' \
		'lidar-bluetooth daemon' 'lidar-bt-supervisor'; do
		echo "::respawn:/usr/bin/$s" >> /etc/inittab
	done
fi
# Shared mDNS discovery for AirPlay and Sendspin.
if lidar-feature enabled airplay || lidar-feature enabled sendspin; then
	echo '::respawn:/usr/bin/lidar-airplay avahi' >> /etc/inittab
fi

# AirPlay receiver.
if lidar-feature enabled airplay; then
	for s in nqptp shairport; do
		echo "::respawn:/usr/bin/lidar-airplay $s" >> /etc/inittab
	done
fi

# Music Assistant Sendspin player.
if lidar-feature enabled sendspin &&
   [ -x /usr/bin/lidar-sendspin ]; then
	echo '::respawn:/usr/bin/lidar-sendspin-service' >> /etc/inittab
fi
# Web interface: the player daemon, and httpd tied to usb0 unless the owner
# asks for every interface (as for telnet)
if lidar-feature enabled webui; then
	# the song library gets its own RAM disk: a hard limit, not a check
	mkdir -p /run/lidar-player
	mount -t tmpfs -o size="$(lidar-feature get webui storage_mb)m",mode=0755 tmpfs /run/lidar-player
	echo '::respawn:/usr/bin/lidar-player daemon' >> /etc/inittab
	www='busybox-extras httpd -h /usr/share/lidar/www'
	if [ "$(lidar-feature get webui listen)" = any ]; then
		echo "::respawn:$www -f -p 80" >> /etc/inittab
	elif [ -e /sys/class/net/usb0 ]; then
		echo "::respawn:/usr/bin/lidar-listen usb0 80 $www -i" >> /etc/inittab
	fi
fi
# Wi-Fi and Bluetooth share one chip (MT7668). For either, stage its Wi-Fi
# firmware (lidar-fireos: from Fire OS on system_a, read-only, or the copy
# lidar keeps of it; the ROM patch both functions share is the image's
# linux-firmware one) and load the WLAN driver: Bluetooth needs it first
# too, btmtksdio must not start while the WLAN driver downloads the patch.
# The regulatory domain is a cfg80211 user hint, so it can be set as soon as
# the driver has pulled cfg80211 in. Backgrounded so the shell never waits.
(
	wifi=; lidar-feature enabled wifi && wifi=1
	bt=; lidar-feature enabled bluetooth && bt=1
	if [ -n "$wifi$bt" ]; then
		if lidar-fireos stage wifi /lib/firmware && modprobe wlan_mt76x8_sdio; then
			echo "lidar: Wi-Fi firmware staged, WLAN driver loaded" > /dev/kmsg
			cc=$(lidar-feature get wifi country)
			if [ -n "$cc" ]; then
				iw reg set "$cc" > /dev/kmsg 2>&1 &&
					echo "lidar: regulatory domain $cc requested" > /dev/kmsg
			fi
			if [ -n "$bt" ] && ! modprobe btmtksdio; then
				echo "lidar: Bluetooth driver failed to load" > /dev/kmsg
			fi
			# join the configured network, if any
			[ -z "$wifi" ] || lidar-wifi start
		else
			echo "lidar: no Wi-Fi firmware or WLAN driver: no Wi-Fi, no Bluetooth" > /dev/kmsg
			touch /run/lidar-no-radio-firmware
		fi
	fi
	touch /run/boot-done
) &
# An update that just booted is good once the boot is done and the system
# stayed up for half a minute after it (lidar-update)
(
	while [ ! -e /run/boot-done ]; do sleep 1; done
	sleep 30
	lidar-update confirm
) &
# BusyBox init becomes PID 1: it runs the shells from /etc/inittab and reaps
# orphaned processes (a plain shell as PID 1 leaves them as zombies).
exec /bin/busybox init
EOF
chmod +x "$T/initramfs/init"
# Every shell script in the image must parse: one stray quote (an
# apostrophe in lidar-feature's single-quoted tables, say) stops the boot
for f in "$T/initramfs/init" "$T"/initramfs/usr/bin/* "$T/initramfs/usr/share/lidar/www/cgi-bin/api"; do
	[ "$(head -c 9 "$f" 2>/dev/null | tr -d '\0')" = '#!/bin/sh' ] || continue
	sh -n "$f" || { echo "mk-testimg: syntax error in ${f#$T/initramfs}" >&2; exit 1; }
done
# sh -n misses an even number of stray quotes: lidar-feature's tables must
# not contain any (two of them parse, and silently cut a table in pieces)
awk '/^(FEATURES|SETTINGS)=\047$/ { t = 1; next } t && /^\047$/ { t = 0; next }
	t && /\047/ { print "mk-testimg: quote in lidar-feature table, line " NR ": " $0; bad = 1 }
	END { exit bad }' /work/tools/lidar-feature.sh >&2 || exit 1

(cd "$T/initramfs" && find . | cpio -o -H newc --quiet | gzip -9) > "$T/fs/boot/initramfs.gz"
cp "$B/arch/arm64/boot/Image.gz" "$T/fs/boot/Image.gz"
mkdir -p "$T/fs/boot/dtbs/mediatek"
cp "$B/arch/arm64/boot/dts/mediatek/mt8516-amazon-lidar.dtb" "$T/fs/boot/dtbs/mediatek/"

cat > "$T/fs/boot/extlinux/extlinux.conf" <<'EOF'
default lidar-test
timeout 1

label lidar-test
	kernel /boot/Image.gz
	fdtdir /boot/dtbs
	initrd /boot/initramfs.gz
	append console=ttyS0,921600n8 earlycon=uart8250,mmio32,0x11005000 loglevel=7 lidar.slot=${lidar_slot}
EOF

# The core services are on by default; a local bring-up image also opts in
# to the extras it is used with, a release (LIDAR_VERSION) to none. Edit
# with lidar-feature on the device.
mkdir -p "$T/fs/etc"
if [ -n "${LIDAR_VERSION:-}" ]; then
	: > "$T/fs/etc/lidar.conf"
else
	echo feature.telnet=1 > "$T/fs/etc/lidar.conf"
fi
chmod 600 "$T/fs/etc/lidar.conf"

# Report packaged filesystem and uncompressed initramfs sizes.
echo "Image filesystem size:"
du -sh "$T/fs"
echo "Uncompressed initramfs size:"
du -sh "$T/initramfs"
echo "Compressed initramfs size:"
du -h "$T/fs/boot/initramfs.gz"

rm -f "$OUT/lidar-test-system.ext4"
mke2fs -q -t ext4 -L lidar-test -d "$T/fs" "$OUT/lidar-test-system.ext4" 256M
# Loose copies for pushing into a running system's /boot over the USB network
cp "$T/fs/boot/Image.gz" "$T/fs/boot/initramfs.gz" "$OUT/"
cp "$T/fs/boot/dtbs/mediatek/mt8516-amazon-lidar.dtb" "$OUT/"
ls -la "$OUT/lidar-test-system.ext4"
