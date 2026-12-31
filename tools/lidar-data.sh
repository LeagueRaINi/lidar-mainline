#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Where lidar keeps what has to survive: the settings (lidar.conf) and the
# services' data (/var/lib: Bluetooth pairings, the copy of the Fire OS
# files, Zigbee and Thread networks, alarms, the clock, the speech models).
#
# Without a data partition that is the filesystem of the booted slot, which
# flashing or updating the slot replaces. With one, it is the GPT partition
# "userdata" (4.7 GB), formatted ext4 with the label lidar-data and mounted
# at /media/data: both slots share it and an update leaves it alone. Setting
# it up erases what Fire OS kept there (its own settings and account data),
# so it only happens when asked for (init --erase); the next boot then moves
# the data over from the slot, once.
#
# /etc/lidar.conf is a link to the settings file wherever it lives.
#
# Usage: lidar-data boot             at boot (init): check and mount the data
#                                    partition, move the slot's data there
#                                    the first time, apply a restored backup
#        lidar-data status           state=ready|pending|unused|none
#                                      ready: mounted, in use
#                                      pending: set up, in use after a restart
#                                      unused: the partition is not lidar's
#                                      none: no such partition
#                                    root=<directory in use>, size_mb=,
#                                    free_mb=, restore=pending if a restored
#                                    backup waits for the restart
#        lidar-data init --erase     format the partition (erases it)
#        lidar-data export [file]    settings and data as a tar archive
#                                    (stdout without a file); holds the
#                                    secrets in lidar.conf. Without the speech
#                                    models, which lidar-models fetches again,
#                                    and device-specific SSH credentials
#        lidar-data import <tar>     a backup made by export; replaces the
#                                    settings and each data directory the
#                                    backup holds on the next boot. Needs the
#                                    data partition
DEV=/dev/disk/by-partlabel/userdata
MNT=/media/data
SLOT=/media/system
LABEL=lidar-data
LINK=/etc/lidar.conf
MAX=67108864	# bytes of a backup; the Fire OS files are about 1 MB

log() { echo "lidar-data: $*" > /dev/kmsg; }
die() { echo "lidar-data: $*" >&2; exit 1; }

# the partition holds an ext4 filesystem with lidar's label
ours() {
	[ -b $DEV ] &&
		[ "$(dd if=$DEV bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 53ef ] &&
		[ "$(dd if=$DEV bs=1 skip=1144 count=16 2>/dev/null | tr -d '\0')" = $LABEL ]
}

root() { if mountpoint -q $MNT; then echo $MNT; else echo $SLOT; fi; }

# The slot's settings and data into the fresh data partition; the marker
# comes last, so a copy cut short is done again. The data then leaves the
# slot (the keys and pairings should exist once); its lidar.conf stays as
# what applies should the data partition ever be gone.
migrate() {
	[ ! -e $MNT/.migrated ] || return 0
	# no slot to move from: stay there, try again on the next boot
	mountpoint -q $SLOT || return 1
	(umask 077; mkdir -p $MNT/etc $MNT/var/lib) || return 1
	if [ -d $SLOT/etc ]; then
		if [ -f $SLOT/etc/lidar.conf ]; then
			cp -p $SLOT/etc/lidar.conf $MNT/etc/lidar.conf.new &&
				chmod 600 $MNT/etc/lidar.conf.new &&
				mv $MNT/etc/lidar.conf.new $MNT/etc/lidar.conf || return 1
		fi
		if [ -d $SLOT/var/lib ]; then
			cp -a $SLOT/var/lib/. $MNT/var/lib/ || return 1
		fi
	fi
	sync
	: > $MNT/.migrated && sync || return 1
	log "settings and data moved from the slot to the data partition"
	if [ -d $SLOT/var/lib ] && mount -o remount,rw $SLOT; then
		rm -rf $SLOT/var/lib
		mount -o remount,ro $SLOT
	fi
}

# a backup unpacked by import: complete, or thrown away
restore() {
	r=$MNT/.restore
	[ -d $r ] || return 0
	if [ -e $r/.complete ]; then
		if [ -f $r/etc/lidar.conf ]; then
			chmod 600 $r/etc/lidar.conf && mv $r/etc/lidar.conf $MNT/etc/lidar.conf
		fi
		for d in $r/var/lib/*; do
			[ -d "$d" ] || continue
			rm -rf "$MNT/var/lib/${d##*/}"
			mv "$d" $MNT/var/lib/
		done
		sync
		log "backup restored"
	fi
	rm -rf $r $MNT/.restore.tmp
}

boot() {
	if ours; then
		e2fsck -p $DEV >/dev/null 2>&1
		[ $? -lt 4 ] || log "the data partition has errors e2fsck did not repair"
		mkdir -p $MNT
		# data only: nothing there is run, or trusted as a device or setuid
		if mount -t ext4 -o noatime,nosuid,nodev,noexec $DEV $MNT; then
			if migrate; then
				restore
			else
				log "cannot move the data to the data partition: staying on the slot"
				umount $MNT
			fi
		else
			log "cannot mount the data partition: staying on the slot"
		fi
	fi
	ln -sfn "$(root)/etc/lidar.conf" $LINK
}

