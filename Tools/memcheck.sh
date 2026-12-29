#!/bin/sh
# Prints the running app's memory once a minute so growth is easy to spot.
# "allocations" is the number of live memory blocks: on a steady stream it must stay flat.
# Usage: Tools/memcheck.sh [minutes]   (default 10)
PID=$(pgrep -f "Upinel RTSP Lite.app/Contents/MacOS/Upinel RTSP Lite" | head -1)
[ -z "$PID" ] && { echo "Upinel RTSP Lite is not running"; exit 1; }
MINUTES=${1:-10}
i=0
while [ "$i" -le "$MINUTES" ]; do
    mem=$(footprint "$PID" 2>/dev/null | awk '/phys_footprint:/ {print $2, $3}')
    nodes=$(heap "$PID" 2>/dev/null | awk '/^All zones:/ {print $3; exit}')
    cpu=$(top -l 2 -s 2 -pid "$PID" -stats cpu | tail -1 | tr -d ' ')
    echo "$(date +%H:%M:%S)  memory: $mem  allocations: $nodes  cpu: $cpu%"
    [ "$i" -lt "$MINUTES" ] && sleep 60
    i=$((i + 1))
done
