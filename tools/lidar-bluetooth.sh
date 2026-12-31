#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Bluetooth speaker: phones pair with the Echo and play on its speaker
# (A2DP sink, SBC and AAC). bluetoothd runs the stack, bluealsa the audio
# transport, bluealsa-aplay plays every connected phone into lidar_speaker
# (system volume, speaker tuning, mixed with other sounds). The phone's
# volume (AVRCP absolute volume) is the system volume: changes go to
# lidar-volume, and lidar-volume sends its changes back to the phone
# (without the volume service, bluealsa scales the phone's audio by it).
#
# Pairing: holding the action button 3 s (or "lidar-bluetooth pair") makes
# the Echo visible and pairable for "bluetooth pair_seconds", with a blue
# arc circling on the LED ring and a soft double blip every 3 s
# ("bluetooth sound"); playback pauses. Pairing needs no PIN
# (NoInputNoOutput). The first phone that pairs (also again, after it
# forgot the Echo) ends the mode with two blue flashes and a rising chime,
# and is trusted. Holding the button 3 s again (or "lidar-bluetooth pair
# stop") ends the mode early; that, and nobody pairing, ends it with a
# falling tone.
# Trusted phones connect at any time (with the chime); outside pairing
# mode a phone that is not trusted is disconnected and removed as soon as
# it opens an audio stream. The Echo itself never connects to a phone, not
# at boot and not after the link was lost (out of range). Pairing keys live
# in /var/lib/bluetooth on the booted slot.
#
# Usage: lidar-bluetooth bluetoothd|bluealsa|aplay|daemon   (run by init)
#        lidar-bluetooth pair [stop]      start or end pairing mode
#        lidar-bluetooth status
#        lidar-bluetooth devices          paired phones: address, connected
#                                         (yes/no) and name, tab-separated
#        lidar-bluetooth forget <address> remove a paired phone
#        lidar-bluetooth media play|pause|next|previous [no-airplay]
#                                         every connected phone's player
#                                         (AVRCP), the web player and the
#                                         AirPlay sender (lidar-airplay),
#                                         unless no-airplay
RUN=/run/lidar-bluetooth
FIFO=$RUN.fifo
PAIRING=$RUN.pairing
STOP=$RUN.stop
RING_FIFO=/run/lidar-ring.fifo
VOLUME_FIFO=/run/lidar-volume.fifo
HOLD=3	# seconds the action button is held for pairing mode
SOUNDS=/usr/share/lidar
CODEC=amazonlidar

log() { echo "lidar-bluetooth: $*" > /dev/kmsg; }

# A daemon's output into the kernel log, line by line, as "<name>: "
to_kmsg() {
	while IFS= read -r l; do
		[ -z "$l" ] || printf '%s: %s\n' "$1" "$l" > /dev/kmsg
	done
}

# A feedback sound at the system volume: none while the speaker is muted
# or with "bluetooth sound off". If the codec output is closed (volume
# keepalive off), 600 ms of silence go first: the amplifier only unmutes
# 500 ms after the DAC starts, and would otherwise chop the sound.
sound() { # pairing | paired | timeout
	# read here, at every sound: "bluetooth sound" applies at once
	[ "$(lidar-feature get bluetooth sound 2>/dev/null)" = on ] || return 0
	muted=0
	[ -r /run/lidar-volume.state ] && read -r _ muted _ < /run/lidar-volume.state
	[ "$muted" = 1 ] && return 0
	if grep -qs closed /proc/asound/$CODEC/pcm0p/sub0/status; then
		viz_quiet "$SOUNDS/bt-$1.wav" 0.6
		{ head -c 115200 /dev/zero; tail -c +45 "$SOUNDS/bt-$1.wav"; } |
			aplay -q -D lidar_speaker -t raw -f S16_LE -c 2 -r 48000 2>/dev/null
	else
		viz_quiet "$SOUNDS/bt-$1.wav" 0
		aplay -q -D lidar_speaker "$SOUNDS/bt-$1.wav" 2>/dev/null
	fi
	# aplay can take a moment to start: the chime ends later than its length
	viz_until 0.6
}

