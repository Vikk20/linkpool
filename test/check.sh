#!/bin/sh
# Run local / CI verification: shell syntax, shellcheck, JSON, ucode compile + unit tests
set -eu
cd "$(dirname "$0")/.."

SH_FILES="
files/etc/uci-defaults/95-linkpool
files/etc/hotplug.d/iface/95-linkpool
files/etc/hotplug.d/net/35-linkpool
files/usr/libexec/linkpool/bind
files/usr/libexec/linkpool/probe
files/usr/libexec/linkpool/pmtu
files/usr/libexec/linkpool/flows
files/usr/libexec/linkpool/fw4-include.sh
build-apk.sh
test/fake-phone.sh
test/router-routing.sh
test/check.sh
"

echo "==> sh -n"
for f in $SH_FILES; do
	sh -n "$f"
done

if command -v shellcheck >/dev/null 2>&1; then
	echo "==> shellcheck"
	# SC1091: OpenWrt /lib/functions.sh not present in CI;
	# SC2329: OpenWrt config_foreach callbacks invoked indirectly;
	# SC3043: BusyBox ash supports 'local'
	shellcheck -s sh -S warning -e SC1091,SC2329,SC3043 $SH_FILES
fi

echo "==> JSON"
if command -v jq >/dev/null 2>&1; then
	jq empty files/usr/share/rpcd/acl.d/linkpool.json
elif command -v python3 >/dev/null 2>&1; then
	python3 -m json.tool files/usr/share/rpcd/acl.d/linkpool.json >/dev/null
fi

if command -v ucode >/dev/null 2>&1; then
	STUBS="$(pwd)/test/stubs"
	echo "==> ucode compile"
	ucode -L "$STUBS" -c -o /tmp/linkpoold.uc.out files/usr/libexec/linkpool/linkpoold
	ucode -L "$STUBS" -c -o /tmp/linkpool.uc.out files/usr/sbin/linkpool
	rm -f /tmp/linkpoold.uc.out /tmp/linkpool.uc.out /tmp/lp_flows.out

	echo "==> flows helper"
	sh files/usr/libexec/linkpool/flows /tmp/lp_flows.out 40000 test/conntrack.sample
	export LINKPOOL_FLOWS_OUT=/tmp/lp_flows.out

	echo "==> unit tests"
	LINKPOOL_TEST="$(pwd)/test/unit.uc" ucode -L "$STUBS" files/usr/libexec/linkpool/linkpoold
fi

echo "ALL CHECKS PASSED"
