#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Supervise outgoing Bluetooth audio independently of the DSP.
# Losing the transport must never restore physical audio output.

TARGET=/run/lidar-bt-output.target
SOCKET=/run/lidar-bt-output.sock
STATUS=/run/lidar-bt-output.status
VOLSTORE=/var/lib/lidar-volume/bluetooth-v2
INITIAL_VOLUME=32

child=
failures=0
last_target=

log() {
	printf 'lidar-bt-supervisor: %s\n' "$*" > /dev/kmsg
}

status() {
	printf '%s\n' "$*" > "$STATUS.$$"
	mv "$STATUS.$$" "$STATUS"
}

valid_mac() {
	case $1 in
	[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f])
		return 0 ;;
	esac
	return 1
}

# Is this still the selected outgoing device?
selected() {
    [ "$(cat "$TARGET" 2>/dev/null |
        tr 'a-f' 'A-F')" = "$1" ]
}

# Locate the exact outgoing PCM.
output_pcm() {
    local dev
    dev=$(printf '%s' "$1" | tr : _)
    timeout 3 bluealsa-cli list-pcms 2>/dev/null |
        awk -v suffix="/dev_$dev/a2dpsrc/sink" '
            length($0) >= length(suffix) &&
            substr($0, length($0)-length(suffix)+1) == suffix {
                print
                exit
            }'
}

# Restore the independent per-device volume before opening the audio worker.
prepare_volume() (
    local mac path record v m extra info actual
    mac=$1
    exec 7>/run/lidar-bt-volume.lock
    flock -x 7 || exit 1
    path=$(output_pcm "$mac")
    [ -n "$path" ] && selected "$mac" || exit 1
    mountpoint -q /var/lib/lidar-volume || exit 1
    mkdir -p "$VOLSTORE" && chmod 700 "$VOLSTORE" || exit 1
    record="$VOLSTORE/$mac"
    v=; m=; extra=
    if [ -f "$record" ]; then
        read -r v m extra < "$record" || :
    fi
    case $v in 0|[1-9]|[1-9][0-9]|1[01][0-9]|12[0-7]) ;; *) v=$INITIAL_VOLUME; m=0 ;; esac
    case $m in 0|1) ;; *) v=$INITIAL_VOLUME; m=0 ;; esac
    [ -z "$extra" ] || { v=$INITIAL_VOLUME; m=0; }
    # No worker is running yet. Set volume before unmuting.
    timeout 3 bluealsa-cli volume "$path" "$v" "$v" >/dev/null 2>&1 || exit 1
    mute_value=false; [ "$m" = 0 ] || mute_value=true
    timeout 3 bluealsa-cli mute "$path" "$mute_value" "$mute_value" >/dev/null 2>&1 || exit 1
    info=$(timeout 3 bluealsa-cli info "$path" 2>/dev/null) || exit 1
    actual=$(printf '%s\n' "$info" | awk -v max="$v" -v muted="$mute_value" '
        /^Volume: L:/ && $3 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ && $3 <= max && $5 <= max { l=$3; r=$5; vol=1 }
        /^Muted: L:/ && $3 == muted && $5 == muted { ok=1 }
        END { if (!vol || !ok) exit 1; printf "%d\n", (l+r)/2+0.5 }') || exit 1
    selected "$mac" || exit 1
    (umask 077; printf '%s %s\n' "$actual" "$m" > "$record.new") &&
        fsync "$record.new" && mv "$record.new" "$record" && fsync "$VOLSTORE" || exit 1
)

disconnect_deselected() {
    selected "$1" && return 0
    log "disconnecting deselected output $1"
    timeout 5 bluetoothctl disconnect "$1" \
        >/dev/null 2>&1 || :
}

# Monotonic time, in whole seconds.
uptime_seconds() {
    local u
    read -r u _ < /proc/uptime
    printf '%s\n' "${u%.*}"
}

# Interruptible progressive reconnect backoff.
retry_wait() {
    local mac delay

    mac=$1

    case "$failures" in
        0) delay=2 ;;
        1) delay=5 ;;
        2) delay=10 ;;
        3) delay=20 ;;
        4) delay=30 ;;
        *) delay=60 ;;
    esac

    [ "$failures" -ge 5 ] ||
        failures=$((failures + 1))

    log "retry $mac in ${delay}s"

    while [ "$delay" -gt 0 ]; do
        selected "$mac" || return 0
        sleep 1
        delay=$((delay - 1))
    done
}

cleanup() {
	if [ -n "$child" ]; then
		kill "$child" 2>/dev/null
		wait "$child" 2>/dev/null
	fi
	rm -f "$SOCKET"
	status stopped
	exit 0
}

trap cleanup INT TERM

status idle

while :; do
	if [ ! -e "$TARGET" ]; then
		failures=0
		last_target=
		status idle
		sleep 1
		continue
	fi

	mac=$(cat "$TARGET" 2>/dev/null)

	if ! valid_mac "$mac"; then
		status invalid-target
		sleep 3
		continue
	fi

	mac=$(printf '%s' "$mac" | tr 'a-f' 'A-F')

	if [ "$mac" != "$last_target" ]; then
		failures=0
		last_target=$mac
	fi

	if [ ! -e /run/lidar-dsp/ready ]; then
		status waiting-dsp
		sleep 2
		continue
	fi

	if ! bluealsa-cli status >/dev/null 2>&1; then
		status waiting-bluealsa
		sleep 2
		continue
	fi

	info=$(timeout 3 bluetoothctl info "$mac" 2>/dev/null)

	if ! printf '%s\n' "$info" | grep -q 'Trusted: yes'; then
		status "not-trusted $mac"
		sleep 5
		continue
	fi

	pcm="dev_$(printf '%s' "$mac" | tr : _)"

	if ! bluealsa-cli list-pcms 2>/dev/null |
		grep -q "/$pcm/a2dpsrc/sink$"; then

		status "connecting $mac"

		timeout 12 bluetoothctl connect "$mac" \
			>/dev/null 2>&1

		sleep 2

		if ! bluealsa-cli list-pcms 2>/dev/null |
			grep -q "/$pcm/a2dpsrc/sink$"; then
			disconnect_deselected "$mac"
			status "disconnected $mac"
			retry_wait "$mac"
			continue
		fi
	fi

	# Selection may have changed during connection.
	if ! selected "$mac"; then
		disconnect_deselected "$mac"
		continue
	fi

	status "initializing-volume $mac"
	if ! prepare_volume "$mac"; then
		disconnect_deselected "$mac"
		status "waiting-volume $mac"
		retry_wait "$mac"
		continue
	fi

	status "starting $mac"
	log "starting playback worker for $mac"

	/usr/bin/lidar-bt-output "$mac" &
	child=$!
	playing_since=

	while kill -0 "$child" 2>/dev/null; do
		if [ "$(cat "$TARGET" 2>/dev/null |
			tr 'a-f' 'A-F')" != "$mac" ]; then
			kill "$child" 2>/dev/null
			break
		fi

		if [ ! -e /run/lidar-dsp/ready ]; then
			kill "$child" 2>/dev/null
			break
		fi

		if [ -S "$SOCKET" ]; then
			status "playing $mac"

			now=$(uptime_seconds)
			[ -n "$playing_since" ] ||
				playing_since=$now

			if [ "$((now - playing_since))" -ge 30 ]; then
				failures=0
			fi
		else
			playing_since=
		fi

		sleep 1
	done

	wait "$child" 2>/dev/null
	child=
	rm -f "$SOCKET"

	disconnect_deselected "$mac"

	if selected "$mac"; then
		status retrying
		retry_wait "$mac"
	fi
done