# The sound display keeps off our own sounds: until the time (seconds since
# boot) in /run/lidar-viz.quiet. The later end wins when sounds overlap; the
# file is replaced, never half written.
viz_until() { # seconds from now
	read -r up _ < /proc/uptime
	old=0; [ -r /run/lidar-viz.quiet ] && read -r old < /run/lidar-viz.quiet
	awk -v u="$up" -v s="$1" -v o="${old:-0}" 'BEGIN { t = u + s; printf "%.2f\n", (t > o + 0 ? t : o + 0) }' \
		> /run/lidar-viz.quiet.$$ && mv /run/lidar-viz.quiet.$$ /run/lidar-viz.quiet
}

# $1 a 48 kHz 16-bit stereo WAV about to play, $2 seconds of silence before
# it; 0.3 s more for the speaker tuning and buffers
viz_quiet() {
	b=$(stat -c %s "$1" 2>/dev/null) || return 0
	viz_until "$(awk -v b="$b" -v x="$2" 'BEGIN { print (b - 44) / 192000 + x + 0.3 }')"
}

wait_for() { # seconds command...: true once the command succeeds
	n=$1; shift
	for i in $(seq 1 "$n"); do
		"$@" >/dev/null 2>&1 && return 0
		sleep 1
	done
	return 1
}

# init found no Wi-Fi firmware to stage: no controller will come, so wait
# quietly instead of logging every minute
no_firmware() { [ -e /run/lidar-no-radio-firmware ] && { sleep 3600; exit 1; }; }

uptime_s() { cut -d. -f1 /proc/uptime; }

# bluetoothctl waits for bluetoothd without end: every call has a timeout
btctl() { timeout 2 bluetoothctl "$@" 2>/dev/null; }
bluetoothd_up() { btctl show; }
bluealsa_up() { bluealsa-cli status; }

# FIFO writes that never block: lidar-ring and lidar-volume may be absent
to_fifo() { # fifo line
	[ -p "$1" ] && echo "$2" 1<> "$1"
}

# address per line
devices_of() { btctl devices "$1" | awk '$1 == "Device" { print $2 }'; }
has() { btctl info "$1" | grep -q "^[[:space:]]*$2: yes"; }	# address property
name_of() { btctl info "$1" | sed -n 's/^[[:space:]]*Name: //p'; }

# Pairing mode, in the background of the daemon. bluetoothd ends
# discoverable and pairable itself after the same time (main.conf), so the
# mode ends at that deadline. Done when a phone is paired that was not
# paired, or connects paired that was not connected: a phone that forgot
# the Echo pairs again under an address the Echo still has as paired.
pairing() {
	secs=$(lidar-feature get bluetooth pair_seconds)
	was_paired=" $(devices_of Paired | tr '\n' ' ') "
	was_connected=" $(devices_of Connected | tr '\n' ' ') "
	to_fifo $RING_FIFO "pair on"
	pause_all
	btctl pairable on >/dev/null
	btctl discoverable on >/dev/null
	log "pairing mode for $secs s"
	while :; do sound pairing; sleep 2.4; done &	# 0.6 s sound: one every 3 s
	sp=$!
	end=$(( $(uptime_s) + secs ))
	new=
	while [ "$(uptime_s)" -lt $end ]; do
		sleep 1
		[ -e $STOP ] && break
		for m in $(devices_of Paired); do
			case $was_paired in *" $m "*) ;; *) new=$m ;; esac
		done
		for m in $(devices_of Connected); do
			case $was_connected in *" $m "*) ;; *) has "$m" Paired && new=$m ;; esac
		done
		[ -n "$new" ] && break
	done
	kill $sp
	wait $sp 2>/dev/null
	btctl discoverable off >/dev/null
	btctl pairable off >/dev/null
	if [ -n "$new" ]; then
		btctl trust "$new" >/dev/null
		log "paired: $(name_of "$new")"
		to_fifo $RING_FIFO "pair ok"
		sound paired
	else
		if [ -e $STOP ]; then
			log "pairing mode ended"
		else
			log "pairing mode ended, nobody paired"
		fi
		to_fifo $RING_FIFO "pair off"
		sound timeout
	fi
	rm -f $PAIRING $STOP
}

