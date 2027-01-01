#!/bin/sh
# Run on a compatible ASUS router with Native (DHCPv6-PD).
PATH=/sbin:/usr/sbin:/bin:/usr/bin:$PATH
TAG="IPv6-Watchdog"
LOG="/jffs/ipv6-watchdog.log"
LOCK="/tmp/ipv6-watchdog-lock-v2"
PENDING="/jffs/ipv6-watchdog-restore.pending"
LASTCHECK="/tmp/ipv6-watchdog-lastcheck"
LAN_IF="br0"
# Enable only after verifying restart_net on this firmware.
ALLOW_RESTART_NET=0

log() {
    logger -t "$TAG" "$*"
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"
    if [ "$(wc -c < "$LOG")" -gt 131072 ]; then
        tail -n 300 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

get_addr() {
    ip -6 addr show "$LAN_IF" scope global |
    awk '/inet6 [23]/ && !/deprecated|tentative|dadfailed/ {
        split($2,a,"/"); print a[1]; exit
    }'
}

check_ipv6() {
    ADDR=$(get_addr)
    [ -n "$ADDR" ] || return 1
    [ -n "$(nvram get ipv6_prefix)" ] || return 1
    ping6 -c 3 -W 5 -I "$ADDR" 2400:3200::1 >/dev/null 2>&1 &&
        return 0
    ping6 -c 3 -W 5 -I "$ADDR" 2606:4700:4700::1111 >/dev/null 2>&1
}

if [ "${1:-}" = "--check" ]; then
    if check_ipv6; then echo "OK: IPv6 reachable"; exit 0; fi
    echo "FAIL: Missing prefix/address or no ping reply"
    exit 1
fi

# A single scheduled run at a time; clear a stale lock from a dead process.
if ! mkdir "$LOCK" 2>/dev/null; then
    pid=$(cat "$LOCK/pid" 2>/dev/null)
    case "$pid" in
        ''|*[!0-9]*) exit 0 ;;
        *) kill -0 "$pid" 2>/dev/null && exit 0 ;;
    esac
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null || exit 0
    mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo "$$" > "$LOCK/pid"
cleanup() {
    # If interrupted during toggle, try to restore Native mode.
    if [ -f "$PENDING" ] && [ "$(nvram get ipv6_service)" = disabled ]; then
        nvram set ipv6_service=dhcp6 &&
            service restart_net
        # Keep the marker for the next scheduled verification.
    fi
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

date '+%Y-%m-%d %H:%M:%S' > "$LASTCHECK"

# Recover an interrupted toggle before the normal mode check.
if [ -f "$PENDING" ]; then
    MODE=$(nvram get ipv6_service)
    if [ "$MODE" = dhcp6 ] && check_ipv6; then
        rm -f "$PENDING"
        log "Pending recovery already healthy"
        exit 0
    fi
    case "$MODE" in
        disabled|dhcp6)
            log "Pending restart found; restoring Native"
            nvram set ipv6_service=dhcp6 || exit 1
            service restart_net || exit 1
            sleep 150
            if check_ipv6; then
                rm -f "$PENDING"
                log "Pending recovery successful"
                exit 0
            fi
            log "Pending recovery still failed; check manually"
            exit 1
            ;;
        *) log "Pending restart but IPv6 mode is $MODE; cancel or repair manually"; exit 1 ;;
    esac
fi

[ "$(nvram get ipv6_service)" = dhcp6 ] || exit 0
check_ipv6 && exit 0

log "IPv6 check failed; rechecking in 60 seconds"
sleep 60
check_ipv6 && { log "Recovered without intervention"; exit 0; }

log "Stage 1: DHCPv6 renewal"
killall -USR1 odhcp6c 2>/dev/null
sleep 60
check_ipv6 && { log "Stage 1 successful"; exit 0; }

if [ "$ALLOW_RESTART_NET" != 1 ]; then
    log "Renewal failed; restart_net is not enabled. Manual intervention required"
    exit 1
fi

# restart_net may interrupt all network connections, including IPv4/Wi-Fi.
# Do not write nvram commit. Record the intent before disabling IPv6.
log "Stage 2: toggle IPv6 via restart_net"
printf '%s\n' dhcp6 > "$PENDING" || exit 1
nvram set ipv6_service=disabled || exit 1
service restart_net || exit 1
sleep 120
nvram set ipv6_service=dhcp6 || exit 1
service restart_net || exit 1
sleep 150
if check_ipv6; then
    rm -f "$PENDING"
    log "Stage 2 successful"
    exit 0
fi
log "Recovery failed; next scheduled run will check pending restoration"
exit 1
