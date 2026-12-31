#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# System volume for the Echo speaker: one level and a mute flag, applied to
# the codec's PCM Playback Volume (0.5 dB steps). Every source of volume
# changes feeds the same state:
#   - a Bluetooth phone's volume (AVRCP absolute volume, through
#     lidar-bluetooth: "bt <0-127>"), which also hears back;
#   - an AirPlay sender's volume (through lidar-airplay: "airplay <dB>",
#     -30 to 0, -144 muted), which also hears back while its session runs;
#   - the volume buttons (hold to repeat; a short tone at the new level);
#   - this command.
#
# The level runs from 0 (silent: muted like the mute flag, since the codec's
# lowest step, -63.5 dB, is still audible) to the safety cap set by
# "lidar-feature set volume max_attenuation <dB>".
#
# With the speaker tuning (dsp feature) the volume is applied by lidar-dsp,
# before its EQ and compressor as on stock: lidar-volume writes the level to
# /run/lidar-dsp/volume and, once lidar-dsp reports that its output runs,
# parks the codec at the safety cap. Until then the codec keeps the level
# too, so a missing DSP can only make the speaker quieter, never louder.
#
# The speaker output is held open by a silent stream (volume keepalive), as
# on stock: every start and stop of the codec stream clicks, either through
# the DAC clocks stopping or through the amplifier's mute pin.
#
# Usage: lidar-volume daemon
#        lidar-volume get
#        lidar-volume set <percent> | up | down | mute | unmute | toggle
CODEC=amazonlidar
RUN=/run/lidar-volume
FIFO=$RUN.fifo
PERSIST=/var/lib/lidar-volume/state
SAVE_QUIET=1000       # 10 seconds without changes
SAVE_INTERVAL=6000    # minimum 60 seconds between writes

RING_FIFO=/run/lidar-ring.fifo	# lidar-ring draws the volume arc
STEP=6		# volume buttons: 3 dB per press
REPEAT_DELAY=0.4	# held button: first repeat after this many seconds,
REPEAT_EVERY=0.15	# then one step every this many seconds
TONE=/usr/share/lidar/volume-tone.wav
DSP=/run/lidar-dsp
ECHO=150	# centiseconds a phone's or sender's events after a write count as its echo
AIRPLAY=/run/lidar-airplay	# its "active" file: a session runs

a=$(lidar-feature get volume max_attenuation 2>/dev/null)
VMAX=$((127 - 2 * ${a:-20}))

now_cs() { # uptime in centiseconds
	read -r u _ < /proc/uptime
	echo $(( ${u%.*} * 100 + 1${u#*.} - 100 ))
}

# Codec output, and the copies of the Bluetooth phone and the AirPlay sender
# so their sliders follow changes made here. Equal values are not written
# again; a change that came from the phone (sender) does not go back to it.
# The phone answers a write with its own rounding of it (an iPhone to 16
# steps), and so does an AirPlay sender: for ECHO centiseconds after a
# write, its events are taken as that echo and ignored. "show" puts the
# volume on the LED ring.

# Restore the exact codec level and mute state.
restore_volume() {
    [ "$restore_on" = on ] || return 0
    [ -r "$PERSIST" ] || return 0

    read -r saved_l saved_m extra < "$PERSIST" || return 0

    case "$saved_l" in
        '' | *[!0-9]* | 0?*) return 0 ;;
    esac

    case "$saved_m" in
        0 | 1) ;;
        *) return 0 ;;
    esac

    [ -z "$extra" ] || return 0
    [ "$saved_l" -le 127 ] || return 0

    level=$(clamp "$saved_l")
    mute=$saved_m
}

# Record actual changes without touching persistent storage.
volume_changed() {
    current="$level $mute"

    if [ "$current" != "$observed_state" ]; then
        observed_state="$current"
        changed_at=$(now_cs)
    fi
}

