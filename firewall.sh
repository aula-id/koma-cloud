#!/bin/sh
# Example firewall rules for a Linux host that runs docker.yml, to run as root:
#
#   sh firewall.sh          adds them
#   sh firewall.sh remove   takes them away
#
# koma itself refuses private addresses that people type. These rules are the second barrier:
# `work`, `git`, `live` and `runner` may not open a connection to a private address or to this host,
# except to what you list here. `web` is left alone. Rules are lost at reboot: run it again
# after Docker has started (a systemd unit, or your firewall tool).
set -eu

# "address:port" of YOUR services on private addresses, separated by spaces. S3 storage for
# files on a private address belongs in WORK_ALLOW, GIT_ALLOW and LIVE_ALLOW.
WORK_ALLOW="${WORK_ALLOW:-}"   # the model service, MCP servers, your search server
GIT_ALLOW="${GIT_ALLOW:-}"     # your Git server
LIVE_ALLOW="${LIVE_ALLOW:-}"   # normally nothing
RUNNER_ALLOW="${RUNNER_ALLOW:-}"   # your own registry of tools or packages
# DNS servers of this host that are on private addresses, separated by spaces. Koma's networks
# are IPv4 only: an IPv6 server is passed over.
DNS_SERVERS="${DNS_SERVERS:-}"

# the last one looks public and is Azure's own service inside every machine
PRIVATE="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8 168.63.129.16/32"

remove() {
    for part in work git live runner; do
        while iptables -D DOCKER-USER -i "koma-$part" -j "KOMA-$part" 2>/dev/null; do :; done
        while iptables -D INPUT -i "koma-$part" -m conntrack --ctstate NEW -j "KOMA-IN-$part" 2>/dev/null; do :; done
        for chain in "KOMA-$part" "KOMA-IN-$part"; do
            iptables -F "$chain" 2>/dev/null || true
            iptables -X "$chain" 2>/dev/null || true
        done
    done
}

add() {
    part=$1
    allow=$2
    chain="KOMA-$part"
    here="KOMA-IN-$part"
    iptables -N "$chain"
    iptables -N "$here"
    iptables -A "$chain" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    for server in $DNS_SERVERS; do
        case $server in *:*) continue ;; esac
        for in in "$chain" "$here"; do
            iptables -A "$in" -p udp -d "$server" --dport 53 -j RETURN
            iptables -A "$in" -p tcp -d "$server" --dport 53 -j RETURN
        done
    done
    # by the address that was asked for: Docker may have sent it on to a container since
    for service in $allow; do
        for in in "$chain" "$here"; do
            iptables -A "$in" -p tcp -m conntrack --ctorigdst "${service%:*}" --ctorigdstport "${service##*:}" -j RETURN
        done
    done
    for range in $PRIVATE; do
        iptables -A "$chain" -d "$range" -j DROP
    done
    iptables -A "$here" -j DROP
    # through this host to others, and to this host itself
    iptables -I DOCKER-USER -i "koma-$part" -j "$chain"
    iptables -I INPUT -i "koma-$part" -m conntrack --ctstate NEW -j "$here"
}

remove
[ "${1:-}" = remove ] && exit 0
add work "$WORK_ALLOW"
add git "$GIT_ALLOW"
add live "$LIVE_ALLOW"
add runner "$RUNNER_ALLOW"
echo "koma firewall rules are in place"
