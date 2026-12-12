// Unit tests for linkpoold core logic (run via LINKPOOL_TEST=test/unit.uc)
let failures = 0;
function ok(cond, msg) {
	if (!cond) { warn(`FAIL: ${msg}\n`); failures++; }
}
function eq(a, b, msg) {
	if (sprintf('%J', a) != sprintf('%J', b)) {
		warn(`FAIL: ${msg}: got ${sprintf('%J', a)}, expected ${sprintf('%J', b)}\n`);
		failures++;
	}
}
function has(str, sub, msg) {
	if (index(str, sub) < 0) { warn(`FAIL: ${msg}: missing '${sub}' in:\n${str}\n`); failures++; }
}
function lacks(str, sub, msg) {
	if (index(str, sub) >= 0) { warn(`FAIL: ${msg}: unexpected '${sub}' in:\n${str}\n`); failures++; }
}

// 1. quantize sums to BUCKETS even when min_weight + max_weight < 100
let q1 = quantize([ 50, 50 ]);
eq(q1, [ 10, 10 ], 'quantize 50/50');
let q2 = quantize([ 30, 50 ]);
let sum2 = 0; for (let x in q2) sum2 += x;
eq(sum2, BUCKETS, 'quantize <100% normalizes to BUCKETS');

// 2. byte_delta handles normal + 32-bit wraparound
eq(byte_delta(500, 100), 400, 'byte_delta normal');
eq(byte_delta(10, 4294967290), 16, 'byte_delta 32-bit wrap');
eq(byte_delta(10, 5000000000), null, 'byte_delta 64-bit reset returns null');
eq(byte_delta(10, 1000000), null, 'byte_delta low-half drop is a reset, not a wrap');

// 3. expand6 canonicalizes both zero-padded and compressed IPv6
eq(slice(expand6('2001:0db8:0001:0000:0000:0000:0000:0001'), 0, 4), [ '2001', 'db8', '1', '0' ], 'expand6 padded');
eq(slice(expand6('2001:db8:1::1'), 0, 4), [ '2001', 'db8', '1', '0' ], 'expand6 compressed');

// 4. parse_probe parses both BusyBox and iputils-ping formats
let bb = '@@ wan 4\n3 packets transmitted, 3 packets received, 0% packet loss\nround-trip min/avg/max = 10.1/12.5/15.0 ms\n';
let ipu = '@@ tether 4\n3 packets transmitted, 2 received, 33% packet loss\n64 bytes from 1.1.1.1: icmp_seq=1 ttl=57 time=20.0 ms\n64 bytes from 1.1.1.1: icmp_seq=2 ttl=57 time=30.0 ms\n';
let pr = parse_probe(bb + ipu);
eq(pr['wan/4'].recv, 3, 'parse_probe busybox recv');
eq(pr['tether/4'].recv, 2, 'parse_probe iputils recv');
ok(pr['tether/4'].rtt == 30, 'parse_probe median/upper rtt');

// 4b. parse_ethtool_bytes supports RxBytes and rx_bytes formats
eq(parse_ethtool_bytes('NIC statistics:\n     RxBytes: 12345\n     TxBytes: 67890\n'), [ 12345, 67890 ], 'ethtool RxBytes/TxBytes');
eq(parse_ethtool_bytes('NIC statistics:\n     rx_bytes: 111\n     tx_bytes: 222\n'), [ 111, 222 ], 'ethtool rx_bytes/tx_bytes');

// 5. directional busy + aggregate clear hysteresis
let g_base = {
	enabled: true, scope: 'lan', lan_device: 'br-lan', balance: 'auto',
	primary: null, overflow_at: 80, spill_idle: false, weight_mode: 'auto',
	rtt_load: 80, loss_bad: 20, learn_upload: true, bulk_conns: 4,
	bulk_domain: [], exclude_host: [], exclude_dest: [], exclude_domain: [], host: []
};
let l_wan = { name: 'wan', main: true, index: 0, mark: 0, dev: 'eth1', cap_dn: 100, cap_up: 20,
	rx_avg: 0, tx_avg: 0, rx_mbps: 0, tx_mbps: 0,
	wd4: 10, wd6: 10, wu4: 14, wu6: 14, h4: { avail: true, state: 'up' }, h6: { avail: true, state: 'up' } };
