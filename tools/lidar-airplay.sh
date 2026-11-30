#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# AirPlay receiver: iPhones, iPads and Macs on the Wi-Fi network play on the
# Echo's speaker. Shairport Sync, an AirPlay 2 compatible receiver (an open
# source implementation, not affiliated with Apple), plays into
# lidar_speaker (system volume, speaker tuning, mixed with other sounds) as
# its own user, shairport (group audio); NQPTP keeps the PTP clock AirPlay 2
# synchronises to (UDP 319 and 320) and avahi-daemon announces the receiver
# over mDNS, on wlan0 only. Senders show it as "airplay name". Without a
# Wi-Fi interface they wait quietly.
#
# Volume: the sender's slider is the system volume. shairport-sync leaves
# the samples alone and hands every change to lidar-volume ("airplay <dB>":
# -30 is the bottom of the slider, 0 the top, -144 muted), which maps the
# slider onto its range up to the cap; lidar-volume sends its own changes
# (buttons, Bluetooth, web interface) back to the sender through
# shairport-sync's D-Bus interface while a session is active. Without the
# volume service shairport-sync scales the samples by the sender's volume.
#
# Playback starting from a sender pauses Bluetooth phones and the song
# library (lidar-bluetooth media); whatever starts later, and the aux input,
# mix with it.
#
# shairport-sync's hooks run as its user: they only write a line into a
# FIFO of its own, and the root part of "lidar-airplay shairport" checks
# each line and acts on it.
#
# Usage: lidar-airplay avahi|nqptp|shairport   (run by init)
#        lidar-airplay status
# shairport-sync's hooks: lidar-airplay volume <dB> | play | active on|off
RUN=/run/lidar-airplay
HOOKS=$RUN/hooks.fifo
SPS_USER=shairport
IF=wlan0
VOLUME_FIFO=/run/lidar-volume.fifo

# shairport-sync's D-Bus interface: a method or property call, the answer
sps() { dbus-send --system --print-reply --dest=org.gnome.ShairportSync /org/gnome/ShairportSync "$@"; }

log() { echo "lidar-airplay: $*" > /dev/kmsg; }

# A daemon's output into the kernel log, line by line, as "<name>: "
to_kmsg() {
	while IFS= read -r l; do
		[ -z "$l" ] || printf '%s: %s\n' "$1" "$l" > /dev/kmsg
	done
}

wait_for() { # seconds command...: true once the command succeeds
	n=$1; shift
	for i in $(seq 1 "$n"); do
		"$@" >/dev/null 2>&1 && return 0
		sleep 1
	done
	return 1
}

# Once the boot is done the WLAN driver has loaded (init); wlan0 may still
# take a moment. Without it after 10 s: said once per boot, then asked again
# every 30 s, quietly.
wait_wifi() {
	while [ ! -e /run/boot-done ]; do sleep 0.5; done
	mkdir -p $RUN
	wait_for 10 test -e /sys/class/net/$IF && return 0
	[ -e $RUN/nowifi ] || { : > $RUN/nowifi; log "no Wi-Fi interface ($IF) yet: AirPlay waits for it"; }
	until [ -e /sys/class/net/$IF ]; do sleep 30; done
}

# A daemon that stops within 10 s (a port taken, its D-Bus name refused) is
# not started again in a tight loop: init would at once
guarded() { # name command...
	started=$(cut -d. -f1 /proc/uptime)
	tag=$1; shift
	"$@" 2>&1 | to_kmsg "$tag"
	[ $(( $(cut -d. -f1 /proc/uptime) - started )) -ge 10 ] || sleep 10
}

avahi_up() {
	dbus-send --system --print-reply --dest=org.freedesktop.Avahi / org.freedesktop.Avahi.Server.GetVersionString
}

# FIFO writes that never block: the reader may be absent
to_fifo() { # fifo line
	[ -p "$1" ] && echo "$2" 1<> "$1"
}

# A string for shairport-sync's configuration file (libconfig): backslash
# and quote escaped, "${" (its environment variables) written as "$${".
# "%" is left out: shairport-sync would take %h, %H, %v and %V in a name as
# the host name or its version, with no way to escape them.
conf_string() {
	printf '%s' "$1" | sed 's/%//g; s/\\/\\\\/g; s/"/\\"/g; s/\$[{]/$${/g'
}

# The hooks' lines, read as root: only these, with a number for the volume
hooks() {
	while read -r cmd arg rest <&4; do
		case $cmd.$arg in
		volume.*)
			case $arg in '' | *[!0-9.-]*) continue ;; esac
			to_fifo $VOLUME_FIFO "airplay $arg" ;;
		play.) lidar-bluetooth media pause no-airplay >/dev/null 2>&1 & ;;
		active.on) : > $RUN/active; to_fifo $VOLUME_FIFO airplay-active ;;
		active.off) rm -f $RUN/active ;;
		esac
	done
}

