# SPDX-License-Identifier: GPL-2.0-only
#
# OpenWrt package (SDK / buildroot feed). Without an SDK, ./build-apk.sh
# builds the same noarch .apk with apk-tools v3.

include $(TOPDIR)/rules.mk

PKG_NAME:=linkpool
PKG_VERSION:=1.2.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=Vikk20
# runtime deps, also read by build-apk.sh
PKG_APK_DEPENDS:=firewall4 ip-full ucode ucode-mod-fs ucode-mod-ubus ucode-mod-uci ucode-mod-uloop kmod-nft-core kmod-nft-nat kmod-nft-connlimit

include $(INCLUDE_DIR)/package.mk

define Package/linkpool
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Routing and Redirection
  TITLE:=Per-connection load balancing across WAN + extra uplinks
  URL:=https://github.com/Vikk20/linkpool
  DEPENDS:=+firewall4 +ip-full +ucode +ucode-mod-fs +ucode-mod-ubus \
	+ucode-mod-uci +ucode-mod-uloop +kmod-nft-core +kmod-nft-nat +kmod-nft-connlimit
  PKGARCH:=all
endef

define Package/linkpool/description
  Spreads new LAN connections over the main WAN and extra uplinks (phone
  USB tethering: rndis/cdc_ether/cdc_ncm/ipheth) by nftables conntrack
  marks and policy routing. One connection stays on one link. Links are
  health checked (latency/loss); weights follow capacity and health.
endef

define Package/linkpool/conffiles
/etc/config/linkpool
endef

define Build/Compile
endef

define Package/linkpool/install
	$(CP) ./files/* $(1)/
endef

$(eval $(call BuildPackage,linkpool))