let l_tet = { name: 'tether', main: false, index: 1, mark: 0x01000000, dev: 'usb0', cap_dn: 100, cap_up: 10,
	rx_avg: 0, tx_avg: 0, rx_mbps: 0, tx_mbps: 0,
	wd4: 10, wd6: 10, wu4: 6, wu6: 6, mtu4: 1400, mtu6: 1400,
	h4: { avail: true, state: 'up' }, h6: { avail: true, state: 'up' } };

set_state(g_base, [ l_wan, l_tet ], { '4': null, '6': null });

// 5a. Idle: 0% tether in lp_first4, lp_spill4, lp_spillup4
let p0 = update_busy('4', 0, [ 0, 1 ]);
ok(!p0.busy && !p0.busy_dn && !p0.busy_up, 'idle not busy');
set_state(g_base, [ l_wan, l_tet ], { '4': p0, '6': p0 });
let objs_idle = {};
for (let o in nft_objects()) objs_idle[o.name] = o.rules;
lacks(objs_idle.lp_first4, 'lp_l1', 'idle lp_first4 stays on primary');
lacks(objs_idle.lp_spill4, 'lp_l1', 'idle lp_spill4 stays on primary');
lacks(objs_idle.lp_spillup4, 'lp_l1', 'idle lp_spillup4 stays on primary');

// 5b. Upload saturation only: 2 ticks >= 80% upload -> busy_up only, uses wu (14/6)
l_wan.tx_mbps = 18; l_wan.tx_avg = 10;
let p1 = update_busy('4', 0, [ 0, 1 ]);
ok(!p1.busy, '1 round not busy yet');
set_state(g_base, [ l_wan, l_tet ], { '4': p1, '6': p1 });
let p2 = update_busy('4', 0, [ 0, 1 ]);
ok(p2.busy_up && !p2.busy_dn, '2 rounds upload saturates busy_up only');
set_state(g_base, [ l_wan, l_tet ], { '4': p2, '6': p2 });
let objs_up = {};
for (let o in nft_objects()) objs_up[o.name] = o.rules;
has(objs_up.lp_spillup4, 'lp_l1', 'upload busy spills lp_spillup4 to tether');
has(objs_up.lp_first4, 'lp_l1', 'upload busy overflows lp_first4 to tether');
// Check tether gets 6 buckets (30%) from wu, NOT 10 buckets (50%) from wd
let m_up = match(objs_up.lp_spillup4, /lp_l1/g);
eq(length(m_up), 6, 'upload busy uses wu (6/20 buckets for tether)');

// 5c. Oscillation prevention: WAN drops to 40% (8 Mbps) while tether carries 8 Mbps -> sum = 16 Mbps (80% >= 60%) stays busy
l_wan.tx_mbps = 8; l_wan.tx_avg = 8; l_tet.tx_avg = 8;
p2.up.since = time() - 120;
set_state(g_base, [ l_wan, l_tet ], { '4': p2, '6': p2 });
for (let r = 0; r < 4; r++) {
	let px = update_busy('4', 0, [ 0, 1 ]);
	ok(px.busy_up, 'aggregate demand prevents premature clear');
	set_state(g_base, [ l_wan, l_tet ], { '4': px, '6': px });
}

// 5d. Download saturation only: known upload destinations stay on primary
l_wan.tx_mbps = 0; l_wan.tx_avg = 0; l_tet.tx_avg = 0;
l_wan.rx_mbps = 90; l_wan.rx_avg = 90;
let pd1 = { primary: 0, dn: { busy: true, n: 0, since: time(), util: 90 }, up: { busy: false, n: 0, since: 0, util: 0 }, busy: true, busy_dn: true, busy_up: false, util: 90, util_dn: 90, util_up: 0 };
set_state(g_base, [ l_wan, l_tet ], { '4': pd1, '6': pd1 });
let objs_dn = {};
for (let o in nft_objects()) objs_dn[o.name] = o.rules;
lacks(objs_dn.lp_spillup4, 'lp_l1', 'download-only busy keeps lp_spillup4 on primary');
has(objs_dn.lp_spill4, 'lp_l1', 'download-only busy spills lp_spill4 to tether');
has(objs_dn.lp_first4, 'lp_l1', 'download-only busy overflows lp_first4 to tether');
has(objs_dn.lp_first4, '@lp_up4', 'download-only busy protects @lp_up4 in lp_first4');

