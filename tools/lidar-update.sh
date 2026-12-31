#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Updates lidar from a release: the image goes onto the slot that is not
# running (system_a or system_b), is read back and compared with the
# release's checksum, and only then U-Boot is told to try that slot on the
# next boot (lidar_slot, upgrade_available=1, bootcount=0 in its
# environment). The new system confirms itself once it is up (confirm); if
# it does not get that far three times in a row, U-Boot goes back to the
# slot that ran before. Settings and data live on the data partition
# (lidar-data), which an update does not touch; without it there is no
# update, because the settings would stay behind on the old slot.
#
# The release files come from GitHub over HTTPS with the server's
# certificate checked (lidar-fetch), the image's checksum from the release's
# SHA256SUMS. U-Boot itself (boot_a) is not updated.
#
# The first update of an Echo installed on system_b overwrites Fire OS on
# system_a for good. It needs lidar's own copy of the Fire OS files to be
# complete (lidar-fireos) and the owner's word that the full image of
# system_a was downloaded (webui fireos_image_saved, set in the web
# interface), or --skip-image-backup.
#
# Usage: lidar-update status    key=value lines:
#                                 version=      the running release
#                                 slot=a|b      the running slot
#                                 other_holds=fireos|lidar|other   (when idle)
#                                 latest=       newest release (after check)
#                                 blocker=data|fireos_copy|fireos_image
#                                               (one line each) what keeps an
#                                               update from starting
#                                 phase=idle|upload|download|verify|ready|failed
#                                 target=       the version being installed
#                                 progress=<bytes> <total>   while downloading
#                                 error=        why it failed
#                                 pending=      version waiting for a restart
#                                               or for its confirmation
#                                 last=ok|rolled_back <version> <from> <time>
#        lidar-update check     ask for the newest release, print its version
#        lidar-update install [<version>] [--skip-image-backup] [--detach]
#                               that release (default: the newest) onto the
#                               other slot; then restart. --detach: return
#                               once it is clear that the update may start,
#                               and go on in the background (see status)
#        lidar-update install --file <image> [--skip-image-backup]
#                               an image file (your own build) instead
#        lidar-update upload <bytes> [--skip-image-backup]
#                               stage an image from stdin, then install detached
#        lidar-update confirm   at boot (init): the update that just booted
#                               is good, or note that U-Boot went back
REPO=https://github.com/LeagueRaINi/lidar-mainline
IMAGE=lidar-test-system.ext4
STATE=/run/lidar-update.state
PROG=/run/lidar-update.progress
LATEST=/run/lidar-update.latest
MNT=/run/lidar-update.mnt.$$	# per process: two at once must not unmount each other's
REC=/media/data/update
LOCK=/run/lidar-update.lock
UPLOAD=/media/data/update/upload/image.ext4
CONFIRMED=/run/lidar-update.confirmed	# this boot's confirm ran

log() { echo "lidar-update: $*" > /dev/kmsg; }
die() { echo "lidar-update: $*" >&2; exit 1; }

slot() { sed -n 's/.*\(^\| \)lidar\.slot=\([ab]\)\( .*\)\?$/\2/p' /proc/cmdline; }
other() { case $(slot) in a) echo b ;; b) echo a ;; esac; }
uenv() { fw_printenv -n "$1" 2>/dev/null; }
is_version() { case $1 in v[0-9]*.[0-9]*.[0-9]*) case $1 in *[!A-Za-z0-9.-]*) return 1 ;; esac ;; *) return 1 ;; esac; }
mounted() { grep -q "^$(readlink -f "$1") " /proc/mounts; }