# Called periodically by the existing event loop.
save_volume() {
    [ "$restore_on" = on ] || return 0
    [ "$observed_state" != "$saved_state" ] || return 0

    now=$(now_cs)

    # Mute transitions must survive immediate power cycling.
    # Only ordinary volume changes are subject to write throttling.
    if [ "${observed_state##* }" = "${saved_state##* }" ]; then
        [ "$((now - changed_at))" -ge "$SAVE_QUIET" ] ||
            return 0

        [ "$((now - saved_at))" -ge "$SAVE_INTERVAL" ] ||
            return 0
    fi

    [ -d /var/lib/lidar-volume ] || return 0

    if (umask 077; printf '%s\n' "$observed_state" > "$PERSIST.new") &&
        fsync "$PERSIST.new" &&
        mv "$PERSIST.new" "$PERSIST" &&
        fsync "${PERSIST%/*}"
    then
        saved_state="$observed_state"
        saved_at=$now
    fi
}

# Publish speaker silence separately from volume overlays.
speaker_status() {
    speaker_silent=$mute
    [ "$level" = 0 ] && speaker_silent=1

    [ "$speaker_silent" = "$speaker_sent" ] && return 0

    if [ -z "$ring_open" ]; then
        [ -p "$RING_FIFO" ] || return 0
        exec 4<> "$RING_FIFO"
        ring_open=1
    fi

    if echo "speaker $speaker_silent" >&4; then
        speaker_sent=$speaker_silent
    fi
}

# The speaker variables remain independent of Bluetooth.
BT_TARGET=/run/lidar-bt-output.target

bt_active() {
    [ -e "$BT_TARGET" ]
}

bt_selected_mac() {
    tr 'a-f' 'A-F' < "$BT_TARGET" 2>/dev/null
}

bt_selected_pcm() {
    local dev
    dev=$(printf '%s' "$1" | tr : _)

    timeout 2 bluealsa-cli list-pcms 2>/dev/null |
        awk -v suffix="/dev_$dev/a2dpsrc/sink" '
            length($0) >= length(suffix) &&
            substr($0, length($0)-length(suffix)+1) == suffix {
                print
                exit
            }'
}

# Atomic publication: readers never see a partially written state.
publish_state() {
    local state
    state="$1 $2 $3"

    [ "$state" = "$published_state" ] && return 0

    printf '%s\n' "$state" > "$RUN.state.new" &&
        mv "$RUN.state.new" "$RUN.state" || return 1

    published_state=$state
}

# Query the actual output volume, including physical headset changes.
bt_read_volume() {
    # Serialize observation with supervisor restoration. Do not capture a
    # pre-initialization value from BlueALSA during connection setup.
    bt_poll_locked 7>/run/lidar-bt-volume.lock
}

bt_poll_locked() {
    flock -n 7 || return 1
    bt_read_volume_locked
}

bt_read_volume_locked() {

    local mac pcm info state

    mac=$(bt_selected_mac)
    [ -n "$mac" ] || return 1

    [ -S /run/lidar-bt-output.sock ] &&
        [ "$(cat /run/lidar-bt-output.status 2>/dev/null)" = "playing $mac" ] || return 1
    pcm=$(bt_selected_pcm "$mac")
    [ -n "$pcm" ] || return 1

    info=$(timeout 2 bluealsa-cli info "$pcm" 2>/dev/null) ||
        return 1

    state=$(printf '%s\n' "$info" | awk '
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
                muted=($3=="true" && $5=="true")
                mute=1
            }
        }
        END {
            if (!volume || !mute) exit 1
            printf "%d %d\n", (l+r)/2+0.5, muted
        }') || return 1

    [ "$(bt_selected_mac)" = "$mac" ] || return 1

    bt_level=${state% *}
    bt_mute=${state#* }
    bt_pcm=$pcm
    bt_mac=$mac

    # Save changed values only, including changes made on the headset.
    # The independent record is not touched by older firmware.
    local record old
    record=/var/lib/lidar-volume/bluetooth-v2/$mac
    if [ -S /run/lidar-bt-output.sock ] &&
       [ "$(cat /run/lidar-bt-output.status 2>/dev/null)" = "playing $mac" ] &&
       [ "$(bt_selected_mac)" = "$mac" ] &&
       mountpoint -q /var/lib/lidar-volume && [ -f "$record" ]; then
        old=$(cat "$record" 2>/dev/null)
        if [ "$old" != "$state" ]; then
            (umask 077; printf '%s\n' "$state" > "$record.new") &&
                fsync "$record.new" && mv "$record.new" "$record" &&
                fsync "${record%/*}" || return 1
        fi
    fi
    return 0
}

