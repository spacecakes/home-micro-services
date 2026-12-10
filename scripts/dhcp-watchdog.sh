#!/bin/bash

# DHCP watchdog for Synology NAS. Run as root from Task Scheduler, e.g. every 30 minutes.
#
# DSM's patched dhclient falls back to a 169.254.x.x address when the DHCP
# server does not answer (e.g. while the router reboots for an update), and
# never gets a lease again by itself. Only a dhclient restart recovers, which DSM does on
# link up, so a router reboot that keeps the link up leaves the NAS offline.
#
# When the interface has link but no routable address, this dumps the network
# and dhclient state to $dump_dir, restarts dhclient, and logs the outcome to
# Log Center (tag dhcp-watchdog).
#
#   dhcp-watchdog.sh [iface]             watch iface (default eth0; ovs_ethN with VMM)
#   DRY_RUN=1 dhcp-watchdog.sh [iface]   write a state dump, restart nothing

PATH=/usr/bin:/bin:/usr/sbin:/sbin
iface=${1:-eth0}
dump_dir=/var/log/dhcp-watchdog

routable_ip() {
    ip -4 -o addr show dev "$iface" scope global | awk '$4 !~ /^169\.254\./ {print $4; exit}'
}

log() {
    echo "$*"
    logger -t dhcp-watchdog "$*"
}

dump_state() {
    local gw pid
    gw=$(grep -o 'option routers [0-9.]*' "/tmp/dhcpv4.leases.$iface" | tail -1 | awk '{print $3}')
    echo "### $(date)"
    ip addr show dev "$iface"; ip -4 route; ip -4 neigh show dev "$iface"
    echo "### dhclient@$iface"
    systemctl status "dhclient@$iface" --no-pager -l
    for pid in $(ps -eo pid,args | awk -v i="$iface" '$2 ~ /dhclient$/ && $NF == i {print $1}'); do
        echo "### pid $pid"
        grep -E '^(State|Threads)' "/proc/$pid/status"
        ls -l "/proc/$pid/fd"; cat "/proc/$pid/stack"
    done
    echo "### lease file"; cat "/tmp/dhcpv4.leases.$iface"
    echo "### arping gateway $gw"; arping -c 3 -w 4 -I "$iface" "$gw"
    echo "### DHCP traffic (20s)"; timeout 20 tcpdump -n -i "$iface" -c 20 'udp port 67 or udp port 68'
    echo "### log"; grep -hE "dhcp-client|hook_event.*$iface|$iface.*NIC Link" /var/log/messages | tail -40
}

[ "$EUID" -eq 0 ] || { echo "Please run as root"; exit 1; }

if [ -z "$DRY_RUN" ]; then
    [ "$(cat "/sys/class/net/$iface/carrier" 2> /dev/null)" = 1 ] || exit 0  # no link: DSM restarts dhclient on link up
    [ -n "$(routable_ip)" ] && exit 0
fi

mkdir -p "$dump_dir"
dump="$dump_dir/$(date +%Y%m%dT%H%M%S).txt"
dump_state > "$dump" 2>&1
chmod 644 "$dump"
ls -1t "$dump_dir"/*.txt | tail -n +21 | xargs -r rm -f   # keep the newest 20

if [ -n "$DRY_RUN" ]; then
    echo "State written to $dump"
    exit 0
fi

log "$iface has link but no lease; state in $dump; restarting dhclient@$iface"
systemctl restart "dhclient@$iface"
for _ in $(seq 18); do
    sleep 5
    ip=$(routable_ip)
    [ -n "$ip" ] && { log "recovered: $iface got $ip"; exit 0; }
done
log "NOT recovered: $iface still has no lease 90s after restart; retrying next run"
exit 1