status() {
	if [ ! -b $DEV ]; then
		echo state=none
	elif mountpoint -q $MNT; then
		echo state=ready
		df -Pk $MNT | awk 'NR == 2 { printf "size_mb=%d\nfree_mb=%d\n", $2 / 1024, $4 / 1024 }'
		[ ! -e $MNT/.restore/.complete ] || echo restore=pending
	elif ours; then
		echo state=pending
	else
		echo state=unused
	fi
	echo "root=$(root)"
}

init() {
	[ "$1" = --erase ] || die "usage: lidar-data init --erase   (erases the userdata partition)"
	[ -b $DEV ] || die "no userdata partition"
	! mountpoint -q $MNT || die "the data partition is already set up"
	d=$(readlink -f $DEV)
	! grep -q "^$d " /proc/mounts || die "the userdata partition is mounted"
	! ours || die "the data partition is already set up: restart to use it"
	# no reserved blocks: root is the only user
	mke2fs -q -F -t ext4 -L $LABEL -m 0 $DEV || die "cannot format the userdata partition"
	sync
	ours || die "the userdata partition does not hold the new filesystem"
	log "data partition created"
	echo "lidar-data: data partition created; settings and data move there on the next boot"
}

# etc/lidar.conf and var/lib/<name>, excluding speech models and SSH credentials
members() { # root
	[ ! -f "$1/etc/lidar.conf" ] || echo etc/lidar.conf
	for d in "$1"/var/lib/*; do
		[ -d "$d" ] || continue
		case ${d##*/} in lidar-models|lidar-ssh|lidar-sendspin) ;; *) echo "var/lib/${d##*/}" ;; esac
	done
}

export_tar() { # [file]
	r=$(root)
	[ -d $r/etc ] || die "booted slot not mounted"
	m=$(members $r)
	[ -n "$m" ] || die "nothing to export yet"
	# shellcheck disable=SC2086
	tar -C $r -cf "${1:--}" $m
}

import_tar() { # tar file
	[ -f "$1" ] || die "no file $1"
	mountpoint -q $MNT || die "a backup can only be restored onto the data partition (lidar-data init --erase)"
	[ "$(wc -c < "$1")" -le $MAX ] || die "the archive is larger than a backup can be"
	# plain tar only: a compressed one could unpack to any size
	[ "$(dd if="$1" bs=1 skip=257 count=5 2>/dev/null)" = ustar ] || die "not a tar archive"
	list=$(tar -tf "$1" 2>/dev/null) || die "not a tar archive"
	# only plain files and directories: no links of any kind (BusyBox lists
	# a hard link as a plain file with "-> target")
	tar -tvf "$1" 2>/dev/null | cut -c1 | grep -q -v -E '^[-d]$' &&
		die "the archive holds links or special files"
	tar -tvf "$1" 2>/dev/null | grep -q ' -> ' &&
		die "the archive holds links or special files"
	[ -n "$list" ] || die "the archive is empty"
	printf '%s\n' "$list" | while IFS= read -r m; do
		m=${m#./}
		case $m in
		*..* | /* | *//* | */./* | */.) exit 1 ;;
		'' | etc/ | etc/lidar.conf | var/ | var/lib/) ;;
		var/lib/lidar-models | var/lib/lidar-models/*) exit 1 ;;
		var/lib/lidar-ssh | var/lib/lidar-ssh/* | var/lib/lidar-sendspin | var/lib/lidar-sendspin/*) exit 1 ;;
		var/lib/?*) ;;
		*) exit 1 ;;
		esac
	done || die "unexpected member in the archive: not a backup made by lidar-data export"
	t=$MNT/.restore.tmp
	rm -rf $t $MNT/.restore
	(umask 077; mkdir -p $t) || die "cannot write the data partition"
	if ! tar -C $t -xf "$1"; then rm -rf $t; die "cannot unpack $1"; fi
	if [ -n "$(find $t ! -type f ! -type d | head -n 1)" ] || [ -n "$(find $t -type f -links +1 | head -n 1)" ]; then
		rm -rf $t
		die "the archive holds links or special files"
	fi
	chown -R 0:0 $t
	mkdir -p $t/var/lib
	# the files first, then the mark that makes the next boot use them
	sync
	: > $t/.complete
	mv $t $MNT/.restore && sync || { rm -rf $t $MNT/.restore; die "cannot write the data partition"; }
	echo "lidar-data: backup unpacked; it replaces the settings and data on the next boot"
}

case $1 in
boot) boot ;;
status) status ;;
init) init "$2" ;;
export) export_tar "$2" ;;
import) [ -n "$2" ] || die "usage: lidar-data import <tar>"; import_tar "$2" ;;
*)
	sed -n '3,37p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
