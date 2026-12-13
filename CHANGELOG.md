# Changelog

All notable changes to this project are documented in this file.

## [1.3.1] - 2026-12-13

### Added
- Per-link `upload` option: `0` keeps upload-weighted and learned-upload connections off the link.

## [1.3.0] - 2026-12-13

### Fixed
- BusyBox `ip` (OpenWrt default) has no `oif` rule selector: the per-device rule is emitted only for links sharing an address again, so rules are no longer re-applied every tick.
- Router-originated Internet connections, including DoH/DoT and arbitrary application ports, fail over by default after initial routing. Preserve VPN egress, policy marks, specific main routes and device-bound probes; remember only actual backup egress and clamp router TCP MSS.
- Aggregate interface traffic can no longer hide one address family's failures on a dual-stack link. Retain the traffic-alive safeguard on single-stack links.
- Report IPv4/IPv6 primaries, activity and roles independently, and aggregate link activity across both families.
### Added
- Advisory per-LAN IPv6 RA configuration diagnostics and warnings for ULA-only NAT6 LANs whose default-route advertisements are suppressed. Includes CLI/API visibility and documentation without rewriting operator RA policy.
- `lan_devices` supports multiple LAN/guest bridges, including their subnet/prefix accounting, with legacy `lan_device` compatibility. Firewall isolation is unchanged.

## [1.2.8] - 2026-12-02

### Fixed
- Full nft rebuild failed forever with `destroy chain inet fw4 lp_spillup4: Resource busy` while the primary was busy downloading: since 1.2.0 `lp_first` jumps to `lp_spillup`, but objects were destroyed in an order that deleted `lp_spillup` first. Each retry failed the same way, so weights stopped updating (seen live after a phone reconnect: nft kept 15% while status showed 55%). Chains are now ordered so a chain always follows those it jumps to; a unit test checks it.

## [1.2.7] - 2026-12-02

### Fixed
- Link quality now also penalises latency inflated over the link's own idle baseline (`rtt_load`), not only absolute `rtt_bad`: a phone idling at 50 ms that bloats to 500 ms under load stops taking most new connections (live test: it was given 90% while saturated at ~20 Mbit/s). The smoothed factor falls within a round and recovers over ~1 min; a bloating link carrying traffic is weighted at what it carries rather than its slowly learned capacity, and a sharp quality drop (factor -0.2) bypasses `hold_time` (live test: weights took ~50 s to react before).
- ucode integer division truncates (`20/40 == 0`): quality, loss and weight ratios now use floating point.
- `test/check.sh` / CI now fail when a unit test fails (the failure count was not propagated).
- `probe` uses a per-run temp directory: a probe orphaned by a daemon restart deleted the new daemon's probe directory ("can't create ...probe.out.d/...: nonexistent directory", links stuck in "checking" for a round).

## [1.2.6] - 2026-12-02

### Fixed
- Conntrack scan no longer blocks the daemon: a new `flows` helper (awk) summarises `/proc/net/nf_conntrack` in a background process. The old ucode regex parse cost ~0.45 ms per line on the router (a full 40k-line table froze health probes and `ubus status` for ~18 s every 15 s).
- `expand6()` canonicalises groups without a per-group regex (~7x faster); LAN source checks are cached per address per scan.
- Flow counts and upload learning count only sources inside the LAN's own IPv4 subnets (router VPN / other private ranges excluded); RFC 1918 fallback when LAN is unknown.

## [1.2.5] - 2026-12-02

### Fixed
- `lan_v6_src()` in `scan_flows()` now matches arbitrary IPv6 prefix lengths (e.g. `/60`, `/56`), not only `/64`.
- Suppress `busy` / `overflowing` state and log noise when no secondary link is healthy (`length(cand) <= 1`).
- Updated `README.md` routing rule priorities (`5103` same-IP `oif`, `5104` `from <addr>`).

## [1.2.4] - 2026-12-02

### Fixed
- `learn_capacity()` now requires 2 consecutive congested rounds (`loaded_n >= 2`) instead of a 25% utilization floor so bloated overstated estimates still decay downward under real load without dropping on 1-round 5G jitter.
- Idle capacity drift (`!loaded && util < 0.3`) now converges toward configured `capacity`/`capacity_up` from above as well as below.
- Dual-phone identical IPv4/IPv6 probing (`PRIO_SRC_OIF 5103`) and full descendant tree cleanup (`kill_tree`) on probe timeout (included from `1.2.3`).