# Action button (KEY_HELP on gpio-keys): held HOLD seconds -> "toggle"
button_watch() {
	ev=$(awk '/^N: Name="gpio-keys"/ { k = 1 } k && /^H: / {
		for (i = 1; i <= NF; i++) if ($i ~ /^event/) print $i; exit }' /proc/bus/input/devices)
	[ -n "$ev" ] || return
	evtest "/dev/input/$ev" 2>/dev/null | {
		tp=
		while read -r line; do
			case $line in
			*KEY_HELP*'value 1'*)
				[ -n "$tp" ] && kill "$tp" 2>/dev/null
				(sleep $HOLD; echo toggle >&3) &
				tp=$!
				;;
			*KEY_HELP*'value 0'*)
				[ -n "$tp" ] && kill "$tp" 2>/dev/null
				tp=
				;;
			esac
		done
	}
}

# AVRCP to every connected phone (its player object), the web interface's
# player and, while a session runs, the AirPlay sender (through
# shairport-sync's D-Bus interface; not with "no-airplay", which
# lidar-airplay itself uses). Fails if it reached none.
media() { # play|pause|next|previous [no-airplay]
	case $1 in
	play) m=Play; f=resume ;;
	pause) m=Pause; f=pause ;;
	next) m=Next; f=next ;;
	previous) m=Previous; f=prev ;;
	*) echo "usage: lidar-bluetooth media play|pause|next|previous [no-airplay]" >&2; exit 2 ;;
	esac
	n=$(dbus-send --system --print-reply --dest=org.bluez / \
		org.freedesktop.DBus.ObjectManager.GetManagedObjects 2>/dev/null |
		sed -n 's|.*object path "\(/org/bluez/[^"]*/player[0-9]*\)"$|\1|p' | sort -u |
		while read -r p; do
			dbus-send --system --type=method_call --dest=org.bluez "$p" \
				org.bluez.MediaPlayer1.$m 2>/dev/null && echo "$p"
		done | wc -l)
	to_fifo /run/lidar-player.fifo $f && n=$((n + 1))
	if [ "$2" != no-airplay ] && [ -e /run/lidar-airplay/active ] &&
		dbus-send --system --print-reply --dest=org.gnome.ShairportSync /org/gnome/ShairportSync \
			org.gnome.ShairportSync.RemoteControl.$m >/dev/null 2>&1; then
		n=$((n + 1))
	fi
	[ "$n" -gt 0 ]
}

# Playback paused for pairing mode. Nothing resumes it.
pause_all() { media pause || :; }

# bluealsa's events:
# - "PCMAdded <pcm>": a phone opened an audio stream. Outside pairing mode
#   only a trusted phone may (the chime); any other is disconnected and
#   removed. The kernel and the agent would let a phone that pairs without
#   bonding through, so trust is the gate. In pairing mode, pairing()
#   decides and plays the chime itself.
# - "PropertyChanged <pcm> Volume 0xLLRR": the phone's volume (left and
#   right, 0-127 each), to lidar-volume
bluealsa_watch() {
	bluealsa-cli monitor --properties=Volume 2>/dev/null | while read -r ev pcm prop val; do
		case $pcm in */a2dpsnk/source) ;; *) continue ;; esac
		case $ev in
		PCMAdded)
			[ -e $PAIRING ] && continue
			m=${pcm#*/dev_}; m=$(echo "${m%%/*}" | tr _ :)
			if has "$m" Trusted; then
				sound paired
			else
				log "refused $m: not paired in pairing mode"
				btctl remove "$m" >/dev/null
			fi
			;;
		PropertyChanged)
			[ "$prop" = Volume ] || continue
			case $val in 0x[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;; *) continue ;; esac
			to_fifo $VOLUME_FIFO "bt $(( (val >> 8) & 127 ))"
			;;
		esac
	done
}