publish_active() {
    if bt_active; then
        if bt_read_volume; then
            publish_state "$bt_level" "$bt_mute" 127
        elif [ "$(bt_selected_mac)" = "$bt_mac" ] &&
             [ -n "$bt_level" ]; then
            # Retain the last known volume while reconnecting.
            publish_state "$bt_level" "$bt_mute" 127
        else
            # Unknown device volume: do not advertise speaker gain.
            publish_state 0 1 127
        fi
    else
        publish_state "$level" "$mute" "$VMAX"
    fi
}

bt_show() {
    opts
    [ "$ring_on" = on ] || return 0

    if [ -z "$ring_open" ]; then
        [ -p "$RING_FIFO" ] || return 0
        exec 4<> "$RING_FIFO"
        ring_open=1
    fi

    echo "volume $bt_level $bt_mute 127" >&4
}

# Consume remote volume commands while Bluetooth is selected.
# Never let a failed Bluetooth command modify the speaker level.
bt_command() {
    bt_command_locked "$@" 7>/run/lidar-bt-volume.lock
}

bt_command_locked() {
    timeout 3 flock -x 7 || return 1
    local cmd arg v m

    cmd=$1
    arg=$2

    bt_read_volume_locked || return 1

    v=$bt_level
    m=$bt_mute

    case "$cmd" in
        set)
            case "$arg" in
                ''|*[!0-9]*|0?*) return 1 ;;
            esac
            [ "$arg" -le 100 ] || return 1
            v=$(( (arg * 127 + 50) / 100 ))
            ;;
        up)
            v=$((v + STEP))
            m=0
            ;;
        down)
            v=$((v - STEP))
            m=0
            ;;
        mute)   m=1 ;;
        unmute) m=0 ;;
        toggle) m=$((1 - m)) ;;
        bt)
            [ "$(now_cs)" -lt "$bt_echo" ] && return 0
            case "$arg" in
                ''|*[!0-9]*|0?*) return 1 ;;
            esac
            [ "$arg" -le 127 ] || return 1
            v=$arg
            m=0
            ;;
        airplay)
            [ "$(now_cs)" -lt "$ap_echo" ] && return 0
            case "$arg" in
                -144|-144.*) m=1 ;;
                *)
                    v=$(awk -v v="$arg" 'BEGIN {
                        if (v !~ /^-?[0-9]+(\.[0-9]*)?$/)
                            exit 1
                        if (v < -30) v=-30
                        if (v > 0) v=0
                        printf "%d\n", (v+30)*127/30+0.5
                    }') || return 1
                    m=0
                    ;;
            esac
            ;;
        *) return 1 ;;
    esac

    [ "$v" -lt 0 ] && v=0
    [ "$v" -gt 127 ] && v=127

    [ "$(bt_selected_mac)" = "$bt_mac" ] || return 1

    if [ "$v" != "$bt_level" ]; then
        timeout 2 bluealsa-cli volume "$bt_pcm" "$v" "$v" \
            >/dev/null 2>&1 || return 1
    fi

    if [ "$m" != "$bt_mute" ]; then
        if [ "$m" = 1 ]; then
            timeout 2 bluealsa-cli mute "$bt_pcm" true true \
                >/dev/null 2>&1 || return 1
        else
            timeout 2 bluealsa-cli mute "$bt_pcm" false false \
                >/dev/null 2>&1 || return 1
        fi
    fi

    if bt_read_volume_locked; then
        publish_state "$bt_level" "$bt_mute" 127
        bt_show
    fi

    return 0
}

