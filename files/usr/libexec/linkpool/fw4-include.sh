#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# fw4 script include (runs after every firewall reload): keep extra-link
# netdevs out of the flowtable (flow offload breaks IPv6 masquerade over
# them) and let the daemon re-check its rules.
[ -s /var/run/linkpool/devs ] && while read -r d; do
	[ -n "$d" ] && nft delete flowtable inet fw4 ft "{ devices = { $d }; }" 2>/dev/null
done < /var/run/linkpool/devs
ubus -t 2 call linkpool kick >/dev/null 2>&1 &
exit 0
