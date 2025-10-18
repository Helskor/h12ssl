#!/usr/bin/env bash
#
# supermicro-fan-control.sh
# -------------------------
#
# Reads the CPU temp via IPMI and smoothly ramps the fan zone(s)
# on a Supermicro H12SSL‑i
#
# Tested on:
#   • TrueNAS Community Edition 25.04.2.4
#
# Author: Marc Behar (2025‑10‑17)
# License: MIT
#

set -euo pipefail

# -------------------------------------------------------------------
# USER CONFIGURATION
# -------------------------------------------------------------------

# Temperature mapping (°C → fan %)
MIN_TEMP=50        # below this → MIN_SPEED
MAX_TEMP=75        # above this → MAX_SPEED
MIN_SPEED=30       # % (quiet when cool)
MAX_SPEED=65       # % (65% power when hot)

# Fan‑ramp parameters
STEP=3             # percent per adjustment
INTERVAL=5         # seconds between adjustments

# Logging
LOGFILE=${LOGFILE:-"/var/log/supermicro-fan-control.log"}

# -------------------------------------------------------------------
# HELPER FUNCTIONS
# -------------------------------------------------------------------
ipmit() {
    /usr/bin/ipmitool "$@"
}

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >>"$LOGFILE"
}

# Get the current CPU temperature
get_cpu_temp() {
    local temp
    temp=$(ipmit sensor list | grep -E '^CPU Temp' | awk -F'|' '{gsub(/^ +| +$/,"",$2); printf "%d\n", int($2)}')
    echo "$temp"
}

# -------------------------------------------------------------------
# FAN COMMANDS
# -------------------------------------------------------------------
set_manual() {
    ipmit raw 0x30 0x45 0x01 0x01    # enable full/manual mode
}

set_auto() {
    ipmit raw 0x30 0x45 0x01 0x02    # return to optimal
}

set_speed() {
    local percent=$1
    ipmit raw 0x30 0x70 0x66 0x01 0x00 "$percent"   # zone 1
    ipmit raw 0x30 0x70 0x66 0x01 0x01 "$percent"   # zone 2
}

# -------------------------------------------------------------------
# MAIN LOOP
# -------------------------------------------------------------------
cleanup() {
    log "Shutting down – returning fans to optimized mode"
    set_auto
}

trap cleanup EXIT

log "=== STARTING supermicro‑fan‑control ==="
# 1.  Put the board into manual mode (once)
set_manual
# 2.  Start with MIN_SPEED
set_speed "$(printf '%d' "$MIN_SPEED")"

# Current fan % – we’ll track this so we can “ramp” instead of jump
current_fan=$MIN_SPEED

while true; do
    cpu=$(get_cpu_temp)

    # Simple sanity‑check: if we can’t read a number, skip this cycle
    if [[ ! "$cpu" =~ ^[0-9.]+$ ]]; then
        log "WARN – couldn't read CPU temperature (cpu=$cpu).  Retrying in $INTERVAL s"
        sleep "$INTERVAL"
        continue
    fi

    # Use the CPU temp only – this is the “hot‑spot”
    temp="$cpu"

    # Map temperature to fan % (linear interpolation)
    if (( temp <= MIN_TEMP )); then
        target=$MIN_SPEED
    elif (( temp >= MAX_TEMP )); then
        target=$MAX_SPEED
    else
        target=$(( (temp - MIN_TEMP) * (MAX_SPEED - MIN_SPEED) / (MAX_TEMP - MIN_TEMP) + MIN_SPEED ))
    fi

    # If we’re already close enough, no need to change the fan
    diff=$(( target - current_fan ))
    if (( diff > 0 )); then
        step=$(( diff > STEP ? STEP : diff ))
    else
        step=$(( diff < -STEP ? -STEP : diff ))
    fi

    if (( step != 0 )); then
        current_fan=$(( current_fan + step ))
        log "Temp: CPU=${cpu}°C  →  Fan=${current_fan}%  (target=${target}%)"
        set_speed "$(printf '%d' "$current_fan")"
    else
        log "Temp: CPU=${cpu}°C  →  Fan stays at ${current_fan}%"
    fi

    sleep "$INTERVAL"
done