# Poll the active output without writing persistent speaker state.
poll_active() {
    local now

    now=$(now_cs)
    [ "$now" -ge "${next_active_poll:-0}" ] || return 0

    next_active_poll=$((now + 100))
    publish_active
}

apply() {
	# Level 0 is silence: the codec's lowest step is -63.5 dB, still audible,
	# so it counts as muted (the state keeps the level and the mute flag)
	silent=$mute; [ "$level" = 0 ] && silent=1
	c=$level
	[ "$silent" = 1 ] && c=0
	if [ -e $DSP/active ]; then
		awk -v l="$level" -v m="$VMAX" -v u="$silent" \
			'BEGIN { printf "%.1f %.1f %d\n", (l - 127) / 2, (l - m) / 2, u }' > $DSP/volume.new &&
			mv $DSP/volume.new $DSP/volume
		# a lidar-dsp killed without cleanup leaves ready behind
		[ -e $DSP/ready ] && pidof lidar-dsp >/dev/null && c=$VMAX
	fi
	amixer -q -c $CODEC cset name='PCM Playback Volume' "$c,$c"
	# Without lidar-dsp muting the samples, silence takes the output
	# drivers' mute (DAC to line out and headphone driver, both feed the
	# amplifier); written only when it changes
	d=on
	[ "$silent" = 1 ] && [ "$c" = 0 ] && d=off
	if [ "$d" != "$drivers" ]; then
		amixer -q -c $CODEC cset name='LO DAC Playback Switch' "$d,$d"
		amixer -q -c $CODEC cset name='HP DAC Playback Switch' "$d,$d"
		drivers=$d
	fi
	# the phone has no mute: only the level goes there
	if ! bt_active && [ -z "$from_bt" ] && pidof bluealsa >/dev/null; then
		v=$(( (level * 127 + VMAX / 2) / VMAX ))
		for p in $(bluealsa-cli list-pcms 2>/dev/null); do
			case $p in */a2dpsnk/source) ;; *) continue ;; esac
			bluealsa-cli volume "$p" 2>/dev/null | grep -q "L: $v R: $v" && continue
			bluealsa-cli volume "$p" "$v" 2>/dev/null
			bt_echo=$(( $(now_cs) + ECHO ))
		done
	fi
	# the AirPlay sender's slider, while a session runs (shairport-sync's
	# D-Bus interface); a change while none runs goes there when the next
	# one starts ("airplay-active"), if a sender has been heard before
	if ! bt_active && [ -z "$from_ap" ] && [ -d $AIRPLAY ]; then
		v=$(ap_value)
		if [ "$v" != "$ap_sent" ]; then
			if [ -e $AIRPLAY/active ]; then ap_push "$v"; elif [ -n "$ap_sent" ]; then ap_dirty=1; fi
		fi
	fi
	publish_active
	speaker_status
	volume_changed
	[ "$1" = show ] && show
}

# The sender's volume for the state: -144 (muted) while muted, otherwise
# -30 dB at level 0 (silent) to 0 dB at the cap
ap_value() {
	if [ "$mute" = 1 ]; then echo -144.00
	else awk -v l="$level" -v m="$VMAX" 'BEGIN { printf "%.2f\n", 30 * l / m - 30 }'; fi
}

ap_push() { # value
	dbus-send --system --type=method_call --dest=org.gnome.ShairportSync /org/gnome/ShairportSync \
		org.gnome.ShairportSync.RemoteControl.SetAirplayVolume double:"$1" 2>/dev/null &&
		ap_sent=$1 && ap_dirty= && ap_echo=$(( $(now_cs) + ECHO ))
}