## [1.2.3] - 2026-12-02

### Fixed
- Prevent fake rate spikes after `pppoe-wan` / netdev counter resets: reset `rx`/`tx` on device change, restrict 32-bit wraparound to top-half `prev`, and ignore implausible `>10x` rate jumps.
- Allow idle RTT baseline (`h.base`) to adapt to lasting route/cell-tower changes when the link is quiet (`<50%` utilized), while keeping it frozen under load.
- Require `>= 25%` utilization (up from `5%`) before downward capacity learning triggers so light background 5G jitter does not drag tether capacity down.

## [1.2.2] - 2026-12-02

### Improved
- Headroom-weighted overflow in `balance auto`: while the primary is saturated (`busy_dn` or `busy_up`), overflow weights are computed from remaining capacity (`cap - rate`, bypassing `hold_time` on saturation transitions) so new flows fill spare tether bandwidth instead of piling onto a full WAN.
- Adjusted default weight bounds (`wan.min_weight=10`, `tether.max_weight=90`).

## [1.2.1] - 2026-12-02

### Fixed
- Avoid BusyBox `ping -A` `SIGALRM` hang (`SigBlk: 0x2000`) by limiting `-A` to `iputils-ping`.
- Add 6s per-ping `kill -9` watchdog in `probe` and a `probe_wd` timeout guard in `linkpoold` so a stalled ICMP probe can never freeze health checks, capacity learning, or overflow updates.

## [1.2.0] - 2026-12-02

### Added
- Strict directional overflow-catcher mode in `balance auto` (`spill_idle '0'` default): `bulk_domain`, `bulk_conns`, and new connections stay on the primary link while it has headroom, overflowing separately per direction (`busy_dn`, `busy_up`) via `wd` / `wu`.
- Fast 1-round overflow engagement at `>= 95%` instantaneous utilization or bufferbloat (`2` rounds at `>= overflow_at`), aggregate demand clear hysteresis, and `15s` conntrack scan (`>1.5 MB`, `3x` tx/rx) for upload learning.
- Automatic `net.netfilter.nf_conntrack_acct=1` enablement when `learn_upload` is active.
- Duplicate tether IPv4 protection in `want_rules` / `probe_spec` (falls back to device binding when two phones share an IP).
- Hotplug unplug (`remove`) kick in `35-linkpool`.
- Unit test suite (`test/unit.uc`), check runner (`test/check.sh`), and GitHub Actions CI/CD workflows.

### Fixed
- IPv6 `main` WAN detection for IA_PD-only `wan_6` interfaces and fallback ping binding (`dev6` / `dev`).
- Downward capacity learning no longer blocked below 50% of overstated configured capacity; idle RTT baseline (`h.base`) freezes during congestion.
- `pmtu` IPv4 probes use `-M do` when supported, faster binary search timeouts (`-W 1`), and immediate `mtu_default` MSS clamping until probe finishes.
- `probe` and `parse_probe` support both BusyBox `ping` and `iputils-ping` (`-A` detection and output parsing).
- `fw4` reload desync: `kick()` re-applies flowtable exclusion and clears stale `learned_up` state when dynamic sets are wiped.
- `router_failover` preserves specific LAN/VPN routes in `main` (`PRIO_DNS_LOCAL 5101` with `suppress_prefixlength 0`).
- `scan_flows()` canonicalizes IPv6 prefixes, excludes router WAN IPs and non-LAN IPv6 sources, and batches `nft add element` calls.
- Named `wan` firewall zone detection in `uci-defaults` and `bind`, plus immediate firewall reload on live install.
- 32-bit byte counter wraparound handling, `ethtool -S` counter variant matching, `quantize()` normalization when `< 100%`, and `set_cfg` `weights` / empty MAC list validation.

## [1.1.1] - 2026-12-02
- Links carrying active traffic (`alive_kbps`) are not failed by ICMP probe loss.

## [1.1.0] - 2026-12-02
- `auto` primary-first + overflow mode, per-direction learned capacity, and upload destination learning.

## [1.0.1] - 2026-12-02
- Steadier auto weights (`min_step`, `hold_time`), per-destination network spread, interleaved buckets.

## [1.0.0] - 2026-12-02
- Initial release.