# what the other slot holds: fireos, lidar or other. A filesystem that is
# there but cannot be looked into counts as Fire OS: the careful answer.
holds() {
	dev=/dev/disk/by-partlabel/system_$(other)
	h=other
	mkdir -p $MNT
	if [ -b "$dev" ] && mount -o ro,noload -t ext4 "$dev" $MNT 2>/dev/null; then
		if [ -d $MNT/system ]; then h=fireos
		elif [ -f $MNT/boot/extlinux/extlinux.conf ]; then h=lidar
		fi
		umount $MNT
	elif [ -b "$dev" ] &&
		[ "$(dd if="$dev" bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 53ef ]; then
		h=fireos
	fi
	rmdir $MNT 2>/dev/null
	echo $h
}

blockers() { # what the other slot holds, [skip]: one per line
	mountpoint -q /media/data || echo data
	[ "$1" = fireos ] || return 0
	# The original firmware must survive the overwrite on userdata.
	# Reject failed status queries, missing or empty required files,
	# and incomplete checksum records.
	if ! fireos_status=$(lidar-fireos status 2>/dev/null) ||
		! mountpoint -q /var/lib/lidar-fireos ||
		! awk -F '\t' '
			$3 == "required" {
				key = $1 "/" $2
				seen[key]++
				if ($4 !~ /^[0-9]+$/ || $4 + 0 <= 0 ||
				    length($5) != 16 || $5 !~ /^[0-9a-f]+$/)
					bad = 1
			}
			END {
				if (seen["wifi/WIFI_RAM_CODE_MT7668.bin"] != 1 ||
				    seen["wifi/WIFI_RAM_CODE2_SDIO_MT7668.bin"] != 1 ||
				    seen["dsp/AFE.cfg"] != 1)
					bad = 1
				exit bad
			}' <<EOF
$fireos_status
EOF
	then
		echo fireos_copy
	fi
	[ -n "$2" ] || [ "$(lidar-feature get webui fireos_image_saved)" = yes ] || echo fireos_image
}

running() { ! flock -n 8 8> $LOCK; }

status() {
	echo "version=$(cat /etc/lidar-release 2>/dev/null)"
	echo "slot=$(slot)"
	phase=idle detail=
	[ ! -r $STATE ] || read -r phase detail < $STATE
	if running; then
        case $phase in
        upload)
            if [ -r "$PROG" ]; then
                read -r _ total < "$PROG"
                bytes=$(stat -c %s "$UPLOAD" 2>/dev/null) || bytes=0
                echo "progress=$bytes $total"
            fi ;;
        download) [ ! -r "$PROG" ] || echo "progress=$(cat "$PROG")" ;;
        esac
		[ -z "$detail" ] || echo "target=$detail"
	else
		# an install that died without saying so
		case $phase in upload | download | verify) phase=failed; detail="the update stopped unexpectedly" ;; esac
		h=$(holds)
		echo "other_holds=$h"
		blockers "$h" | sed 's/^/blocker=/'
	fi
	[ ! -r $LATEST ] || echo "latest=$(cat $LATEST)"
	echo "phase=$phase"
	[ "$phase" != failed ] || echo "error=$detail"
	# from an install since this boot's confirm: one from before the
	# restart is the update confirm is about to judge
	if [ -r $REC/pending ] && [ -e $CONFIRMED ]; then
		read -r _ ver _ < $REC/pending
		echo "pending=$ver"
	fi
	[ ! -r $REC/last ] || echo "last=$(cat $REC/last)"
}

check() {
	loc=$(lidar-fetch -l "$REPO/releases/latest" 2>&1) || die "cannot ask for the newest release: ${loc#lidar-fetch: }"
	ver=${loc##*/releases/tag/}
	is_version "$ver" || die "no release found"
	echo "$ver" > $LATEST
	echo "$ver"
}

state() { echo "$*" > $STATE.new && mv $STATE.new $STATE; }
fail() { state failed "$*"; log "failed: $*"; echo "lidar-update: $*" >&2; exit 1; }

# Only this fixed, updater-owned staging path may be removed. Call locked.
clean_upload() {
    mountpoint -q /media/data || return 0
    [ ! -L "$REC" ] && [ ! -L "${UPLOAD%/*}" ] || return 1
    rm -f "$UPLOAD"
}

upload() {
    len=$1; shift
    case "$#:$*" in 0:|1:--skip-image-backup) ;; *) die "invalid upload option" ;; esac
    case $len in ''|*[!0-9]*|0?*) die "bad upload size" ;; esac
    [ "$len" -gt 0 ] && [ "$len" -le 2147483647 ] || die "bad upload size"
    exec 8> "$LOCK"
    flock -n 8 || die "an update is already running"
    mountpoint -q /media/data || die "no data partition"
    [ -e "$CONFIRMED" ] && [ ! -r "$REC/pending" ] || die "system not ready for update"
    to=$(other)
    case $to in a|b) ;; *) die "unknown inactive slot" ;; esac
    dev=/dev/disk/by-partlabel/system_$to
    [ -b "$dev" ] || die "missing inactive slot"
    psz=$(($(cat "/sys/class/block/$(basename "$(readlink -f "$dev")")/size") * 512))
    [ "$len" -le "$psz" ] || die "image does not fit inactive slot"
    clean_upload || die "unsafe staging directory"
    free=$(df -Pk /media/data | awk 'NR==2 {print $4}')
    case $free in ''|*[!0-9]*) die "cannot determine userdata free space" ;; esac
    # Reserve 64 MiB after the image is staged.
    [ "$free" -ge "$(( (len + 1023) / 1024 + 65536 ))" ] || die "insufficient userdata space (64 MiB reserve required)"
    (umask 077; mkdir -p "${UPLOAD%/*}") || die "cannot create staging directory"
    chmod 700 "${UPLOAD%/*}" || die "cannot secure staging directory"
    trap 'clean_upload' EXIT
    trap 'fail "upload interrupted"' HUP INT TERM
    printf '0 %s\n' "$len" > "$PROG" || die "cannot record upload progress"
    state upload local
    timeout 900 head -c "$len" > "$UPLOAD" || fail "upload interrupted"
    [ "$(stat -c %s "$UPLOAD")" = "$len" ] || fail "incomplete upload"
    fsync "$UPLOAD" || fail "cannot flush upload"
    free=$(df -Pk /media/data | awk 'NR==2 {print $4}')
    case $free in ''|*[!0-9]*) fail "cannot determine userdata free space" ;; esac
    [ "$free" -ge 65536 ] || fail "userdata reserve exhausted during upload"
    rm -f "$PROG"
    # The detached installer inherits our lock and owns cleanup thereafter.
    # A failed preflight also cleans up in this process.
    LIDAR_UPDATE_LOCKED=1 LIDAR_UPDATE_UPLOAD=1 install --file "$UPLOAD" --detach "$@"
}