shairport() {
	wait_wifi
	wait_for 30 test -S /run/dbus/system_bus_socket || { log "no D-Bus system bus"; sleep 10; exit 1; }
	wait_for 30 avahi_up || { log "avahi-daemon is not running"; sleep 10; exit 1; }
	wait_for 30 pidof nqptp || { log "nqptp is not running"; sleep 10; exit 1; }
	rm -f $RUN/active
	name=$(conf_string "$(lidar-feature get airplay name)")
	# With the volume service the sender's volume is the system volume
	# (lidar-volume); without, shairport-sync applies it to the samples
	if lidar-feature enabled volume; then
		volume='ignore_volume_control = "yes";
	run_this_when_volume_is_set = "/usr/bin/lidar-airplay volume ";'
	else
		volume='ignore_volume_control = "no";'
		log "no volume service: the sender's volume scales the audio"
	fi
	# The speaker tuning (lidar-dsp, behind the loopback) plays about 50 ms
	# after the mix, which ALSA does not report: start that much earlier.
	# Whether it runs is decided at boot, before this starts.
	offset=0.0
	[ -e /run/lidar-dsp/active ] && offset=-0.05
	# The receiver's identity comes from a MAC address: wlan0's, not that of
	# whichever interface is up first (usb0 gets a new one at every boot)
	id=$(tr -d ':\n' < /sys/class/net/$IF/address)
	# AirPlay 2 only: without NQPTP's clock shairport-sync stops (and init
	# starts it again) rather than falling back to classic AirPlay for good.
	# Stereo only: the speaker is one, so no 5.1 or 7.1 is offered to decode
	# and mix down. Output at the mix's own format, so FFmpeg resamples
	# 44.1 kHz streams rather than the plug device. Interpolation "vernier":
	# the one for small processors. A new sender takes over from one playing
	# (classic AirPlay; AirPlay 2 senders take over anyway).
	cat > $RUN/shairport-sync.conf <<-EOF
	general = {
		name = "$name";
		service_type = "airplay2";
		output_backend = "alsa";
		mdns_backend = "avahi";
		interface = "$IF";
		airplay_device_id = 0x${id}L;
		six_channel_mode = "off";
		eight_channel_mode = "off";
		interpolation = "vernier";
		$volume
		audio_backend_latency_offset_in_seconds = $offset;
		dbus_service_bus = "system";
	};
	sessioncontrol = {
		run_this_before_entering_active_state = "/usr/bin/lidar-airplay active on";
		run_this_after_exiting_active_state = "/usr/bin/lidar-airplay active off";
		run_this_before_play_begins = "/usr/bin/lidar-airplay play";
		allow_session_interruption = "yes";
	};
	alsa = {
		output_device = "lidar_speaker";
		output_rate = 48000;
		output_format = "S16_LE";
		output_channels = 2;
	};
	EOF
	# the hooks' FIFO: written by shairport-sync's user, read here
	rm -f $HOOKS
	mkfifo -m 600 $HOOKS && chown $SPS_USER $HOOKS || exit 1
	exec 4<> $HOOKS
	hooks &
	hp=$!
	# its audio threads ask for real-time priority 2 to 4, as when it ran
	# as root: the limit lets its user have up to 5
	ulimit -r 5
	guarded shairport-sync su-exec $SPS_USER shairport-sync -c $RUN/shairport-sync.conf 4<&-
	kill $hp
	rm -f $RUN/active
}

case $1 in
avahi)
	wait_wifi
	wait_for 30 test -S /run/dbus/system_bus_socket || { log "no D-Bus system bus"; sleep 10; exit 1; }
	# mDNS on Wi-Fi only, nothing published but what shairport-sync asks
	# for (and the host's addresses, which AirPlay needs). The host name is
	# fixed: the system has none of its own; a second Echo becomes lidar-2.
	cat > $RUN/avahi-daemon.conf <<-EOF
	[server]
	host-name=lidar
	use-ipv4=yes
	use-ipv6=yes
	allow-interfaces=$IF
	[wide-area]
	enable-wide-area=no
	[publish]
	publish-hinfo=no
	publish-workstation=no
	EOF
	# a daemon killed without cleanup leaves its PID file behind
	rm -f /var/run/avahi-daemon/pid
	guarded avahi-daemon avahi-daemon --no-chroot -f $RUN/avahi-daemon.conf
	;;
nqptp)
	wait_wifi
	# its clock is shared with shairport-sync through POSIX shared memory
	mountpoint -q /dev/shm || { mkdir -p /dev/shm && mount -t tmpfs -o mode=1777 shm /dev/shm; }
	guarded nqptp nqptp
	;;
shairport) shairport ;;
volume | play | active)	# shairport-sync's hooks, as its user: to the root part
	to_fifo $HOOKS "$*"
	exit 0
	;;
status)
	if ! pidof shairport-sync >/dev/null; then
		echo "shairport-sync: not running"
		exit 0
	fi
	echo "name: $(lidar-feature get airplay name)"
	if [ -e $RUN/active ]; then
		c=$(sps org.freedesktop.DBus.Properties.Get string:org.gnome.ShairportSync.RemoteControl \
			string:ClientName 2>/dev/null | sed -n 's/.*variant *string "\(.*\)"$/\1/p')
		echo "session: ${c:-active}"
	else
		echo "session: none"
	fi
	;;
*)
	sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
