#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only

umask 077

DIR=/var/lib/lidar-ssh
KEYS=$DIR/authorized_keys
HOSTKEY=$DIR/dropbear_ed25519_host_key
ENABLED=$DIR/enabled

child=

stop_server() {
    if [ -n "$child" ]; then
        kill "$child" 2>/dev/null || :
        wait "$child" 2>/dev/null || :
        child=
    fi
}

trap 'stop_server; exit 0' TERM INT
trap 'stop_server' EXIT

ready() {
    mountpoint -q /media/data &&
    mountpoint -q "$DIR" &&
    [ -f "$ENABLED" ] &&
    [ -s "$KEYS" ] &&
    [ -s "$HOSTKEY" ]
}

while :; do
    if mountpoint -q /media/data; then
        if ! mountpoint -q "$DIR"; then
            lidar-feature keep "$DIR" || {
                sleep 5
                continue
            }
        fi

        chmod 700 "$DIR"
    fi

    if ready; then
        if [ -z "$child" ] ||
           ! kill -0 "$child" 2>/dev/null; then

            stop_server

            mkdir -p /root/.ssh
            chmod 700 /root /root/.ssh
            chmod 600 "$KEYS" "$HOSTKEY"

            ln -sfn "$KEYS" /root/.ssh/authorized_keys

            echo "lidar-sshd: starting Dropbear" > /dev/kmsg

            /usr/sbin/dropbear \
                -F -E -s \
                -p 22 \
                -r "$HOSTKEY" &

            child=$!
        fi
    else
        stop_server
    fi

    sleep 2
done
