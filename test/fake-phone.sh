#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Simulated tethering phone for linkpool tests, on the router itself:
# a network namespace "lpphone" with a DHCP server on veth lpt1 (the "USB"
# side, router end lpt0) and its own path to the internet through the
# router's main routing (veth lpu0/lpu1, NAT inside the namespace).
#   fake-phone.sh up [SUBNET_OCTET]   plug in (default 10.99.<octet>.0/24)
#   fake-phone.sh down                unplug (veth disappears)
#   fake-phone.sh nonet               phone link up, no internet
#   fake-phone.sh net                 internet back
#   fake-phone.sh clean               also remove namespace + temp rules
#   fake-phone.sh fix                 re-add the temp fw4 accept rules after a fw4 reload
# Needs kmod-veth. Uses LINKPOOL_BIND_DRIVER to make the veth look like a phone.
set -u
NS=lpphone
o=${2:-99}
case "$1" in
up)
	ip netns add $NS 2>/dev/null
	ip link add lpu0 type veth peer name lpu1 2>/dev/null && {
		ip link set lpu1 netns $NS
		ip addr add 10.98.0.1/30 dev lpu0; ip link set lpu0 up
		ip netns exec $NS ip addr add 10.98.0.2/30 dev lpu1
		ip netns exec $NS ip link set lpu1 up
		ip netns exec $NS ip link set lo up
		ip netns exec $NS ip route add default via 10.98.0.1
		ip netns exec $NS sysctl -qw net.ipv4.ip_forward=1
		ip netns exec $NS nft -f - <<EOF2
table ip nat {
	chain post {
		type nat hook postrouting priority 100;
		oifname "lpu1" masquerade
	}
}
EOF2
	}
	nft list chain inet fw4 forward | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 forward iifname lpu0 accept
	nft list chain inet fw4 input | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 input iifname lpu0 accept
	ip link add lpt0 type veth peer name lpt1
	ip link set lpt1 netns $NS
	ip netns exec $NS ip addr add 10.$o.0.1/24 dev lpt1
	ip netns exec $NS ip link set lpt1 up
	ip netns exec $NS dnsmasq --port=0 --interface=lpt1 --bind-interfaces --dhcp-range=10.$o.0.50,10.$o.0.150,1h \
		--dhcp-leasefile=/tmp/lpphone.leases --pid-file=/tmp/lpphone-$o.pid --conf-file=/dev/null
	ip link set lpt0 up
	INTERFACE=lpt0 ACTION=add LINKPOOL_BIND_DRIVER=rndis_host /usr/libexec/linkpool/bind lpt0
	# the bind may have reloaded fw4
	nft list chain inet fw4 forward | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 forward iifname lpu0 accept
	nft list chain inet fw4 input | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 input iifname lpu0 accept
	;;
down)
	ip link del lpt0 2>/dev/null
	for p in /tmp/lpphone-*.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; rm -f "$p"; done
	;;
fix)
	nft list chain inet fw4 forward | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 forward iifname lpu0 accept
	nft list chain inet fw4 input | grep -q 'iifname "lpu0"' || nft insert rule inet fw4 input iifname lpu0 accept
	;;
nonet) ip netns exec $NS nft add table ip block \; add chain ip block f "{ type filter hook forward priority -10; policy drop; }" ;;
net) ip netns exec $NS nft delete table ip block 2>/dev/null ;;
clean)
	$0 down
	ip link del lpu0 2>/dev/null
	ip netns del $NS 2>/dev/null
	for c in forward input; do
		h=$(nft -a list chain inet fw4 $c | sed -n 's/.*iifname "lpu0" accept # handle \([0-9]*\)/\1/p')
		for x in $h; do nft delete rule inet fw4 $c handle $x; done
	done
	;;
esac