daemon() {
	wait_for 60 bluealsa_up || { no_firmware; log "bluealsa is not running"; sleep 60; exit 1; }
	# phones bonded before they were trusted (older versions of this)
	for m in $(devices_of Bonded); do btctl trust "$m" >/dev/null; done
	# a daemon that died in pairing mode left these behind
	rm -f $PAIRING $STOP
	to_fifo $RING_FIFO "pair off"
	[ -p $FIFO ] || mkfifo $FIFO || exit 1
	exec 3<> $FIFO
	bt-agent -c NoInputNoOutput 2>&1 | to_kmsg bt-agent &
	# Registering as the default agent makes the adapter pairable: wait for
	# that (or 10 s), then the Echo is neither pairable nor visible until
	# pairing mode
	for i in $(seq 1 20); do
		sleep 0.5
		btctl show | grep -q 'Pairable: yes' && break
	done
	btctl pairable off >/dev/null
	btctl discoverable off >/dev/null
	button_watch &
	bluealsa_watch &
	trap 'trap "" TERM; kill 0; exit' INT TERM
	while read -r cmd <&3; do
		case $cmd in
		toggle) if [ -e $PAIRING ]; then cmd=stop; else cmd=pair; fi ;;
		esac
		case $cmd in
		pair)
			[ -e $PAIRING ] && continue
			rm -f $STOP
			: > $PAIRING
			pairing &
			;;
		stop) [ -e $PAIRING ] && : > $STOP ;;
		esac
	done
}


# Outgoing Bluetooth audio: headphones, speakers and other A2DP sinks.

headphone_mac() {
	case $1 in
	[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f])
		return 0 ;;
	esac
	return 1
}

audio_kind() {
	local info="$1" class minor major

	class=$(printf '%s\n' "$info" |
		awk '$1 == "Class:" { print $2; exit }')

	case $class in
	0x[0-9a-fA-F]*)
		major=$(( (class >> 8) & 31 ))
		minor=$(( (class >> 2) & 63 ))

		if [ "$major" = 4 ]; then
			case $minor in
			1|2|6) echo headphones; return ;;
			5|7) echo speaker; return ;;
			8|10) echo audio; return ;;
			esac
		fi
		;;
	esac

	case $(printf '%s\n' "$info" |
		awk '$1 == "Icon:" { print $2; exit }') in
	audio-headset|audio-headphones) echo headphones ;;
	audio-speakers) echo speaker ;;
	audio-card) echo audio ;;
	*) echo bluetooth ;;
	esac
}

audio_sink() {
	printf '%s\n' "$1" |
		grep -qi '0000110b-0000-1000-8000-00805f9b34fb'
}

audio_device_row() {
	local mac="$1" info kind connected name

	info=$(btctl info "$mac")
	[ -n "$info" ] || return 1

	kind=$(audio_kind "$info")
	connected=no
	printf '%s\n' "$info" |
		grep -q 'Connected: yes' && connected=yes

	name=$(printf '%s\n' "$info" |
		sed -n 's/^[[:space:]]*Name: //p' |
		tr '\t\r\n' ' ')

	printf '%s\t%s\t%s\t%s\n' \
		"$mac" "$connected" "$kind" "${name:-$mac}"
}

headphone_scan() {
	timeout 15 bluetoothctl --timeout 12 scan bredr \
		>/dev/null 2>&1

	# Bonded devices belong in headphone_devices, not discovery.
	# Normalize MAC addresses and suppress duplicate scan entries.
	bonded=$(devices_of Bonded | tr '[:lower:]' '[:upper:]')
	seen=" "

	for mac in $(btctl devices |
		awk '$1 == "Device" { print toupper($2) }'); do

		headphone_mac "$mac" || continue

		case "$seen" in
		*" $mac "*) continue ;;
		esac
		seen="$seen$mac "

		printf '%s\n' "$bonded" | grep -Fxq "$mac" && continue

		info=$(btctl info "$mac")
		kind=$(audio_kind "$info")

		# Include known audio devices and unclassified candidates.
		# A2DP Sink capability is verified after pairing.
		case $kind in
		headphones|speaker|audio) ;;
		*)
			icon=$(printf '%s\n' "$info" |
				awk '$1 == "Icon:" { print $2; exit }')
			[ -z "$icon" ] || audio_sink "$info" || continue
			;;
		esac

		audio_device_row "$mac"
	done
}

