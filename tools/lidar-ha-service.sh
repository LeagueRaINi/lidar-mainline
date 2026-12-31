#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only

set -eu
umask 077

STATE=/var/lib/lidar-ha

lidar-feature keep "$STATE" || {
    echo "lidar-ha: persistent storage unavailable" > /dev/kmsg
    sleep 10
    exit 1
}

chmod 700 "$STATE"

if [ ! -e "$STATE/network.json" ]; then
    printf '%s\n' '{"allow_background_internet":false}' \
        > "$STATE/network.json"
fi

while [ ! -e /run/boot-done ]; do
    sleep 1
done

while :; do
    ADDRESS="$(ip -4 addr show dev wlan0 2>/dev/null |
        awk '/inet / {
            split($2, a, "/")
            print a[1]
            exit
        }')"

    [ -n "$ADDRESS" ] && break
    sleep 1
done

while [ ! -p /run/lidar-ha.pcm ]; do
    sleep 1
done

NAME="$(lidar-feature get homeassistant name)"
PORT="$(lidar-feature get homeassistant port)"

NAME="${NAME:-lidar}"
PORT="${PORT:-6053}"

echo "lidar-ha: starting $NAME on $ADDRESS:$PORT" > /dev/kmsg

exec /usr/bin/lidar-ha "$NAME" "$PORT" "$ADDRESS"
