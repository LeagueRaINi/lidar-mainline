#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only

set -eu
umask 077

URL="$1"
DIR="$(mktemp -d /tmp/lidar-ha-tts.XXXXXX)"

trap 'rm -rf "$DIR"' EXIT
trap 'exit 1' INT TERM

wget -q -T 15 -O "$DIR/response.mp3" "$URL"

mpg123 --no-control -q \
    -w "$DIR/response.wav" "$DIR/response.mp3"

aplay -q -D lidar_speaker "$DIR/response.wav"