headphone_pair() {
	local mac="$1"

	headphone_mac "$mac" || return 2

	[ -e /run/lidar-dsp/ready ] || {
		echo "Bluetooth output requires DSP" >&2
		return 1
	}

	if ! has "$mac" Bonded; then
		local was_pairable=no pair_rc=0
		local pair_log=/run/lidar-bt-pair.log

		btctl show | grep -q 'Pairable: yes' && was_pairable=yes

		if [ "$was_pairable" = no ]; then
			if ! btctl pairable on >/dev/null 2>&1; then
				echo "Cannot enable Bluetooth pairing" >&2
				return 1
			fi

			trap 'btctl pairable off >/dev/null 2>&1 || :' EXIT
			trap 'exit 1' INT TERM HUP
		fi

		log "pairing Bluetooth audio device: $mac"

		(
			umask 077
			timeout 30 bluetoothctl --timeout 25 pair "$mac" \
				>"$pair_log" 2>&1
		) || pair_rc=$?

		if [ "$was_pairable" = no ]; then
			btctl pairable off >/dev/null 2>&1 || return 1
			trap - EXIT INT TERM HUP
		fi

		log "Bluetooth pairing command returned: $pair_rc"

		if ! has "$mac" Bonded; then
			log "Bluetooth bonding failed: $mac"
			cat "$pair_log" >&2
			return 1
		fi
	fi

	has "$mac" Bonded || {
		echo "Bluetooth bonding failed" >&2
		return 1
	}

	audio_sink "$(btctl info "$mac")" || {
		echo "device has no A2DP sink profile" >&2
		return 1
	}

	timeout 5 bluetoothctl trust "$mac" >/dev/null 2>&1
	has "$mac" Trusted || return 1

	lidar-feature set bluetooth headphones "$mac" \
		>/dev/null || return 1

	lidar-feature set speaker output bluetooth \
		>/dev/null || return 1

	log "selected Bluetooth audio output: $mac"
}

headphone_devices() {
	for mac in $(devices_of Bonded); do
		audio_sink "$(btctl info "$mac")" || continue
		audio_device_row "$mac"
	done
}

# Resolve the currently selected outgoing A2DP PCM.
headphone_pcm() {
	local mac selected dev
	mac=$(printf '%s' "$1" | tr 'a-f' 'A-F')
	headphone_mac "$mac" || return 1

	[ "$(lidar-feature get speaker output)" = bluetooth ] ||
		return 1

	selected=$(lidar-feature get bluetooth headphones |
		tr 'a-f' 'A-F')
	[ "$selected" = "$mac" ] || return 1

	dev=$(printf '%s' "$mac" | tr : _)

	timeout 3 bluealsa-cli list-pcms 2>/dev/null |
		awk -v suffix="/dev_$dev/a2dpsrc/sink" '
			length($0) >= length(suffix) &&
			substr($0, length($0)-length(suffix)+1) == suffix {
				print
				exit
			}'
}

headphone_volume_status() {
	local pcm info
	pcm=$(headphone_pcm "$1") || return 1
	[ -n "$pcm" ] || return 1
	info=$(timeout 3 bluealsa-cli info "$pcm" 2>/dev/null) ||
		return 1

	printf '%s\n' "$info" | awk '
		/^Volume: L:/ {
			if ($3 ~ /^[0-9]+$/ &&
			    $5 ~ /^[0-9]+$/ &&
			    $3 <= 127 && $5 <= 127) {
				l=$3; r=$5; volume=1
			}
		}
		/^Muted: L:/ {
			if ($3 ~ /^(true|false)$/ &&
			    $5 ~ /^(true|false)$/) {
				ml=$3; mr=$5; mute=1
			}
		}
		END {
			if (!volume || !mute) exit 1
			printf "{\"left\":%d,\"right\":%d,\"muted_left\":%s,\"muted_right\":%s}\n",
				l, r, ml, mr
		}'
}

# Do not race the supervisor's pre-playback volume restoration.
headphone_control_pcm() {
    local mac
    mac=$(printf '%s' "$1" | tr 'a-f' 'A-F')
    [ -S /run/lidar-bt-output.sock ] &&
        [ "$(cat /run/lidar-bt-output.status 2>/dev/null)" = "playing $mac" ] || return 1
    headphone_pcm "$mac"
}

