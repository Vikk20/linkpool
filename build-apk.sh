#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Build linkpool-<ver>.apk (noarch) with apk-tools v3 `apk mkpkg`, no SDK.
#   ./build-apk.sh            -> dist/linkpool-<ver>.apk
#   APK=/path/to/apk APK_SIGN_KEY=/path/to/key.pem ./build-apk.sh
set -eu
cd "$(dirname "$0")"
NAME=linkpool
VERSION=$(sed -n 's/^PKG_VERSION:=//p' Makefile)-r$(sed -n 's/^PKG_RELEASE:=//p' Makefile)
DEPENDS=$(sed -n 's/^PKG_APK_DEPENDS:=//p' Makefile)
APK=${APK:-apk}
SIGN_KEY=${APK_SIGN_KEY:-}
"$APK" mkpkg --help 2>&1 | grep -q -- '--info' || {
	echo "need apk-tools 3 with 'apk mkpkg' (OpenWrt's own apk is built without it; build on a PC or in alpine:edge, or set APK=)" >&2
	exit 1
}

B=build; R=$B/root; S=$B/scripts
rm -rf "$B"; mkdir -p "$R" "$S" dist
cp -a files/. "$R/"
find "$R" -name '.gitkeep' -exec rm -f {} +
chmod 0755 "$R"/etc/init.d/* "$R"/etc/hotplug.d/*/* "$R"/etc/uci-defaults/* \
	"$R"/usr/libexec/linkpool/* "$R"/usr/sbin/*

P=$R/lib/apk/packages; mkdir -p "$P"
echo /etc/config/linkpool > "$P/$NAME.conffiles"
for f in $(cat "$P/$NAME.conffiles"); do
	printf '%s %s\n' "$f" "$(sha256sum "$R$f" | cut -d' ' -f1)"
done > "$P/$NAME.conffiles_static"
( cd "$R" && find . -type f -o -type l | sed 's#^\.##' | sort ) > "$P/$NAME.list"
echo "/lib/apk/packages/$NAME.list" >> "$P/$NAME.list"

hdr='#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
export root="${IPKG_INSTROOT}"
export pkgname="linkpool"'
printf '%s\ndefault_postinst\n' "$hdr" > "$S/post-install"
printf '%s\nexport PKG_UPGRADE=1\ndefault_postinst\n[ -z "$root" ] && /etc/init.d/linkpool restart\nexit 0\n' "$hdr" > "$S/post-upgrade"
printf '%s\ndefault_prerm\nif [ -z "$root" ]; then\n\tuci -q delete firewall.linkpool\n\tuci -q delete firewall.linkpool_nft\n\tuci commit firewall\nfi\nexit 0\n' "$hdr" > "$S/pre-deinstall"

ROOTWRAP=""
unshare -r true 2>/dev/null && ROOTWRAP="unshare -r"
[ -z "$ROOTWRAP" ] && command -v fakeroot >/dev/null 2>&1 && ROOTWRAP=fakeroot
[ "$(id -u)" = 0 ] && ROOTWRAP=""
[ -n "$ROOTWRAP" ] || [ "$(id -u)" = 0 ] || { echo "need fakeroot or unshare -r (files must be owned by root)" >&2; exit 1; }
set -- \
	--info "name:$NAME" \
	--info "version:$VERSION" \
	--info "description:Per-connection load balancing of LAN traffic across the WAN and extra uplinks (phone USB tethering), with health checks and auto weights" \
	--info "arch:noarch" \
	--info "license:GPL-2.0-only" \
	--info "origin:linkpool" \
	--info "url:https://github.com/Vikk20/linkpool" \
	--info "maintainer:Vikk20" \
	--info "depends:$DEPENDS" \
	--script "post-install:$S/post-install" \
	--script "post-upgrade:$S/post-upgrade" \
	--script "pre-deinstall:$S/pre-deinstall" \
	--files "$R" \
	--output "dist/$NAME-$VERSION.apk"
[ -n "$SIGN_KEY" ] && set -- --sign-key "$SIGN_KEY" "$@"
$ROOTWRAP "$APK" mkpkg "$@"
echo "dist/$NAME-$VERSION.apk"
