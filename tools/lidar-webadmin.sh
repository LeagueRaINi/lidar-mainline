#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Deliberately separate loopback-only administration listener.
set -eu
umask 077
RUN=/run/lidar-webadmin
[ "$(id -u)" = 0 ] || { echo 'root required' >&2; exit 1; }
mkdir -p "$RUN"
chmod 700 "$RUN"
active() { ! flock -n 9 9>"$RUN/lock"; }
valid_args() {
    case $1 in [1-9]|[1-9][0-9]|1[01][0-9]|120) ;; *) echo 'minutes must be 1..120' >&2; return 1 ;; esac
    case $2 in ''|*[!0-9]*|0?*|??????*) echo 'invalid port' >&2; return 1 ;; esac
    [ "$2" -ge 1024 ] && [ "$2" -le 65535 ] || { echo 'port must be 1024..65535' >&2; return 1; }
}
case ${1:-status} in
start)
    minutes=${2:-30}
    port=${3:-8085}
    valid_args "$minutes" "$port" || exit 2
    active && { echo 'already running; use lidar-webadmin status'; exit 0; }
    # No inherited SSH descriptors; the service holds its own lock.
    setsid "$0" serve "$minutes" "$port" </dev/null >"$RUN/log" 2>&1 &
    n=5
    while [ "$n" -gt 0 ]; do
        sleep 1
        if active && [ -f "$RUN/ready" ]; then
            "$0" status
            exit 0
        fi
        n=$((n-1))
    done
    cat "$RUN/log" >&2
    echo 'administration listener did not start' >&2
    exit 1
    ;;
serve)
    valid_args "$2" "$3" || exit 2
    port=$3
    exec 9>"$RUN/lock"
    flock -n 9 || exit 1
    rm -f "$RUN/ready" "$RUN/stop"
    mkdir -p "$RUN/www/cgi-bin"
    ln -sf /usr/share/lidar/www/index.html "$RUN/www/index.html"
    # Privilege is written into this private CGI copy, never inferred
    # from a forwarded header or granted to the ordinary CGI.
    src=/usr/share/lidar/www/cgi-bin/api
    [ "$(grep -cx 'SSH_ADMIN_PORT=0' "$src")" = 1 ] || exit 1
    sed "s/^SSH_ADMIN_PORT=0$/SSH_ADMIN_PORT=$port/" "$src" > "$RUN/www/cgi-bin/api"
    chmod 700 "$RUN/www/cgi-bin/api"
    : > "$RUN/httpd.conf"
    busybox-extras httpd -f -p "127.0.0.1:$port" -h "$RUN/www" -c "$RUN/httpd.conf" 9>&- &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; rm -f "$RUN/ready" "$RUN/stop"' EXIT
    trap 'exit 0' INT TERM HUP
    sleep 0.2
    kill -0 "$pid" 2>/dev/null || exit 1
    read -r up _ < /proc/uptime
    end=$(( ${up%.*} + $2 * 60 ))
    printf '%s %s\n' "$port" "$end" > "$RUN/ready.new"
    mv "$RUN/ready.new" "$RUN/ready"
    while kill -0 "$pid" 2>/dev/null && [ ! -e "$RUN/stop" ]; do
        read -r up _ < /proc/uptime
        [ "${up%.*}" -lt "$end" ] || break
        sleep 1
    done
    ;;
stop)
    if active; then
        : > "$RUN/stop"
        n=5; while active && [ "$n" -gt 0 ]; do sleep 1; n=$((n-1)); done
        active && { echo 'listener did not stop' >&2; exit 1; }
    fi
    echo stopped ;;
status)
    if active && [ -f "$RUN/ready" ]; then
        read -r up _ < /proc/uptime
        read -r port end < "$RUN/ready"
        echo "127.0.0.1:$port; $((end-${up%.*})) seconds remaining"
    else echo stopped; fi ;;
*) echo 'Usage: lidar-webadmin start [minutes] [port] | stop | status' >&2; exit 2 ;;
esac
