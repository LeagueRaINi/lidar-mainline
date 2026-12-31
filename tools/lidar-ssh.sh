#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only

set -eu
umask 077

DIR=/var/lib/lidar-ssh
KEYS=$DIR/authorized_keys
HOSTKEY=$DIR/dropbear_ed25519_host_key
ENABLED=$DIR/enabled

die() {
    echo "lidar-ssh: $*" >&2
    exit 1
}

require_console() {
    terminal=$(tty 2>/dev/null) || terminal=
    [ "$terminal" = /dev/ttyGS0 ] ||
        die "Physical USB serial console required"
}

prepare() {
    mountpoint -q /media/data ||
        die "Persistent data partition required"

    lidar-feature keep "$DIR" ||
        die "Cannot mount persistent SSH storage"

    mountpoint -q "$DIR" ||
        die "SSH storage is not persistent"

    chmod 700 "$DIR"

    mkdir -p /root/.ssh
    chmod 700 /root /root/.ssh

    [ -f "$KEYS" ] || touch "$KEYS"
    chmod 600 "$KEYS"

    ln -sfn "$KEYS" /root/.ssh/authorized_keys
}

add_key() {
    echo "Paste one SSH public key:"
    IFS= read -r key || die "No key received"

    # Accept plain public keys, not authorized_keys options.
    type=$(printf '%s\n' "$key" | awk '{print $1}')
    blob=$(printf '%s\n' "$key" | awk '{print $2}')

    case "$type" in
        ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|\
        ecdsa-sha2-nistp384|ecdsa-sha2-nistp521)
            ;;
        *)
            die "Unsupported public key type"
            ;;
    esac

    case "$blob" in
        ''|*[!A-Za-z0-9+/=]*)
            die "Invalid public key encoding"
            ;;
    esac

    printf '%s' "$blob" | base64 -d >/dev/null 2>&1 ||
        die "Invalid base64 key data"

    if awk -v t="$type" -v b="$blob" \
        '$1 == t && $2 == b { found=1 }
         END { exit !found }' "$KEYS"; then
        echo "Key already installed"
        return
    fi

    printf '%s\n' "$key" >> "$KEYS"
    sync
    echo "Public key installed"
}

status() {
    if ! mountpoint -q /media/data; then
        echo "storage=unavailable"
        echo "enabled=no"
        return
    fi

    echo "storage=persistent"

    if [ -f "$ENABLED" ]; then
        echo "enabled=yes"
    else
        echo "enabled=no"
    fi

    if [ -s "$KEYS" ]; then
        echo "keys=$(wc -l < "$KEYS")"
    else
        echo "keys=0"
    fi

    if [ -e "$HOSTKEY" ]; then
        echo "hostkey=present"
    else
        echo "hostkey=absent"
    fi

    if pidof dropbear >/dev/null 2>&1; then
        echo "running=yes"
    else
        echo "running=no"
    fi
}

case "${1:-}" in
    status)
        status
        ;;

    add-key)
        require_console
        prepare
        add_key
        ;;

    list-keys)
        require_console
        prepare
        cat "$KEYS"
        ;;

    enable)
        require_console
        prepare

        [ -s "$KEYS" ] ||
            die "Install an authorised key first"

        if [ ! -s "$HOSTKEY" ]; then
            dropbearkey -t ed25519 -f "$HOSTKEY"
        fi

        chmod 600 "$HOSTKEY"
        touch "$ENABLED"
        sync

        echo "SSH enabled"
        ;;

    disable)
        require_console
        prepare

        rm -f "$ENABLED"
        sync

        echo "SSH disabled"
        ;;

    reset)
        require_console
        prepare

        echo "Remove all SSH authorised keys? Type yes:"
        IFS= read -r answer
        [ "$answer" = yes ] || die "Cancelled"

        rm -f "$ENABLED"
        : > "$KEYS"
        sync

        echo "SSH disabled and authorised keys removed"
        ;;

    *)
        echo "Usage: lidar-ssh COMMAND"
        echo "  status"
        echo "  add-key"
        echo "  list-keys"
        echo "  enable"
        echo "  disable"
        echo "  reset"
        exit 2
        ;;
esac
