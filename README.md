# linkpool

[![CI](https://github.com/Vikk20/linkpool/actions/workflows/ci.yml/badge.svg)](https://github.com/Vikk20/linkpool/actions/workflows/ci.yml)

Per-connection load balancing of a whole LAN across several internet uplinks
on OpenWrt: the main WAN plus extra links such as a phone on USB tethering.
Like [net-merge](https://github.com/net-merge/net-merge): no server, no
tunnel. Each new connection is put on one link and stays there; faster links
get more connections; links without internet get none.

Tested on OpenWrt 25.12 (apk, fw4/nftables, kernel 6.12), MediaTek MT7986
(aarch64_cortex-a53), PPPoE WAN + Android phone over USB (rndis_host),
IPv4 and IPv6.

## vs mwan3

- **fw4 / nftables native:** written in `ucode` + native `nftables` (`fw4`), no `iptables`/`iptables-nft`/`ipset` shims on OpenWrt 24.10/25.12.
- **Primary-first overflow (`balance auto`):** keeps normal traffic on the main WAN until download or upload saturates (`overflow_at` or `rtt_load` bloat), rather than splitting every connection across links or failover-only.
- **Adaptive capacity & health:** learns real throughput and an idle RTT baseline per direction, shifts overflow weights to spare headroom under load, and avoids false ping-fails while traffic is flowing (`alive_kbps`).
- **Zero-config USB tethering:** hotplug auto-binds `rndis_host`/`cdc_ether`/`cdc_ncm`/`ipheth`, masquerades single-`/64` phone IPv6 with dynamic PMTU/MSS clamping, and excludes extra links from fw4 flow offloading.
- **Same core model:** per-connection balancing with no VPS or tunnel (a single TCP connection still uses one link).

## How it works

- **Policy (`balance auto`, default): primary first + directional overflow.**
  New connections go to the *primary* link — the main WAN while it is
  healthy (or `primary`), else the healthy link with the most capacity.
  Extra links act as an overflow catcher (`spill_idle 0`, default): while
  the primary has headroom in a direction, all traffic (including
  `bulk_domain` and `bulk_conns`) stays on the primary. Once the primary
  saturates in download and/or upload (`overflow_at` 80 % of its capacity,
  or bufferbloat via `rtt_load`/`loss_bad` while carrying traffic in that
  direction):
  - *bulk* traffic (`bulk_domain` and connections beyond `bulk_conns` = 4
    to one /24 or /64) spreads per connection over healthy links weighted
    by **download** capacity (`wd`), or by **upload** capacity (`wu`) for
    upload-saturated traffic and learned upload destinations
    (`learn_upload`: >1.5 MB sent and 3× more sent than received marks its
    /24 or /64 for an hour via `nf_conntrack_acct=1`, scanned every 15 s off the event loop);
  - *overflow*: new destinations spread too (hash of device + destination
    network, so a site keeps one link) in the saturated direction's
    weights. Overflow clears only once aggregate demand across all active
    links drops below `overflow_at - 20` % (for 3 rounds and ≥ 60 s),
    avoiding oscillation. Set `spill_idle 1` (recommended with unlimited
    5G tethers + Steam/keep-alive downloaders that open all sockets at
    `t=0s`) to spread `bulk_domain` and `> bulk_conns` immediately while
    keeping normal `1–4`-connection traffic on the primary until busy.

  So while the WAN is unburdened, extra links stay untouched; once WAN
  download or upload saturates, bulk and new flows overflow cleanly onto
  the extra links.
- **Other modes.** `dest`: hash of device + destination network over all
  links (bulk connections still spread); a single site may land entirely on
  a slower link. `conn`: every connection on its own (most throughput, a
  site may see two public IPs, some logins break). `host`: a whole device on
  one link.
- **Capacity.** Learned per link and direction (Mbit/s), starting at
  `capacity` / `capacity_up`: a sustained rate (30 s EWMA) above the
  estimate raises it; a link showing latency (`rtt_load`, 80 ms over its
  frozen quiet baseline) or loss (`loss_bad`) while active in a direction
  lowers that direction's estimate toward what it actually carries (even
  when configured capacity was overstated); an idle link drifts back to
  the configured value.
- **Weights.** `weight_mode auto`: learned capacity × a smoothed health
  factor (1, down to 0.25 when latency passes `rtt_bad` or loss
  `loss_bad`); in `auto` overflow mode while the primary is saturated,
  weights shift immediately to **available headroom** (`cap - rate`,
  clamped by `min_weight` 10 % on WAN and `max_weight` 90 % on extra
  links) so new overflow connections fill spare tether bandwidth instead
  of piling onto a full WAN. Elsewhere, weights move only by `min_step`
  (15) points and at most every `hold_time` (180) s; link up/down or
  saturation transitions apply at once. `fixed`: the `weight` options.
- **Marks.** A `prerouting` chain (priority mangle + 1, after pbr) sees
  each new connection from the LAN bridge once and picks a link (20-bucket
  nftables vmaps, interleaved). Link *N* sets conntrack mark bit `N << 24`
  (mask `0x0f000000`); later packets copy it to the packet mark. Unmarked
  connections use the main routing table (main WAN). Weight changes only
  rewrite the small choice chains; connection counts and learned sets are
  never flushed.
- **Routing.** Per link: table `199+N` with the link's default route;
  `ip rule` 5099 (`suppress_prefixlength 0`, so LAN/local and other
  specific routes still win), 5100 (`fwmark N<<24/0x0f000000 lookup
  199+N`), 5103 (explicit local device bindings), and 5104 (`from <link
  address>`). Router failover uses an output route chain after initial
  routing, rather than early catch-all IP rules. Rules are removed
  when the link goes down.
- **NAT / MTU.** IPv4 and IPv6 are masqueraded out each extra link (a phone
  hands out one IPv6 /64 and no prefix delegation). TCP MSS is clamped
  both ways immediately at link up using `mtu_default` (1400), then
  refined by path MTU probing (ICMP sizes + kernel learned PMTU).
- **Flow offload.** Extra-link netdevs are kept out of fw4's flowtable
  (software flow offload breaks IPv6 masquerade over them); the main WAN
  keeps offloading.
- **Health.** Every `interval` s, 3 pings per link and family through the
  link (rotating targets; a second target when the first gives nothing).
  `fail_count` bad rounds mark that family down; `ok_count` good rounds
  restore it. On **single-stack** links, aggregate traffic above `alive_kbps`
  can suppress ICMP rate-limit failures. On **dual-stack** links, IPv4 and
  IPv6 rely on their independent probes: mixed interface counters cannot
  establish which family is actually working.
- **WAN failure.** With the main WAN down or without Internet, new LAN
  connections use healthy links. The default `router_failover '1'` also
  covers router-originated Internet traffic, including DoH, DoT, HTTPS and
  other applications; there is no separate HTTPS opt-in or port list.
  Output routing only marks new connections already headed for the failed
  WAN. VPN-selected interfaces and existing policy marks are not overridden,
  and specific local/LAN/VPN routes in `main` keep precedence. Explicit
  device bindings and health probes stay on their own uplinks. Backup
  connection marks are remembered only when packets actually exit that
  backup, and established connections retain their path on recovery.
  Router TCP SYN packets use the backup's discovered MSS limit too.
  Disable `router_failover` to leave router-originated connections alone.
  The tether interfaces use `peerdns 0`; configure public upstream DNS
  resolvers (or working DoH/DoT proxies), rather than ISP-only resolvers.
- **Phones.** A hotplug script binds a new netdev whose driver is in
  `driver` (rndis_host, cdc_ether, cdc_ncm, ipheth) to the first link whose
  device is gone, or creates a new link (`tetherN`, up to `max_links`) with
  netifd interfaces in the `wan` zone. Every replug re-reads gateway,
  addresses and prefix. iPhones need `kmod-usb-net-ipheth` and `usbmuxd`.

Logging: state changes at notice level, routine weight/learning moves at
debug.

Never balanced: traffic not from the configured `lan_devices`, the router's own traffic,
inbound/port-forwarded connections, destinations that are local, private,
CGNAT/Tailscale (100.64/10, fd7a:115c:a1e0::/48), ULA, link-local,
multicast, the LAN's own IPv6 prefixes, connections already marked by
pbr/VPN/Tailscale (`mark & 0x00ff0000`), `exclude_host`, `exclude_dest`,
`exclude_domain`.

## Install

### Signed `apk` repository (recommended — supports `apk upgrade`)

One-time setup on OpenWrt 25.12+:

```sh
wget -O /etc/apk/keys/linkpool.pem https://vikk20.github.io/linkpool/linkpool.pem
echo "https://vikk20.github.io/linkpool/packages.adb" > /etc/apk/repositories.d/linkpool.list
apk update
apk add linkpool
```

Keep up to date with `apk update && apk upgrade`.

On first install, it creates network interfaces `tether` (DHCP) and `tether6`
(DHCPv6, `reqprefix no`) on `usb0` if missing, adds them to the `wan` zone,
adds the two fw4 includes, and starts the service. Plug in the phone and turn
on USB tethering.

### Prebuilt `.apk` or from source

Download `linkpool-<version>.apk` from
[releases](https://github.com/Vikk20/linkpool/releases) and install on the
router (add `--allow-untrusted` if you didn't install `linkpool.pem` into
`/etc/apk/keys/`):

```sh
apk add --allow-untrusted ./linkpool-<version>.apk
```

Build from source without an SDK (needs `apk-tools` 3 with `apk mkpkg`, e.g.
on a Linux PC or `alpine:edge`; OpenWrt's own `apk` lacks `mkpkg`):

```sh
./build-apk.sh            # -> dist/linkpool-<version>.apk
```

Or drop the directory into an OpenWrt SDK/buildroot feed (`Makefile`).
`/lib/upgrade/keep.d/linkpool` preserves files across `sysupgrade` for
hand-installed copies.

## Testing

Run shell syntax, `shellcheck`, JSON validation, `ucode` compilation, and
unit tests locally (using `alpine:edge` or any host with `ucode` + `shellcheck`):

```sh
./test/check.sh
```

See [CHANGELOG.md](CHANGELOG.md) for release history.

Optional packet-level tests on a Linux system with root, network namespaces,
`ip`, `nft`, `ucode`, `ping`, `wget` and `nslookup`:

```sh
sh test/router-routing.sh
```

These create isolated interfaces and firewall tables inside a temporary network
namespace. They do not replace the running daemon or change host routing.

## Configuration (`/etc/config/linkpool`)

`config global 'global'`

| option | default | |
|---|---|---|
| enabled | 1 | 0 = no new connections to extra links (existing ones finish) |
| scope | lan | `lan` (every device) or `hosts` (MACs in `list host`) |
| lan_devices | br-lan | UCI list of managed LAN/guest bridges; legacy `lan_device` remains a fallback |
| balance | auto | `auto` (primary + overflow), `dest`, `conn`, `host` |
| primary | – | link name; default the main WAN |
| overflow_at | 80 | % of the primary's capacity (or bufferbloat) at which overflow starts in that direction |
| spill_idle | 0 | 0 = strict overflow catcher (bulk stays on primary while idle); 1 = always spread bulk |
| learn_upload | 1 | remember uploading destinations, spread their bulk by upload capacity |
| rtt_load | 80 | ms over the idle baseline that marks a busy link at capacity |
| weight_mode | auto | `auto` or `fixed` |
| interval | 10 | seconds between health rounds |
| fail_count / ok_count | 4 / 2 | rounds to go down / up |
| alive_kbps | 1000 | single-stack receive rate that overrides failed pings; dual-stack families use independent probes (0 = off) |
| rtt_bad / loss_bad | 400 / 20 | ms / % where a link's share starts to shrink |
| probe4 / probe6 | 1.1.1.1 8.8.8.8 / 2606:4700:4700::1111 2001:4860:4860::8888 | ping targets (lists) |
| bulk_domain | googleapis.com … | spread from the first connection (needs `dnsmasq-full`; otherwise ignored, with a warning in `status`) |
| bulk_conns | 4 | spread a device's connections to one destination network beyond this many (0 = off) |
| min_step / hold_time | 15 / 180 | auto weights: smallest change (points), shortest time between changes (s) |
| exclude_host / exclude_dest / exclude_domain | – | always on the main WAN |
| router_failover | 1 | fail over new router-originated Internet connections after initial routing; includes DoH/DoT and other protocols |
| driver | rndis_host cdc_ether cdc_ncm ipheth | netdev drivers treated as tethering |
| max_links | 3 | |

`config main 'wan'`: `iface4` (wan), `iface6` (wan_6), `stats_method`
(`ethtool` = switch MIB of `stats_device`, correct with hardware/software
offload; or `netdev`), `capacity` / `capacity_up` (Mbit/s, starting
estimates), `weight`, `min_weight`.

`config link '<name>'`: `index` (1–15: mark bit and table 199+index),
`iface4`, `iface6`, `label`, `capacity`, `capacity_up`, `weight`, `max_weight`,
`mtu` (`auto` or a number), `mtu_default`, `auto_bind`, `enabled`, `upload`
(`0`: no upload-weighted or learned-upload connections on this link while
another link can take them; download ACKs and requests still use it).

### Multiple LANs and status

To include a guest bridge in the existing connection policy:

```uci
config global 'global'
        list lan_devices 'br-lan'
        list lan_devices 'br-guest'
```

This does not create guest networks or change their firewall isolation.
IPv4 subnet and IPv6 prefix accounting includes all managed interfaces.

Status exposes `primary4`/`primary6` independently, plus each link's
`active4`/`active6`, `primary4`/`primary6` and `role4`/`role6`. A usable primary
is `null` when that family has no healthy selected link. Aggregate link
activity is true if either family is active; the legacy top-level `primary`
prefers IPv4 when available. **Active means eligible for new connections**;
existing connections can still carry traffic on a link now shown as standby.

### IPv6 client default-route advertisements

A healthy IPv6 uplink and working NAT6 on the router do not establish that
LAN clients receive a usable default route. With only a ULA prefix on a LAN,
odhcpd's default `ra_default=0` can advertise a zero router lifetime even
while the phone's IPv6 connection works.

For a LAN intended to use NAT6, configure its existing RA server explicitly:

```sh
uci set dhcp.lan.ra_default='1'
uci commit dhcp
/etc/init.d/odhcpd reload
```

`1` ignores the absence of a public LAN prefix but still checks for an
upstream default route. `2` also ignores the missing upstream route, so it
is not the general recommendation for this case. Keep intentionally local-only
IPv6 or disabled guest RA policies as configured.

`status` exposes per-interface `lan_ipv6` diagnostics (`ra_state`, RA mode,
`ra_default`, and prefix observations). It reports an actionable warning
when a healthy IPv6 uplink coexists with a ULA-only RA-server LAN whose
client default-route advertisement is suppressed. DHCP settings refresh
with the normal polling cycle after the saved configuration changes.

These checks are **advisory odhcpd configuration diagnostics**, not a capture
of advertisements or proof of end-to-end client connectivity. Disabled,
relay/external, inactive and explicitly zero-lifetime RA policies are reported
without changing them. Verify from a LAN client as well as from the router.

## CLI

```
linkpool status | json | on | off | scope lan | scope hosts MAC... |
         balance auto|dest|conn|host | weights auto | weights NAME=PCT... | reload
```

## ubus API (`linkpool`)

ACL group `linkpool` (`/usr/share/rpcd/acl.d/linkpool.json`): read =
`status`, write = `set`, `reload`.

- `status` → `{ enabled, scope, hosts[], balance, primary, busy, busy_dn,
  busy_up, primary_util, primary_util_dn, primary_util_up, overflow_at,
  spill_idle, weight_mode, interval, bulk_conns, active, rx_bps, tx_bps,
  flows_total, learned_upload, exclude_*[], bulk_domain[], warnings[],
  events[{t,msg}], links[] }`; each link: `{ name, label, main, index, mark,
  table, iface4, iface6, device, up, up4, up6, addr4, addr6, gw4, gw6,
  healthy, active, role (primary|overflow|balanced|standby), primary, state
  (healthy|degraded|no-internet|checking|down), health4/health6 {state, rtt,
  base_rtt, loss, degraded, factor}, weight, weight4, weight6 (% of spread
  connections, download), weight_up4, weight_up6, capacity, capacity_up
  (configured), capacity_est, capacity_up_est (learned, Mbit/s), rx_bps,
  tx_bps, rx_bytes, tx_bytes, flows, mtu4, mtu6, since, stats }`. Rates are
  bits/s over the last round.
- `set {enabled?, spill_idle?, scope?, hosts?[], exclude_host?[], balance?
  (auto|dest|conn|host), weight_mode?, weights?{link: pct}}` → `{ ok,
  status | error }`; saved to uci and applied at once.
- `reload` re-reads `/etc/config/linkpool`; `kick` re-reads interfaces
  (hotplug).

## Limitations

- One connection = one link. A single TCP download never exceeds one
  link's speed; multi-connection downloads and many clients do. Traffic
  inside a single VPN/WARP/WireGuard tunnel shares one socket and stays on
  one link (split-tunnel bulk apps outside the VPN to aggregate).
- A download or upload from one site over `bulk_conns` or fewer
  connections uses one link (the primary in `auto` mode). Use `conn` for
  maximum throughput at the cost of session stability.
- Upload-heavy destinations are recognised after the fact (from finished
  or running flows via `nf_conntrack_acct=1`, scanned every 15 s off the event loop). In
  `auto` mode, if only upload is saturated (`busy_up`), new and bulk
  uploads already overflow by upload capacity immediately; when both
  directions are saturated, the first ~1.5 MB of a new upload starts on
  download weights until learned.
- Extra links are NATed (IPv4 and IPv6): LAN devices appear with the
  phone's address; inbound connections only via the main WAN.
- Extra links are excluded from flow offloading (CPU forwards them).
  Hardware offload of the main WAN bypasses SQM and the kernel's netdev
  counters; linkpool reads the switch MIB for its rates.
- When a link drops, its connections are reset (masquerade); new ones go
  elsewhere within one health round (instantly on unplug).
- The health check costs ~1 KB per link every 10 s.

## License

GPL-2.0-only
