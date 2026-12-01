# linkpool

Per-connection load balancing of a whole LAN across several internet uplinks
on OpenWrt: the main WAN plus extra links such as a phone on USB tethering.
Like [net-merge](https://github.com/net-merge/net-merge): no server, no
tunnel. Each new connection is put on one link and stays there; faster links
get more connections; links without internet get none.

Tested on OpenWrt 25.12 (apk, fw4/nftables, kernel 6.12), MediaTek MT7986
(aarch64_cortex-a53), PPPoE WAN + Android phone over USB (rndis_host),
IPv4 and IPv6.

## How it works

- **Policy (`balance auto`, default): primary first + overflow.** New
  connections go to the *primary* link — the main WAN while it is healthy
  (or `primary`), else the healthy link with the most capacity. Extra links
  take:
  - *bulk* traffic: once a device has more than `bulk_conns` (4)
    connections open to one destination network (/24, /64), the rest are
    spread per connection over all healthy links (`ct count`), weighted by
    their **download** capacity — or by their **upload** capacity for
    destinations that were seen uploading (`learn_upload`: a LAN flow with
    >3 MB sent and 4× more sent than received marks its /24 or /64 for an
    hour);
  - *overflow*: while the primary carries more than `overflow_at` (80) % of
    its capacity in either direction, new destinations are spread too
    (hash of device + destination network, so a site keeps one link).

  So one site over a few connections (logins, a speed test, a video call)
  behaves exactly like the main WAN alone, and many parallel connections or
  a saturated WAN add the other links' capacity.
- **Other modes.** `dest`: hash of device + destination network over all
  links (bulk connections still spread); a single site may land entirely on
  a slower link. `conn`: every connection on its own (most throughput, a
  site may see two public IPs, some logins break). `host`: a whole device on
  one link.
- **Capacity.** Learned per link and direction (Mbit/s), starting at
  `capacity` / `capacity_up`: a sustained rate (30 s EWMA) above the
  estimate raises it; a link busy in one direction (≥ 50 % of the estimate)
  whose latency climbs `rtt_load` (80) ms over its idle baseline, or whose
  loss passes `loss_bad`, is at capacity, so that direction's estimate moves
  down toward what it carries; an idle link drifts back to the configured
  value. An idle link's throughput never lowers its estimate.
- **Weights.** `weight_mode auto`: learned capacity × a smoothed health
  factor (1, down to 0.25 when latency passes `rtt_bad` or loss
  `loss_bad`); the main WAN keeps at least `min_weight` %, an extra link
  at most `max_weight` %. Weights move only by `min_step` (15) points and
  at most every `hold_time` (180) s; a link going up or down, or the
  primary becoming busy, applies at once. `fixed`: the `weight` options.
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
  199+N`), 5102 (`from <link address>`). Rules are removed when the link
  goes down.
- **NAT / MTU.** IPv4 and IPv6 are masqueraded out each extra link (a phone
  hands out one IPv6 /64 and no prefix delegation). Path MTU is probed at
  link up (ICMP sizes + the kernel's learned PMTU, falling back to the next
  probe target) and TCP MSS is clamped both ways on that link.
- **Flow offload.** Extra-link netdevs are kept out of fw4's flowtable
  (software flow offload breaks IPv6 masquerade over them); the main WAN
  keeps offloading.
- **Health.** Every `interval` s, 3 pings per link and family through the
  link (rotating targets; a second target when the first gives nothing).
  `fail_count` (4) bad rounds in a row = down (no new connections, IPv4
  and IPv6 separately); `ok_count` good rounds = up. A link that is
  receiving real traffic (`alive_kbps`, 1 Mbit/s) is never failed by its
  pings (ICMP rate limits or loss under load): its failed rounds don't
  count. A broken family on a busy link is then only detected once its
  traffic stops.
- **WAN failure.** With the main WAN down or without internet, every new
  connection goes to the healthy links, and the router's own DNS/NTP
  queries (`router_failover`, IPv4 and IPv6) are routed out a healthy link.
  The tether interfaces are created with `peerdns 0`, so the phone
  carrier's resolvers never become dnsmasq upstreams; for DNS to keep
  working with the WAN down, use upstream resolvers that answer from any
  network (e.g. public DNS), not only the ISP's.
- **Phones.** A hotplug script binds a new netdev whose driver is in
  `driver` (rndis_host, cdc_ether, cdc_ncm, ipheth) to the first link whose
  device is gone, or creates a new link (`tetherN`, up to `max_links`) with
  netifd interfaces in the `wan` zone. Every replug re-reads gateway,
  addresses and prefix. iPhones need `kmod-usb-net-ipheth` and `usbmuxd`.

Logging: state changes at notice level, routine weight/learning moves at
debug.

Never balanced: traffic not from `lan_device`, the router's own traffic,
inbound/port-forwarded connections, destinations that are local, private,
CGNAT/Tailscale (100.64/10, fd7a:115c:a1e0::/48), ULA, link-local,
multicast, the LAN's own IPv6 prefixes, connections already marked by
pbr/VPN/Tailscale (`mark & 0x00ff0000`), `exclude_host`, `exclude_dest`,
`exclude_domain`.

## Install

Prebuilt: download `linkpool-<version>.apk` from the
[releases](https://github.com/Vikk20/linkpool/releases), then on the router

```sh
apk add --allow-untrusted ./linkpool-1.1.1-r1.apk
```

It creates network interfaces `tether` (DHCP) and `tether6` (DHCPv6, no
prefix request) on `usb0` if missing, adds them to the `wan` zone, adds the
two fw4 includes and starts the service. Plug in the phone and turn on USB
tethering.

From source, without an SDK (needs apk-tools 3 with `apk mkpkg`, e.g. on a
Linux PC or in an `alpine:edge` container; the `apk` on OpenWrt itself is
built without `mkpkg`):

```sh
./build-apk.sh            # -> dist/linkpool-<version>.apk
```

or drop the directory into an OpenWrt SDK/buildroot feed (`Makefile`).

The package lists its files in `/lib/upgrade/keep.d/linkpool`, so a
hand-installed copy survives `sysupgrade`.

## Configuration (`/etc/config/linkpool`)

`config global 'global'`

| option | default | |
|---|---|---|
| enabled | 1 | 0 = no new connections to extra links (existing ones finish) |
| scope | lan | `lan` (every device) or `hosts` (MACs in `list host`) |
| lan_device | br-lan | |
| balance | auto | `auto` (primary + overflow), `dest`, `conn`, `host` |
| primary | – | link name; default the main WAN |
| overflow_at | 80 | % of the primary's capacity at which new destinations overflow |
| learn_upload | 1 | remember uploading destinations, spread their bulk by upload capacity |
| rtt_load | 80 | ms over the idle baseline that marks a busy link at capacity |
| weight_mode | auto | `auto` or `fixed` |
| interval | 10 | seconds between health rounds |
| fail_count / ok_count | 4 / 2 | rounds to go down / up |
| alive_kbps | 1000 | receive rate that counts as alive regardless of pings (0 = off) |
| rtt_bad / loss_bad | 400 / 20 | ms / % where a link's share starts to shrink |
| probe4 / probe6 | 1.1.1.1 8.8.8.8 / 2606:4700:4700::1111 2001:4860:4860::8888 | ping targets (lists) |
| bulk_domain | googleapis.com … | spread from the first connection (needs `dnsmasq-full`; otherwise ignored, with a warning in `status`) |
| bulk_conns | 4 | spread a device's connections to one destination network beyond this many (0 = off) |
| min_step / hold_time | 15 / 180 | auto weights: smallest change (points), shortest time between changes (s) |
| exclude_host / exclude_dest / exclude_domain | – | always on the main WAN |
| router_failover | 1 | router DNS/NTP via an extra link while the WAN has no internet |
| driver | rndis_host cdc_ether cdc_ncm ipheth | netdev drivers treated as tethering |
| max_links | 3 | |

`config main 'wan'`: `iface4` (wan), `iface6` (wan_6), `stats_method`
(`ethtool` = switch MIB of `stats_device`, correct with hardware/software
offload; or `netdev`), `capacity` / `capacity_up` (Mbit/s, starting
estimates), `weight`, `min_weight`.

`config link '<name>'`: `index` (1–15: mark bit and table 199+index),
`iface4`, `iface6`, `label`, `capacity`, `capacity_up`, `weight`, `max_weight`,
`mtu` (`auto` or a number), `mtu_default`, `auto_bind`, `enabled`.

## CLI

```
linkpool status | json | on | off | scope lan | scope hosts MAC... |
         balance auto|dest|conn|host | weights auto | weights NAME=PCT... | reload
```

## ubus API (`linkpool`)

ACL group `linkpool` (`/usr/share/rpcd/acl.d/linkpool.json`): read =
`status`, write = `set`, `reload`.

- `status` → `{ enabled, scope, hosts[], balance, primary, busy,
  primary_util, overflow_at, weight_mode, interval, bulk_conns, active,
  rx_bps, tx_bps, flows_total, learned_upload, exclude_*[], bulk_domain[],
  warnings[], events[{t,msg}], links[] }`; each link: `{ name, label, main,
  index, mark, table, iface4, iface6, device, up, up4, up6, addr4, addr6,
  gw4, gw6, healthy, active, role (primary|overflow|balanced|standby),
  primary, state (healthy|degraded|no-internet|checking|down),
  health4/health6 {state, rtt, base_rtt, loss, degraded, factor}, weight,
  weight4, weight6 (% of spread connections, download), weight_up4,
  weight_up6, capacity, capacity_up (configured), capacity_est,
  capacity_up_est (learned, Mbit/s), rx_bps, tx_bps, rx_bytes, tx_bytes,
  flows, mtu4, mtu6, since, stats }`. Rates are bits/s over the last round.
- `set {enabled?, scope?, hosts?[], exclude_host?[], balance? (auto|dest|conn|host),
  weight_mode?, weights?{link: pct}}` → `{ ok, status | error }`; saved to
  uci and applied at once.
- `reload` re-reads `/etc/config/linkpool`; `kick` re-reads interfaces
  (hotplug).

## Limitations

- One connection = one link. A single TCP download never exceeds one
  link's speed; multi-connection downloads and many clients do.
- A download or upload from one site over `bulk_conns` or fewer
  connections uses one link (the primary in `auto` mode). Use `conn` for
  maximum throughput at the cost of session stability.
- Upload-heavy destinations are recognised after the fact (from finished
  or running flows), so the first big upload to a new destination is
  spread by download capacity; in `auto` mode its first `bulk_conns`
  connections are on the primary anyway.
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