// 5e. Fast 1-round trigger at >= 95% instantaneous utilization
l_wan.tx_mbps = 19; l_wan.tx_avg = 5; l_wan.rx_mbps = 0; l_wan.rx_avg = 0;
set_state(g_base, [ l_wan, l_tet ], { '4': null, '6': null });
let pf = update_busy('4', 0, [ 0, 1 ]);
ok(pf.busy_up && !pf.busy_dn, '1 round >= 95% triggers busy_up immediately');

// 6. Headroom-weighted overflow pushes new flows onto tether when WAN is saturated
l_wan.min_weight = 10; l_wan.max_weight = 100;
l_tet.min_weight = 0; l_tet.max_weight = 90;
l_tet.cap_dn = 200; l_tet.cap_up = 10;
l_wan.cap_dn = 100; l_wan.cap_up = 100;
l_wan.rx_avg = 95; l_wan.rx_mbps = 95; l_tet.rx_avg = 0; l_tet.rx_mbps = 0;
l_wan.tx_avg = 95; l_wan.tx_mbps = 95; l_tet.tx_avg = 0; l_tet.tx_mbps = 0;
set_state(g_base, [ l_wan, l_tet ], { '4': null, '6': null });
let wh_dn = weights('4', [ 0, 1 ], false, true);
eq(wh_dn, [ 2, 18 ], 'headroom weights dn give 10%/90% (2/18 buckets) when WAN saturated');
let wh_up = weights('4', [ 0, 1 ], true, true);
eq(wh_up, [ 7, 13 ], 'headroom weights up give 33%/67% (7/13 buckets) when WAN saturated and tether cap_up=10');

// 7. learn_capacity requires 2 congested rounds to lower (even below 25% of peak) and drifts down when idle
let l_cap = {
	name: 'tether', main: false, capacity: 100, capacity_up: 10,
	cap_dn: 235, cap_up: 10, rx_avg: 40, tx_avg: 1, loaded_n: 0,
	h4: { avail: true, state: 'up', rtt: 180, base: 40, loss: 0 },
	h6: { avail: false, state: 'down', rtt: null, base: null, loss: 0 }
};
set_state(g_base, [ l_cap ], { '4': null, '6': null });
learn_capacity();
ok(l_cap.cap_dn == 235, '1 congested round does not lower cap_dn');
learn_capacity();
ok(l_cap.cap_dn < 235, '2 congested rounds lower cap_dn even at 40/235 (17%)');
l_cap.cap_dn = 235; l_cap.rx_avg = 0; l_cap.tx_avg = 0; l_cap.h4.rtt = 40;
learn_capacity();
ok(l_cap.cap_dn < 235, 'idle link drifts down toward configured capacity');

// 8. lan_v6_src matches non-/64 prefixes (/60, /56) and excludes other subnets
let pfxs60 = [ parse_v6_pfx('2403:d4c0:bbbb:5e00::/60') ];
ok(lan_v6_src('2403:d4c0:bbbb:5e0f::1234', {}, pfxs60), 'lan_v6_src matches /60 subnet');
ok(!lan_v6_src('2403:d4c0:bbbb:5e10::1234', {}, pfxs60), 'lan_v6_src rejects outside /60');

// 9. update_busy suppresses busy/overflowing when only 1 candidate link is up
l_wan.rx_mbps = 98; l_wan.rx_avg = 98;
set_state(g_base, [ l_wan ], { '4': null, '6': null });
let p_single = update_busy('4', 0, [ 0 ]);
ok(!p_single.busy && !p_single.busy_dn, 'single link does not report busy overflowing');

// 10. lan_src: only the LAN's own IPv4 subnets once known (not VPN / other private)
eq(ip4_int('192.168.1.10'), 3232235786, 'ip4_int');
eq(ip4_int('1.2.3'), null, 'ip4_int rejects malformed');
set_lan4([ [ ip4_int('192.168.1.0'), 0xffffff00 ] ]);
ok(lan_src('192.168.1.50', {}), 'lan_src inside LAN /24');
ok(!lan_src('10.8.0.2', {}), 'lan_src rejects VPN / other private range');
ok(!lan_src('192.168.1.1', { '192.168.1.1': true }), 'lan_src rejects router own address');
set_lan4([]);
ok(lan_src('10.8.0.2', {}), 'lan_src falls back to RFC 1918 when LAN unknown');
eq(expand6('2001:0db8::00ff:0'), [ '2001', 'db8', '0', '0', '0', '0', 'ff', '0' ], 'expand6 canonical without regex');

