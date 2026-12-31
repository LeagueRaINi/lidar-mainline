#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only

set -eu
umask 077

STATE=/var/lib/lidar-sendspin

lidar-feature keep "$STATE" || {
    echo "lidar-sendspin: persistent storage unavailable" > /dev/kmsg
    sleep 10
    exit 1
}

mkdir -p "$STATE/state"
chmod 700 "$STATE" "$STATE/state"

while [ ! -e /run/boot-done ]; do
    sleep 1
done

while ! ip -4 addr show dev wlan0 2>/dev/null |
    grep -q 'inet '; do
    sleep 1
done

while [ ! -S /run/dbus/system_bus_socket ]; do
    sleep 1
done

while ! dbus-send --system --print-reply \
    --dest=org.freedesktop.Avahi / \
    org.freedesktop.Avahi.Server.GetVersionString \
    >/dev/null 2>&1; do
    sleep 1
done

NAME="$(lidar-feature get sendspin name)"
NAME="${NAME:-lidar}"

XML_NAME="$(printf '%s' "$NAME" |
    sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')"

mkdir -p /etc/avahi/services

cat > /etc/avahi/services/lidar-sendspin.service.tmp <<XML
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
    <name>$XML_NAME</name>
    <service protocol="ipv4">
        <type>_sendspin._tcp</type>
        <port>8928</port>
        <txt-record>path=/sendspin</txt-record>
    </service>
</service-group>
XML

chmod 644 /etc/avahi/services/lidar-sendspin.service.tmp

mv /etc/avahi/services/lidar-sendspin.service.tmp \
   /etc/avahi/services/lidar-sendspin.service

DUCKING="$(lidar-feature get sendspin ducking)"
DUCKING_DB="$(lidar-feature get sendspin ducking_db)"

DUCKING="${DUCKING:-on}"
DUCKING_DB="${DUCKING_DB:-20}"

echo "lidar-sendspin: starting $NAME" > /dev/kmsg
echo "lidar-sendspin: ducking $DUCKING, $DUCKING_DB dB" > /dev/kmsg

exec /usr/bin/lidar-sendspin "$NAME" "$DUCKING" "$DUCKING_DB"