headphone_volume_set() (
    exec 7>/run/lidar-bt-volume.lock
    timeout 3 flock -x 7 || exit 1
	local pcm v
	v=$2
	case $v in
		0|[1-9]|[1-9][0-9]|1[01][0-9]|12[0-7]) ;;
		*) return 1 ;;
	esac

	pcm=$(headphone_control_pcm "$1") || exit 1
	[ -n "$pcm" ] || exit 1
	timeout 3 bluealsa-cli volume "$pcm" "$v" "$v"
)

headphone_mute_set() (
    exec 7>/run/lidar-bt-volume.lock
    timeout 3 flock -x 7 || exit 1
	local pcm v
	v=$2
	case $v in true|false) ;; *) return 1 ;; esac

	pcm=$(headphone_control_pcm "$1") || exit 1
	[ -n "$pcm" ] || exit 1
	timeout 3 bluealsa-cli mute "$pcm" "$v" "$v"
)

usage() {
	cat <<'LIDAR_BT_HELP'
LIDAR Bluetooth audio management

LIDAR supports both directions of Bluetooth audio:

  A2DP sink:   phones and other sources play audio through LIDAR.
  A2DP source: LIDAR plays audio through Bluetooth headphones or speakers.

Incoming audio:
  pair [stop]             Start or stop incoming device pairing mode.
  devices                 List paired devices and connection state.
  forget <MAC>            Remove a paired Bluetooth device.
  media play|pause|next|previous [no-airplay]
                          Control connected media players.

Outgoing audio:
  headphone-scan          Discover unpaired Bluetooth audio devices.
  headphone-devices       List bonded Bluetooth audio output devices.
  headphone-pair <MAC>    Pair and select an audio output device.
  headphone-volume-status <MAC>
                          Report headphone volume and mute state.
  headphone-volume <MAC> <0-127>
                          Set the Bluetooth device volume.
  headphone-mute <MAC> <true|false>
                          Set the Bluetooth device mute state.

Output selection:
  lidar-feature set bluetooth headphones <MAC>
  lidar-feature set speaker output bluetooth
  lidar-feature set speaker output speaker

General:
  status                  Show pairing and connection status.
  help                    Display this help (-h, --help).

Internal services (normally managed by init):
  bluetoothd              Bluetooth protocol stack.
  bluealsa                A2DP source and sink audio transport.
  aplay                   Incoming Bluetooth audio playback.
  daemon                  Pairing and incoming connection management.

Pairing and reconnection:
  Incoming pairing mode can also be started or stopped by holding
  the action button for three seconds.

  Selected outgoing Bluetooth audio devices are automatically
  reconnected by lidar-bt-supervisor when available.

  Bluetooth pairing keys and BlueALSA device settings are retained
  in persistent storage across reboots and A/B firmware updates.

Audio routing:
  When Bluetooth output is selected, the internal speaker remains
  silent if the Bluetooth connection is unavailable.

  Press a physical volume button to return to the internal speaker
  regardless of connection state. Press both volume buttons together
  to reconnect the last available bonded audio output.

  Bluetooth output requires the DSP and volume services.

Usage: lidar-bluetooth <command> [arguments]
LIDAR_BT_HELP
}