install() {
	ver= file= skip= detach=
	while [ $# -gt 0 ]; do
		case $1 in
		--skip-image-backup) skip=1 ;;
		--detach) detach=1 ;;
		--file) file=$2; shift ;;
		-*) die "unknown option $1" ;;
		*) ver=$1 ;;
		esac
		shift
	done
	if [ -n "$LIDAR_UPDATE_LOCKED" ]; then
		# the detached half: it inherited the lock, and nobody reads its
		# standard error
		die() { fail "$@"; }
	else
		exec 8> $LOCK
		# (a status call holds the lock for a moment to see whether it is free)
		flock -n 8 || { sleep 1; flock -n 8; } || die "an update is already running"
	fi
    if [ "${LIDAR_UPDATE_UPLOAD:-}" = 1 ]; then
        [ "$file" = "$UPLOAD" ] || die "invalid staging path"
        trap 'clean_upload' EXIT
        trap 'exit 1' HUP INT TERM
    elif [ -z "$file" ] || [ "$file" != "$UPLOAD" ]; then
        clean_upload || die "unsafe staging directory"
    fi
	# confirm decides first what the update before this boot came to
	[ -e $CONFIRMED ] || die "the system is still starting: try again in a minute"
	to=$(other)
	[ -n "$to" ] || die "the running slot is unknown (no lidar.slot=a|b on the kernel command line)"
	dev=/dev/disk/by-partlabel/system_$to
	[ -b $dev ] || die "no partition system_$to"
	[ "$(uenv upgrade_available)" != 1 ] || [ -r $REC/pending ] ||
		die "the running system is an update that is not confirmed yet: try again in a minute"
	[ ! -r $REC/pending ] || die "an update already waits for the restart"
	b=$(blockers "$(holds)" $skip)
	case $b in
	*data*) die "no data partition: the settings would stay behind (lidar-data init --erase, then restart)" ;;
	*fireos_copy*) die "Overwriting system_$to would destroy the original source of the required Amazon Wi-Fi/Bluetooth firmware and speaker DSP tuning files. Preserve these files in persistent storage before overwriting Fire OS (lidar-fireos status). This safety check cannot be bypassed." ;;
	*fireos_image*) die "This update permanently overwrites the original Amazon Fire OS partition (system_$to). Download its complete image, verify its integrity and store it on independent storage before proceeding. The original image may be required to recover hardware-specific files or restore Fire OS. Confirm the backup in the web interface. Use --skip-image-backup only if you have independently verified and archived the complete image." ;;
	esac
	[ -z "$file" ] || [ -f "$file" ] || die "no file $file"
	[ -n "$file" ] || [ -z "$ver" ] || is_version "$ver" || die "not a release version: $ver"
	if [ -n "$detach" ]; then
		[ -n "$ver$file" ] || ver=$(check) || exit 1
		set -- ${skip:+--skip-image-backup}
		if [ -n "$file" ]; then set -- "$@" --file "$file"; else set -- "$@" "$ver"; fi
		[ -z "$file" ] || ver=local
		state download "$ver"
		# the lock goes along (descriptor 8), so there is no moment without it
        LIDAR_UPDATE_LOCKED=1 LIDAR_UPDATE_UPLOAD=${LIDAR_UPDATE_UPLOAD:-} setsid "$0" install "$@" < /dev/null > /dev/null 2>&1 &
        [ "${LIDAR_UPDATE_UPLOAD:-}" != 1 ] || trap - EXIT
        exit 0
	fi
	psz=$(($(cat "/sys/class/block/$(basename "$(readlink -f $dev)")/size") * 512))
	rm -f $PROG
	if [ -n "$file" ]; then
		[ -f "$file" ] || die "no file $file"
		ver=local
		size=$(wc -c < "$file")
		[ "$size" -gt 0 ] && [ "$size" -le "$psz" ] || die "$file does not fit system_$to"
		state verify local
		sum=$(sha256sum "$file" | cut -d ' ' -f 1)
	else
		[ -n "$ver" ] || ver=$(check) || exit 1
		is_version "$ver" || die "not a release version: $ver"
		state download "$ver"
		sums=$(lidar-fetch -m 65536 "$REPO/releases/download/$ver/SHA256SUMS" 2>&1) ||
			fail "cannot fetch the checksums of $ver: ${sums#lidar-fetch: }"
		sum=$(printf '%s\n' "$sums" | awk -v f=$IMAGE '$2 == f || $2 == "*" f { print $1; exit }')
		case $sum in *[!0-9a-f]* | '') fail "the checksums of $ver do not list $IMAGE" ;; esac
		[ ${#sum} = 64 ] || fail "the checksums of $ver do not list $IMAGE"
	fi
	! mounted $dev || fail "system_$to is mounted"
	log "writing $ver to system_$to"
	state download "$ver"
	set -o pipefail
	if [ -n "$file" ]; then
		dd if="$file" of=$dev bs=1M conv=fsync 2>/dev/null || fail "cannot write system_$to"
	else
		err=$( { lidar-fetch -p $PROG -m "$psz" "$REPO/releases/download/$ver/$IMAGE" |
			dd of=$dev bs=1M conv=fsync 2>/dev/null; } 2>&1) ||
			fail "download of $ver failed: ${err#lidar-fetch: }"
		read -r size _ < $PROG
	fi
	# compare what the flash holds now, not what the page cache remembers
	state verify "$ver"
	sync
	blockdev --flushbufs $dev 2>/dev/null
	echo 1 > /proc/sys/vm/drop_caches
	[ "$(head -c "$size" $dev | sha256sum | cut -d ' ' -f 1)" = "$sum" ] ||
		fail "the image on system_$to does not match its checksum"
	mkdir -p $MNT
	mount -o ro -t ext4 $dev $MNT 2>/dev/null || fail "the image on system_$to is not a filesystem"
	ok=1
	for f in boot/extlinux/extlinux.conf boot/Image.gz boot/initramfs.gz; do
		[ -s $MNT/$f ] || ok=
	done
	umount $MNT
	rmdir $MNT 2>/dev/null
	[ -n "$ok" ] || fail "the image on system_$to lacks its boot files"
	mkdir -p $REC && echo "$to $ver $(cat /etc/lidar-release 2>/dev/null)" > $REC/pending && sync ||
		fail "cannot write the data partition"
	printf 'lidar_slot %s\nupgrade_available 1\nbootcount 0\n' "$to" | fw_setenv -s - ||
		{ rm -f $REC/pending; fail "cannot write the U-Boot environment"; }
	state ready "$ver"
	log "$ver is on system_$to; restart to run it"
	echo "lidar-update: $ver is on system_$to; restart to run it"
}

# The system is up. If it is the update, it stays; if U-Boot gave up on the
# update, the environment names the slot that runs now again.
confirm() {
	exec 8> $LOCK
	flock 8
	clean_upload || log "unsafe upload directory"
	s=$(slot)
	[ -n "$s" ] || { : > $CONFIRMED; exit 0; }
	if [ -r $REC/pending ]; then
		read -r to ver from < $REC/pending
		now=$(date +%s)
		if [ "$s" = "$to" ]; then
			echo "ok $ver $from $now" > $REC/last
			log "update to $ver confirmed"
		else
			echo "rolled_back $ver $from $now" > $REC/last
			log "update to $ver did not boot: back on slot $s"
		fi
		rm -f $REC/pending
		sync
	fi
	# (also when the update's slot did not load at all and U-Boot booted
	# this one in the same go, without changing its environment)
	if [ "$(uenv upgrade_available)" = 1 ]; then
		printf 'lidar_slot %s\nupgrade_available 0\nbootcount 0\n' "$s" | fw_setenv -s - ||
			log "cannot write the U-Boot environment"
	fi
	: > $CONFIRMED
}

case $1 in
status) status ;;
check) check ;;
install) shift; install "$@" ;;
upload) shift; upload "$@" ;;
confirm) confirm ;;
*)
	sed -n '3,49p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