# The ring belongs to lidar-ring (the ring service); its FIFO is opened
# read-write once it exists, so a write never blocks.
# volume ring and volume sound, read again whenever lidar.conf changed:
# they apply at once (lidar-feature's live settings)
opts() {
	# mtime and inode: lidar-feature replaces the file, so two changes
	# within one second still differ
	m=$(stat -L -c '%Y %i' /etc/lidar.conf 2>/dev/null)
	[ "$m" = "$opts_m" ] && return
	opts_m=$m
	ring_on=$(lidar-feature get volume ring 2>/dev/null)
	sound_on=$(lidar-feature get volume sound 2>/dev/null)
}

show() {
	opts
	[ "$ring_on" = on ] || return
	if [ -z "$ring_open" ]; then
		[ -p $RING_FIFO ] || return
		exec 4<> $RING_FIFO
		ring_open=1
	fi
	echo "volume $level $mute $VMAX" >&4
}

clamp() { # value -> 0..VMAX
	if [ "$1" -lt 0 ]; then echo 0
	elif [ "$1" -gt $VMAX ]; then echo $VMAX
	else echo "$1"; fi
}

# A physical volume press restores the internal speaker,
# whether the Bluetooth transport is connected or not.
# Consume the press, including a failed route change.
recover_bt_output() {
    local target=/run/lidar-bt-output.target

    [ -e "$target" ] || return 1

    if lidar-feature set speaker output speaker >/dev/null 2>&1 &&
        [ ! -e "$target" ]; then
        printf '%s\n' \
            'lidar-volume: physical button restored speaker output' \
            > /dev/kmsg

        # Notify the main volume daemon of the route change.
        echo refresh >&3
    else
        printf '%s\n' \
            'lidar-volume: speaker recovery failed' > /dev/kmsg
    fi

    return 0
}