case $1 in
bluetoothd)
	# the driver loads in the background after Wi-Fi
	wait_for 60 test -d /sys/class/bluetooth/hci0 || { no_firmware; log "no Bluetooth controller"; sleep 60; exit 1; }
	# AVRCP remote-control keys from a phone become Linux input events
	modprobe uinput
	wait_for 30 test -S /run/dbus/system_bus_socket || { log "no D-Bus system bus"; sleep 10; exit 1; }
	e=$(lidar-feature keep /var/lib/bluetooth 2>&1) || { log "${e:-cannot keep /var/lib/bluetooth}"; sleep 60; exit 1; }
	secs=$(lidar-feature get bluetooth pair_seconds)
	# The name as a key-file value: a backslash would start an escape.
	# (bluetoothd also replaces %d and %h in it.)
	name=$(lidar-feature get bluetooth name | sed 's/\\/\\\\/g')
	mkdir -p /etc/bluetooth
	# Class: major Audio/Video, minor Loudspeaker (bluetoothd adds the
	# service bits). JustWorksRepairing: a phone that forgot the Echo can
	# pair again without first removing it here. ReconnectAttempts 0: no
	# reconnecting to a phone after a link loss, only the phone connects.
	cat > /etc/bluetooth/main.conf <<-EOF
	[General]
	Name = $name
	Class = 0x000414
	DiscoverableTimeout = $secs
	PairableTimeout = $secs
	JustWorksRepairing = always
	[Policy]
	AutoEnable = true
	ReconnectAttempts = 0
	EOF
	/usr/lib/bluetooth/bluetoothd -n 2>&1 | to_kmsg bluetoothd
	# the agent registered with the bluetoothd that ended: the daemon
	# starts again with the next one
	pkill -f 'lidar-bluetooth daemon'
	;;
bluealsa)
	wait_for 60 bluetoothd_up || { no_firmware; log "bluetoothd is not running"; sleep 10; exit 1; }
	# Alpine's bluealsa keeps its per-phone state under /usr/var/lib
	e=$(lidar-feature keep /var/lib/bluealsa 2>&1) || {
		log "${e:-cannot keep /var/lib/bluealsa}"
		sleep 60
		exit 1
	}
	mkdir -p /var/lib/bluealsa /usr/var/lib
	ln -sfn /var/lib/bluealsa /usr/var/lib/bluealsa
	# --a2dp-volume: the phone's volume is not applied to the samples here
	# by default (bluealsa-aplay decides, below)
	bluealsa -p a2dp-sink -p a2dp-source -c aac --a2dp-volume 2>&1 | to_kmsg bluealsa
	;;
aplay)
	wait_for 60 bluealsa_up || { no_firmware; log "bluealsa is not running"; sleep 10; exit 1; }
	# with the volume service, lidar-volume applies the phone's volume as
	# the system volume; without it, bluealsa scales the samples by it
	v=none
	lidar-feature enabled volume || { v=software; log "no volume service: the phone's volume scales the audio"; }
	bluealsa-aplay -D lidar_speaker --volume=$v 2>&1 | to_kmsg bluealsa-aplay
	;;
headphone-scan) headphone_scan ;;
headphone-pair) headphone_pair "$2" ;;
headphone-devices) headphone_devices ;;
headphone-volume-status) headphone_volume_status "$2" ;;
headphone-volume) headphone_volume_set "$2" "$3" ;;
headphone-mute) headphone_mute_set "$2" "$3" ;;
daemon) daemon ;;
pair)
	if [ ! -p $FIFO ] || ! pgrep -f 'lidar-bluetooth daemon' >/dev/null; then
		echo "lidar-bluetooth daemon is not running (lidar-feature enable bluetooth)" >&2
		exit 1
	fi
	case $2 in
	'') echo pair 1<> $FIFO ;;
	stop) echo stop 1<> $FIFO ;;
	*) echo "usage: lidar-bluetooth pair [stop]" >&2; exit 2 ;;
	esac
	;;
media) media "$2" "$3" ;;
status)
	if ! bluetoothd_up >/dev/null; then
		echo "bluetoothd: not running"
		exit 0
	fi
	if [ -e $PAIRING ]; then echo "pairing mode: on"; else echo "pairing mode: off"; fi
	for m in $(devices_of Connected); do
		echo "connected: $(name_of "$m")"
	done
	;;
devices)
	c=" $(devices_of Connected | tr '\n' ' ') "
	btctl devices Paired | while read -r d m name; do
		[ "$d" = Device ] || continue
		s=no; case $c in *" $m "*) s=yes ;; esac
		printf '%s\t%s\t%s\n' "$m" "$s" "$name"
	done
	;;
forget)
	case $2 in
	[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]) ;;
	*) echo "usage: lidar-bluetooth forget <address>" >&2; exit 2 ;;
	esac
	timeout 5 bluetoothctl remove "$2"
	;;
help|--help|-h)
	usage
	;;
*)
	usage >&2
	exit 2
	;;
esac
