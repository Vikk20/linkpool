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

- **Marks.** A `prerouting` chain (priority mangle + 1, after pbr) sees
  each new connection from the LAN bridge once and picks a link from a
  20-bucket nftables vmap. Link *N* sets conntrack mark bit `N << 24`
  (mask `0x0f000000`); later packets copy it to the packet mark. Unmarked
  connections use the main routing table (main WAN).
- **Routing.** Per link: table `199+N` with the link's default route;
  `ip rule` 5099 (`suppress_prefixlength 0`, so LAN/local routes still win),
  5100 (`fwmark N<<24/0x0f000000 lookup 199+N`), 5102 (`from <link address>`).
  Rules are removed when the link goes down.
- **NAT / MTU.** IPv4 and IPv6 are masqueraded out each extra link (a phone
  hands out one IPv6 /64 and no prefix delegation). Path MTU is probed at
  link up (ICMP sizes + the kernel's learned PMTU) and TCP MSS is clamped
  both ways on that link.
- **Flow offload.** Extra-link netdevs are kept out of fw4's flowtable
  (software flow offload breaks IPv6 masquerade over them); the main WAN
  keeps offloading.
- **Health.** Every `interval` s, 3 pings per link and family through the
  link (rotating targets). `fail_count` bad rounds = down (no new
  connections, IPv4 and IPv6 separately); `ok_count` good rounds = up.
  Latency above `rtt_bad` or loss above `loss_bad` scales a link's share
  down smoothly (to 25 % at worst).
- **Weights.** `auto`: by capacity (configured Mbit/s, raised by a
  sustained observed rate; an idle link never lowers it) times a smoothed
  health factor; the main WAN keeps at least `min_weight` % while healthy,
  an extra link at most `max_weight` %. Weights move only by `min_step`
  (15) points or more and at most every `hold_time` (180) s; a link
  going up or down applies at once. Routine weight changes are logged at
  debug level, state changes at notice. If the main WAN has no internet, every
  new connection goes to the healthy links and the router's own DNS/NTP
  (`router_failover`) too. `fixed`: the `weight` options.
- **Balance mode.**
  - `dest` (default): hash of client MAC + destination network (/24, /64),
    so a site always sees one public IP (logins, banking, games, VoIP keep
    working). Different sites land on different links in proportion to the
    weights, but a single site — or a handful of sites — can all hash to
    the same link, so one device downloading from one place may use only
    one link. Multi-connection downloads still spread: once a device has
    more than `bulk_conns` (4) connections open to one destination network,
    the rest are placed per connection (`ct count`). Destinations resolved
    from `bulk_domain` are spread from the first connection (needs
    `dnsmasq-full` and clients that use the router's dnsmasq).
  - `conn`: every new connection picks a link on its own (round robin by
    weight). Most throughput, but a site may see the client's connections
    come from two public IPs (some logins/banking sessions break).
  - `host`: hash of client MAC — a whole device on one link.
- **Phones.** A hotplug script binds a new netdev whose driver is in
  `driver` (rndis_host, cdc_ether, cdc_ncm, ipheth) to the first link whose
  device is gone, or creates a new link (`tetherN`, up to `max_links`) with
  netifd interfaces in the `wan` zone. Every replug re-reads gateway,
  addresses and prefix. iPhones need `kmod-usb-net-ipheth` and `usbmuxd`.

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
apk add --allow-untrusted ./linkpool-1.0.1-r1.apk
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
| balance | dest | `dest`, `conn`, `host` |
| weight_mode | auto | `auto` or `fixed` |
| interval | 10 | seconds between health rounds |
| fail_count / ok_count | 3 / 2 | rounds to go down / up |
| rtt_bad / loss_bad | 400 / 20 | ms / % where a link's share starts to shrink |
| probe4 / probe6 | 1.1.1.1 8.8.8.8 / 2606:4700:4700::1111 2001:4860:4860::8888 | ping targets (lists) |
| bulk_domain | googleapis.com … | per-connection spreading in `dest` mode (dnsmasq nftset) |
| bulk_conns | 4 | `dest`/`host`: spread a device's connections to one destination network beyond this many (0 = off) |
| min_step / hold_time | 15 / 180 | auto weights: smallest change (points), shortest time between changes (s) |
| exclude_host / exclude_dest / exclude_domain | – | always on the main WAN |
| router_failover | 1 | router DNS/NTP via an extra link while the WAN has no internet |
| driver | rndis_host cdc_ether cdc_ncm ipheth | netdev drivers treated as tethering |
| max_links | 3 | |

`config main 'wan'`: `iface4` (wan), `iface6` (wan_6), `stats_method`
(`ethtool` = switch MIB of `stats_device`, correct with hardware/software
offload; or `netdev`), `capacity` (Mbit/s), `weight`, `min_weight`.

`config link '<name>'`: `index` (1–15: mark bit and table 199+index),
`iface4`, `iface6`, `label`, `capacity`, `weight`, `max_weight`,
`mtu` (`auto` or a number), `mtu_default`, `auto_bind`, `enabled`.

## CLI

```
linkpool status | json | on | off | scope lan | scope hosts MAC... |
         balance dest|conn|host | weights auto | weights NAME=PCT... | reload
```

## ubus API (`linkpool`)

ACL group `linkpool` (`/usr/share/rpcd/acl.d/linkpool.json`): read =
`status`, write = `set`, `reload`.

- `status` → `{ enabled, scope, hosts[], balance, weight_mode, interval,
  active, rx_bps, tx_bps, flows_total, exclude_*[], bulk_domain[],
  events[{t,msg}], links[] }`; each link: `{ name, label, main, index, mark,
  table, iface4, iface6, device, up, up4, up6, addr4, addr6, gw4, gw6,
  healthy, active, state (healthy|degraded|no-internet|checking|down),
  health4/health6 {state, rtt, loss, degraded, factor}, weight, weight4,
  weight6 (%), capacity, capacity_est, rx_bps, tx_bps, rx_bytes, tx_bytes,
  flows, mtu4, mtu6, since, stats }`. Rates are bits/s over the last round.
- `set {enabled?, scope?, hosts?[], exclude_host?[], balance?,
  weight_mode?, weights?{link: pct}}` → `{ ok, status | error }`; saved to
  uci and applied at once.
- `reload` re-reads `/etc/config/linkpool`; `kick` re-reads interfaces
  (hotplug).

## Limitations

- One connection = one link. A single TCP download never exceeds one
  link's speed; multi-connection downloads and many clients do.
- In `dest` mode a device's first `bulk_conns` connections to one
  destination network share a link; a download from a single site over
  fewer connections uses one link. Use `conn` for maximum throughput.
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