# Volume buttons: a single press changes speaker volume or restores the
# speaker from Bluetooth. Both buttons within 150 ms toggle Bluetooth.
# Individual holds repeat; chord holds are consumed until both keys
# are released. Feedback tones retain the normal speaker behaviour.
buttons() {
	ev=$(awk '/^N: Name="gpio-keys"/ { k = 1 } k && /^H: / {
		for (i = 1; i <= NF; i++) if ($i ~ /^event/) print $i; exit }' /proc/bus/input/devices)
	[ -n "$ev" ] || return

	evtest "/dev/input/$ev" 2>/dev/null | {
		rp=
		held=
		pending=
		deadline=0
		up_pressed=0
		down_pressed=0
		chord=0

		stop() {
			[ -n "$rp" ] && kill "$rp" 2>/dev/null && wait "$rp" 2>/dev/null
			rp=
			held=
		}

		hold() {
			stop
			(sleep $REPEAT_DELAY
			 while :; do echo "$1" >&3; sleep $REPEAT_EVERY; done) &
			rp=$!
			held=$1
		}

		# Normal single-button operation.
		single_press() {
			stop
			if ! recover_bt_output; then
				echo "$1 tone" >&3
				hold "$1"
			fi
		}

		# Both buttons: toggle the last selected Bluetooth output.
		# Validate remembered Bluetooth addresses.
		valid_output_mac() {
			case "$1" in
			[0-9A-F][0-9A-F]:[0-9A-F][0-9A-F]:[0-9A-F][0-9A-F]:[0-9A-F][0-9A-F]:[0-9A-F][0-9A-F]:[0-9A-F][0-9A-F])
				return 0 ;;
			esac
			return 1
		}

		# An outgoing PCM indicates an established audio transport.
		output_available() {
			local path
			path=$(bt_selected_pcm "$1")
			[ -n "$path" ]
		}

		# Restrict selection to trusted, bonded audio sinks.
		output_eligible() {
			local info

			valid_output_mac "$1" || return 1

			info=$(timeout 2 bluetoothctl info "$1" \
				2>/dev/null) || return 1

			printf '%s\n' "$info" |
				grep -q 'Bonded: yes' || return 1

			printf '%s\n' "$info" |
				grep -q 'Trusted: yes' || return 1

			printf '%s\n' "$info" |
				grep -qi '0000110b-0000-1000-8000-00805f9b34fb'
		}

		# Abort if another control has changed the output.
		probe_allowed() {
			[ ! -e /run/lidar-bt-output.target ] &&
			[ "$(lidar-feature get speaker output)" = "$original_output" ]
		}

		# Attempt only the remote Audio Sink profile.
		try_output() {
			local mac="$1"

			probe_allowed || return 1
			output_eligible "$mac" || return 1

			output_available "$mac" && return 0

			printf '%s\n' \
				"lidar-volume: probing Bluetooth output $mac" \
				> /dev/kmsg

			timeout 5 bluetoothctl --timeout 4 connect "$mac" \
				0000110b-0000-1000-8000-00805f9b34fb \
				>/dev/null 2>&1 || :

			probe_allowed || return 1
			output_available "$mac" && return 0

			sleep 1

			probe_allowed || return 1
			output_available "$mac"
		}

		# Commit only an established outgoing audio connection.
		select_output() {
			local mac="$1"

			probe_allowed || return 1
			output_available "$mac" || return 1

			lidar-feature set bluetooth headphones "$mac" \
				>/dev/null 2>&1 || return 1

			probe_allowed || return 1

			lidar-feature set speaker output bluetooth \
				>/dev/null 2>&1 || return 1

			[ -e /run/lidar-bt-output.target ] || return 1

			printf '%s\n' \
				"lidar-volume: physical chord selected Bluetooth $mac" \
				> /dev/kmsg

			echo refresh >&3
		}

		find_output() (
			# One selection attempt at a time.
			exec 9>/run/lidar-bt-select.lock
			flock -n 9 || exit 0

			original_output=$(lidar-feature get speaker output)
			probe_allowed || exit 0

			last=$(lidar-feature get bluetooth headphones \
				2>/dev/null | tr 'a-f' 'A-F')

			deadline=$(( $(now_cs) + 2000 ))

			# Priority 1: the most recently selected device.
			if valid_output_mac "$last"; then
				if try_output "$last" &&
				   select_output "$last"; then
					exit 0
				fi
			fi

			probe_allowed || exit 0

			# The existing backend enumerates bonded audio sinks.
			devices=$(timeout 5 lidar-bluetooth headphone-devices \
				2>/dev/null |
				awk '{ print toupper($1) }')

			# Priority 2: another established audio connection.
			for mac in $devices; do
				probe_allowed || exit 0
				[ "$mac" = "$last" ] && continue

				if output_eligible "$mac" &&
				   output_available "$mac" &&
				   select_output "$mac"; then
					exit 0
				fi
			done

			# Priority 3: other remembered, reachable audio sinks.
			for mac in $devices; do
				probe_allowed || exit 0
				[ "$mac" = "$last" ] && continue
				[ "$(now_cs)" -lt "$deadline" ] || break

				if try_output "$mac" &&
				   select_output "$mac"; then
					exit 0
				fi
			done

			printf '%s\n' \
				'lidar-volume: no available remembered Bluetooth output' \
				> /dev/kmsg

			# Leave the original output unchanged.
		)

		# Both buttons toggle the best available remembered output.
		toggle_output() {
			stop

			if recover_bt_output; then
				return 0
			fi

			find_output &
		}

		commit_pending() {
			[ -n "$pending" ] || return 0
			direction=$pending
			pending=
			single_press "$direction"
		}

		press() {
			[ "$chord" = 0 ] || return 0

			if [ -n "$pending" ]; then
				if [ "$pending" != "$1" ]; then
					pending=
					chord=1
					toggle_output
				fi
				return 0
			fi

			# Wait 150 ms for the other button.
			pending=$1
			deadline=$(( $(now_cs) + 15 ))
		}

		release() {
			if [ "$chord" = 1 ]; then
				# A chord is consumed until both keys are up.
				if [ "$up_pressed" = 0 ] &&
				   [ "$down_pressed" = 0 ]; then
					chord=0
				fi
				return 0
			fi

			# A very short tap still changes volume.
			if [ "$pending" = "$1" ]; then
				commit_pending
			fi

			if [ "$held" = "$1" ]; then
				stop
				echo "tone" >&3
			fi
		}

		while :; do
			if [ -n "$pending" ]; then
				remaining=$((deadline - $(now_cs)))

				if [ "$remaining" -le 0 ]; then
					commit_pending
					continue
				fi

				wait_time=$(printf '0.%02d' "$remaining")

				if ! read -r -t "$wait_time" line; then
					commit_pending
					continue
				fi

				if [ "$(now_cs)" -ge "$deadline" ]; then
					commit_pending
				fi
			else
				read -r line || break
			fi

			case $line in
			*KEY_VOLUMEUP*'value 1'*)
				up_pressed=1
				press up ;;
			*KEY_VOLUMEDOWN*'value 1'*)
				down_pressed=1
				press down ;;
			*KEY_VOLUMEUP*'value 0'*)
				up_pressed=0
				release up ;;
			*KEY_VOLUMEDOWN*'value 0'*)
				down_pressed=0
				release down ;;
			esac
		done

		stop
	}
}

