#!/bin/sh
set -eu
[ "$(id -u)" = 0 ] || { echo 'Requires root and network namespaces'; exit 77; }
cd "$(dirname "$0")/.."
root=$(pwd)
work=$(mktemp -d /tmp/linkpool-routing.XXXXXX)
client=
ns=lp_route_test_$$
cleanup() { [ -z "$client" ] || kill "$client" 2>/dev/null || true; ip netns del "$ns" 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT
LINKPOOL_ROUTING_TEST_DIR="$work" LINKPOOL_TEST="$root/test/router-routing.uc" ucode -L "$root/test/stubs" files/usr/libexec/linkpool/linkpoold
ip netns add "$ns"
n() { ip netns exec "$ns" "$@"; }
n ip link set lo up
for dev in wan0 usb0 vpn0; do n ip link add "$dev" type bridge; n ip link set "$dev" up; done
n ip addr add 198.51.100.2/24 dev wan0
n ip addr add 192.0.2.2/24 dev usb0
n ip addr add 10.8.0.2/24 dev vpn0
n ip -6 addr add 2001:db8:1::2/64 dev wan0 nodad
n ip -6 addr add 2001:db8:2::2/64 dev usb0 nodad
n ip -6 addr add 2001:db8:3::2/64 dev vpn0 nodad
n ip route add default dev wan0
n ip -6 route add default dev wan0
n ip route add default dev usb0 table 200
n ip -6 route add default dev usb0 table 200
n ip route add 203.0.113.0/24 dev wan0
n sh "$work/rules.sh"
n nft -c -f "$work/rules.nft"
n nft -f "$work/rules.nft"
n nft -f - <<'NFT'
table inet lp_verify {
 counter wan { }
 counter usb { }
 counter vpn { }
 counter mss { }
 chain observe {
  type filter hook postrouting priority 300; policy accept;
  oifname "wan0" ip daddr {198.18.0.0/16,203.0.113.0/24,1.1.1.1} counter name wan
  oifname "usb0" ip daddr 198.18.0.0/16 counter name usb
  oifname "vpn0" ip daddr 198.18.0.0/16 counter name vpn
  oifname "wan0" ip6 daddr 2001:db8:ffff::/64 counter name wan
  oifname "usb0" ip6 daddr 2001:db8:ffff::/64 counter name usb
  oifname "vpn0" ip6 daddr 2001:db8:ffff::/64 counter name vpn
  oifname "usb0" tcp flags & syn == syn tcp option maxseg size 1360 counter name mss
 }
}
NFT
count() { n nft list counter inet lp_verify "$1" | awk '/packets/{print $2}'; }
reset() { n nft reset counters table inet lp_verify >/dev/null; }
expect() { test "$(count "$1")" -gt 0 || { n nft list table inet lp_verify; echo "FAIL $2"; exit 1; }; echo "PASS $2"; }
reset
n ping -4 -c 1 -w 1 198.18.0.10 >/dev/null 2>&1 || true
expect usb 'IPv4 unbound application fails over'
reset
n ping -6 -c 1 -w 1 2001:db8:ffff::10 >/dev/null 2>&1 || true
expect usb 'IPv6 unbound application fails over'
reset
n wget -T 1 -O /dev/null http://198.18.0.11:853/ >/dev/null 2>&1 || true
expect usb 'TCP 853 and arbitrary application ports fail over'
expect mss 'router TCP SYN MSS is clamped on backup'
reset
ip netns exec "$ns" nslookup example.org 198.18.0.12:853 >"$work/dns.log" 2>&1 &
client=$!; sleep 1; kill "$client" 2>/dev/null || true; wait "$client" 2>/dev/null || true; client=
expect usb 'UDP 853 fails over'
reset
n ping -4 -c 1 -w 1 203.0.113.10 >/dev/null 2>&1 || true
expect wan 'specific main route is preserved'
reset
n ping -4 -I wan0 -c 1 -w 1 1.1.1.1 >/dev/null 2>&1 || true
expect wan 'health probe stays on failed WAN'
n ip route add default dev vpn0 table 1000
n ip -6 route add default dev vpn0 table 1000
n ip rule add priority 32765 not fwmark 51820 table 1000
n ip -6 rule add priority 32765 not fwmark 51820 table 1000
reset
n ping -4 -c 1 -w 1 198.18.0.13 >/dev/null 2>&1 || true
expect vpn 'WireGuard-style full-tunnel IPv4 policy is preserved'
test "$(count usb)" = 0
reset
n ping -6 -c 1 -w 1 2001:db8:ffff::13 >/dev/null 2>&1 || true
expect vpn 'WireGuard-style full-tunnel IPv6 policy is preserved'
test "$(count usb)" = 0
echo ALL-KERNEL-ROUTING-CHECKS-PASSED
