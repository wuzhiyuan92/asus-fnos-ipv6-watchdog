#!/bin/sh
# Run on fnOS, as the user owning the SSH key and crontab.
PATH=/usr/bin:/bin:$PATH
LOG="$HOME/scripts/asus-ipv6-keeper.log"
KEY="$HOME/.ssh/asus_ipv6"
# Replace with the router's actual LAN user, IPv4 and SSH port.
ROUTER="admin@192.168.50.1"
PORT=22

RESULT=$(ssh \
    -o BatchMode=yes \
    -o ConnectTimeout=10 \
    -o ServerAliveInterval=10 \
    -o ServerAliveCountMax=2 \
    -o StrictHostKeyChecking=yes \
    -o IdentitiesOnly=yes \
    -p "$PORT" -i "$KEY" "$ROUTER" 'sh -s' 2>&1 <<'REMOTE'

[ -x /jffs/ipv6-watchdog.sh ] || {
    echo "ERROR: Watchdog script missing or not executable"
    exit 1
}
TASK='0 * * * * /bin/sh /jffs/ipv6-watchdog.sh'
if cru l | grep -Fq "$TASK #IPv6Watchdog#"; then
    echo "OK"
else
    cru d IPv6Watchdog
    cru a IPv6Watchdog "$TASK"
    if cru l | grep -Fq "$TASK #IPv6Watchdog#"; then
        echo "RESTORED"
    else
        echo "ERROR: Cron registration failed"
        exit 1
    fi
fi
REMOTE
)
STATUS=$?

date '+%Y-%m-%d %H:%M:%S' > "$HOME/scripts/asus-ipv6-lastcheck"
if [ "$STATUS" -ne 0 ] || [ "$RESULT" != "OK" ]; then
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$RESULT" >> "$LOG"
fi
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 131072 ]; then
    tail -n 300 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi
echo "$RESULT"
exit "$STATUS"