# Short feedback tone at the current volume. A tone still playing is not cut
# off (that clicks); the new one is skipped. If the codec output is closed
# (volume keepalive off), 600 ms of silence go first: the amplifier only
# unmutes 500 ms after the DAC starts, and would otherwise chop the tone.
tone() {
	opts
	[ "$sound_on" = on ] && [ "$mute" = 0 ] && [ -r $TONE ] || return
	[ -n "$tp" ] && kill -0 "$tp" 2>/dev/null && return
	# viz_until after aplay: it can take a moment to start, and the sound
	# then ends later than its length says
	if grep -qs closed /proc/asound/$CODEC/pcm0p/sub0/status; then
		viz_quiet $TONE 0.6
		{ { head -c 115200 /dev/zero; tail -c +45 $TONE; } |
			aplay -q -D lidar_speaker -t raw -f S16_LE -c 2 -r 48000 2>/dev/null; viz_until 0.6; } &
	else
		viz_quiet $TONE 0
		{ aplay -q -D lidar_speaker $TONE 2>/dev/null; viz_until 0.6; } &
	fi
	tp=$!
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

keepalive() { # silence into dmix holds the codec output open
	while :; do
		aplay -q -D lidar_speaker -t raw -f S16_LE -c 2 -r 48000 /dev/zero 2>/dev/null
		sleep 1
	done
}

# Producers write to fd 3, inherited from the daemon: if a daemon dies, its
# leftover producers write into its own FIFO handle, never into a new
# daemon's. On TERM the whole process group goes.
daemon() {
	[ -p $FIFO ] || mkfifo $FIFO || exit 1
	exec 3<> $FIFO
	opts_m=unread	# stat never prints this: the first call always reads
	opts
	ring_open=
	tp=
	last_tone=
	p=$(lidar-feature get volume initial 2>/dev/null)
	level=$(clamp $(( (${p:-30} * VMAX + 50) / 100 )))

	mute=0

	restore_on=$(lidar-feature get volume restore_last 2>/dev/null)
	restore_on=${restore_on:-on}

	restore_volume

	observed_state="$level $mute"
	saved_state="$observed_state"
	changed_at=$(now_cs)
	saved_at=$changed_at

	published_state=
	bt_mac=
	bt_level=
	bt_mute=
	next_active_poll=0

	bt_echo=0
	ap_echo=0
	ap_sent=
	ap_dirty=
	apply
	buttons &
	[ "$(lidar-feature get volume keepalive 2>/dev/null)" = off ] || keepalive &
	trap 'trap "" TERM; kill 0; exit' INT TERM

	while :; do
		poll_active

		if ! read -r -t 1 cmd arg <&3; then
			save_volume
			continue
		fi

		if bt_active; then
			case $cmd in
			up|down|set|mute|unmute|toggle|bt|airplay)
				bt_command "$cmd" "$arg" ||
					printf '%s\n' 'lidar-volume: Bluetooth volume unavailable' > /dev/kmsg
				continue ;;
			tone|airplay-active)
				continue ;;
			esac
		fi

		case $cmd in
		up) level=$(clamp $((level + STEP))); mute=0; apply show ;;
		down) level=$(clamp $((level - STEP))); mute=0; apply show ;;
		set) level=$(clamp $(( (arg * VMAX + 50) / 100 ))); apply show ;;
		mute) mute=1; apply show ;;
		unmute) mute=0; apply show ;;
		toggle) mute=$((1 - mute)); apply show ;;
		bt)	# the phone's volume, 0-127 (lidar-bluetooth)
			[ "$(now_cs)" -lt "$bt_echo" ] && continue
			case $arg in '' | *[!0-9]*) continue ;; esac
			[ "$arg" -le 127 ] || continue
			level=$(clamp $(( (arg * VMAX + 63) / 127 ))); mute=0
			from_bt=1; apply show; from_bt= ;;
		airplay)	# the AirPlay sender's volume in dB, -144 muted (lidar-airplay)
			[ "$(now_cs)" -lt "$ap_echo" ] && continue
			case $arg in
			-144 | -144.*) mute=1 ;;	# the level stays for unmuting
			*)	l=$(awk -v v="$arg" -v m="$VMAX" 'BEGIN {
					if (v !~ /^-?[0-9]+(\.[0-9]*)?$/) exit 1
					v += 0; if (v < -30) v = -30; if (v > 0) v = 0
					printf "%d\n", (v + 30) * m / 30 + 0.5 }') || continue
				level=$(clamp "$l"); mute=0 ;;
			esac
			ap_sent=$(ap_value); ap_dirty=
			from_ap=1; apply show; from_ap= ;;
		airplay-active)	# a session started: what changed here since goes there
			[ -n "$ap_dirty" ] && ap_push "$(ap_value)" ;;
		refresh) apply ;;	# lidar-dsp started or stopped
		tone)	# release: only if a hold moved the level since the press
			[ "$level" != "$last_tone" ] && tone && last_tone=$level ;;
		esac
		# a press: tone right away at the new level
		if [ "$arg" = tone ]; then tone; last_tone=$level; fi
		save_volume
	done
}