// 11. flows helper output (awk) -> per-link counts from LAN subnet sources only
let fo = getenv('LINKPOOL_FLOWS_OUT');
if (fo) {
	let lw = { name: 'wan', main: true, index: 0, flows: 0 }, lt = { name: 'tether', index: 1, flows: 0 };
	set_state({ learn_upload: false }, [ lw, lt ], { '4': null, '6': null });
	set_lan4([ [ ip4_int('192.168.1.0'), 0xffffff00 ] ]);
	flows_apply(require('fs').readfile(fo), 1000);
	eq(lw.flows, 2, 'flows: two public LAN flows unmarked (WAN), VPN source excluded');
	eq(lt.flows, 1, 'flows: one flow marked for link 1');
	set_lan4([]);
}

// 12. quality: bufferbloat over the link's own idle baseline cuts its share
set_state({ rtt_bad: 400, rtt_load: 80, loss_bad: 20 }, [], { '4': null, '6': null });
ok(quality({ rtt: 60, base: 50, loss: 0 }) == 1, 'quality: near baseline = 1');
ok(quality({ rtt: 500, base: 50, loss: 0 }) < 0.3, 'quality: 50 ms idle at 500 ms is heavily penalised');
ok(quality({ rtt: 2000, base: 50, loss: 0 }) == 0.25, 'quality floor 0.25');
ok(quality({ rtt: 300, base: 280, loss: 0 }) == 1, 'quality: high but steady latency (satellite-like) not penalised');
ok(quality({ rtt: 50, base: 50, loss: 40 }) == 0.5, 'quality: loss penalty');

// 13. a bloated link (rtt over base + rtt_load) is weighted at what it carries
{
	let h_ok = { avail: true, state: 'up', rtt: 21, base: 21, loss: 0, factor_s: 1.0 };
	let h_bl = { avail: true, state: 'up', rtt: 400, base: 55, loss: 0, factor_s: 0.4 };
	let w0 = { name: 'wan', main: true, index: 0, cap_dn: 100, cap_up: 100, rx_avg: 104, rx_mbps: 104, tx_avg: 2, tx_mbps: 2,
		min_weight: 10, max_weight: 100, h4: h_ok, h6: { avail: false } };
	let t1 = { name: 'tether', main: false, index: 1, cap_dn: 144, cap_up: 10, rx_avg: 23, rx_mbps: 23, tx_avg: 1, tx_mbps: 1,
		min_weight: 0, max_weight: 90, h4: h_bl, h6: { avail: false } };
	set_state({ weight_mode: 'auto', rtt_load: 80, loss_bad: 20, rtt_bad: 400 }, [ w0, t1 ], { '4': null, '6': null });
	let wh = weights('4', [ 0, 1 ], false, true);
	ok(wh[1] * 100 / BUCKETS <= 30, `bloated tether gets a small share while both are full (got ${wh[1] * 100 / BUCKETS}%)`);
	h_bl.rtt = 60; h_bl.factor_s = 1.0;
	let wh2 = weights('4', [ 0, 1 ], false, true);
	ok(wh2[1] * 100 / BUCKETS >= 80, `healthy tether with headroom takes the overflow (got ${wh2[1] * 100 / BUCKETS}%)`);
}