send() {
	[ -p $FIFO ] || { echo "lidar-volume daemon is not running (lidar-feature enable volume)" >&2; exit 1; }
	echo "$*" > $FIFO
}

case $1 in
daemon) daemon ;;
get)
	[ -f $RUN.state ] || { echo "lidar-volume daemon is not running" >&2; exit 1; }
	read -r level mute vmax < $RUN.state
    if [ -e "$BT_TARGET" ]; then
        echo "volume $(( (level * 100 + vmax / 2) / vmax ))% (Bluetooth $level of $vmax)$([ "$mute" = 1 ] && echo ", muted")"
        exit 0
    fi
	db=$(awk -v l="$level" 'BEGIN { printf "%.1f", (l - 127) / 2 }')
	echo "volume $(( (level * 100 + vmax / 2) / vmax ))% (codec $level of $vmax, $db dB)$([ "$mute" = 1 ] && echo ", muted")"
	;;
set)
	case $2 in '' | *[!0-9]* | 0?*) echo "usage: lidar-volume set <0-100>" >&2; exit 2 ;; esac
	[ "$2" -le 100 ] || { echo "usage: lidar-volume set <0-100>" >&2; exit 2; }
	send set "$2"
	;;
up | down | mute | unmute | toggle) send "$1" ;;
*)
	sed -n '3,29p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