// 14. object order: a chain comes after every chain it jumps to, so
// destroy_all() (reverse order) never deletes a chain still referenced
{
	let lw = { name: 'wan', main: true, index: 0, wd4: 15, wd6: 15, wu4: 20, wu6: 20, mtu4: null, mtu6: null };
	let lt = { name: 'tether', main: false, index: 1, mark: 1 << 24, dev: 'usb0', wd4: 5, wd6: 5, wu4: 0, wu6: 0, mtu4: 1372, mtu6: 1500 };
	let pl = { primary: 0, busy: true, busy_dn: true, busy_up: false };
	set_state({ balance: 'auto', learn_upload: true, spill_idle: true, enabled: true, scope: 'lan', lan_device: 'br-lan',
		bulk_conns: 4, host: [], exclude_host: [], exclude_dest: [] }, [ lw, lt ], { '4': pl, '6': pl });
	let objs = nft_objects(), pos = {};
	for (let i = 0; i < length(objs); i++) pos[objs[i].name] = i;
	let bad = [];
	for (let i = 0; i < length(objs); i++) {
		if (objs[i].kind != 'chain') continue;
		for (let m in (match(objs[i].rules, /(goto|jump) (lp_[a-z0-9]+)/g) ?? []))
			if (pos[m[2]] != null && pos[m[2]] > i) push(bad, `${objs[i].name}->${m[2]}`);
	}
	eq(bad, [], 'every chain is listed after the chains it jumps to');
}

// 15. Router HTTPS/DoH failover is opt-in, local-only, and per address family.
{
	let cfg = { enabled: true, router_failover: true, router_failover_https: true };
	let wan = { name: 'wan', main: true, h4: { state: 'down' }, h6: { state: 'up' } };
	let phone = { name: 'tether', main: false, mark: 1 << 24, table: 200, dev: 'usb0',
		addr4: '192.0.2.2', gw4: '192.0.2.1', addr6: '2001:db8::2', gw6: 'fe80::1',
		h4: { state: 'up' }, h6: { state: 'up' } };
	function rules(fam) {
		set_state(cfg, [ wan, phone ], { '4': null, '6': null });
		return join('\n', want_rules(fam).r);
	}
	let r = rules('4');
	for (let proto in [ 'tcp', 'udp' ]) {
		has(r, `priority 5101 iif lo ipproto ${proto} dport 443 lookup main suppress_prefixlength 0`, 'HTTPS preserves specific local/VPN routes');
		has(r, `priority 5102 iif lo ipproto ${proto} dport 443 lookup 200`, 'HTTPS uses the healthy backup for router traffic');
	}
	has(r, 'iif lo ipproto udp dport 53 lookup 200', 'plain DNS failover remains');
	has(r, 'iif lo ipproto tcp dport 53 lookup 200', 'TCP DNS failover remains');
	has(r, 'iif lo ipproto udp dport 123 lookup 200', 'NTP failover remains');
	lacks(rules('6'), 'dport 443', 'healthy IPv6 WAN is not redirected by IPv4 failure');

	wan.h6.state = 'down';
	has(rules('6'), 'iif lo ipproto tcp dport 443 lookup 200', 'IPv6 DoH uses healthy IPv6 backup');
	phone.h6.state = 'down';
	lacks(rules('6'), 'dport 443', 'unhealthy IPv6 backup is not used');
	has(rules('4'), 'dport 443', 'unhealthy backup IPv6 does not block its healthy IPv4');

	phone.h4.state = 'down';
	lacks(rules('4'), 'dport 443', 'unhealthy IPv4 backup is not used');
	phone.h4.state = 'up';
	phone.gw4 = null;
	lacks(rules('4'), 'dport 443', 'backup without a gateway is not used');
	phone.gw4 = '192.0.2.1';
	wan.h4.state = 'up';
	lacks(rules('4'), 'dport 443', 'healthy primary has no HTTPS failover rules');
	wan.h4.state = 'down';

	cfg.enabled = false;
	lacks(rules('4'), 'dport 443', 'disabled Linkpool does not redirect HTTPS');
	cfg.enabled = true;
	cfg.router_failover = false;
	lacks(rules('4'), 'dport 443', 'disabled router failover does not redirect HTTPS');
	cfg.router_failover = true;
	cfg.router_failover_https = false;
	lacks(rules('4'), 'dport 443', 'HTTPS failover is opt-in');
	has(rules('4'), 'iif lo ipproto udp dport 53 lookup 200', 'opting out preserves existing DNS failover');
	delete cfg.router_failover_https;
	lacks(rules('4'), 'dport 443', 'existing configurations retain legacy behaviour');
}

if (failures) { warn(`${failures} test(s) failed\n`); die(`${failures} unit test(s) failed`); }
print('ALL UNIT TESTS PASSED\n');
return 0;
