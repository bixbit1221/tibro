# Tibro VPN

Xray-based VPN management panel for OpenWrt with LuCI web interface.

## Features
- Multi-provider subscription support (Remnawave, Happ format, and custom providers)
- Web UI for switching nodes, viewing ping/latency, and updating subscriptions
- FakeDNS-based traffic routing for common streaming services
- TPROXY-based transparent proxying

## Installation
1. Copy the files to the corresponding paths on your OpenWrt router (preserving directory structure).
2. Copy `etc/tibro/tibro.conf.example` to `etc/tibro/tibro.conf` and fill in your actual subscription URLs.
3. Enable and start the service:
   `/etc/init.d/tibro-xray enable`
   `/etc/init.d/tibro-xray start`
4. Access the web UI via LuCI: Services -> Tibro VPN.

## Requirements
- OpenWrt with LuCI (JS-based views, LuCI 19+)
- xray-core installed at /usr/bin/xray
- curl, awk (busybox is fine)

## Security note
Never commit your real `tibro.conf` (with actual subscription URLs/credentials) to a public repository. Use `tibro.conf.example` as a template only.

## Enabling the watchdog and log trimming

```sh
chmod +x /etc/tibro/watchdog.sh /etc/tibro/logtrim.sh
(crontab -l 2>/dev/null; echo '* * * * * /etc/tibro/watchdog.sh >/dev/null 2>&1'; echo '0 * * * * /etc/tibro/logtrim.sh'; echo '0 */6 * * * sh /etc/tibro/update-sub.sh >> /var/log/tibro.log 2>&1') | crontab -
/etc/init.d/cron restart
```

## Reliability

- **Node switching is serialized.** `switch-node.sh` takes a lock (BusyBox `flock`) and delegates the (re)start to procd (`/etc/init.d/tibro-xray restart`), so quick consecutive switches can no longer leave two xray processes behind.
- **Fast start.** The init script waits for the WAN interface via `ubus` instead of pinging an external host (which may be blocked), so a restart takes seconds.

## Auto-failover watchdog

`etc/tibro/watchdog.sh` runs from cron once a minute and keeps the router online when the active node stops passing data.

1. It resolves a random name through the local resolver (dnsmasq -> xray DNS inbound -> active node). A timeout means the tunnel is not passing data.
2. After 3 failed checks in a row it first makes sure the plain internet works (ping 8.8.8.8 / 77.88.8.8). If the uplink itself is down, switching nodes would not help, so it does nothing.
3. Otherwise it measures the latency of the active provider's nodes (via the `tibro-api` ping), tries the closest ones in order (up to 5) and after each switch checks that DNS works through the tunnel again.
4. A node that failed is excluded for 30 minutes (state lives in `/tmp/tibro-wd`, so it resets on reboot).
5. If xray is not running while the TPROXY rules are loaded (clients would have no internet at all), it restarts xray.

It stays out of the way when Tibro was stopped on purpose (no nft table) or while a switch is already running.

Manual test (switches to the closest working node; internet may drop for a few minutes if several nodes fail in a row):

```sh
sh /etc/tibro/watchdog.sh --force
grep watchdog /var/log/tibro.log | tail
```

Tunables at the top of the script: `MAX_FAILS`, `BAN_SEC`, `MAX_TRY`.

Limitation: the health check is DNS through the tunnel (UDP). A node that resolves names but breaks plain TCP traffic would not be detected.

## Log maintenance and memory

On OpenWrt `/var/log` lives in RAM. The xray access log is therefore disabled (`"access": "none"` in the generated config): on a 256 MB router it grew to about 44 MB and contributed to xray being killed by the kernel OOM killer. Errors still go to `/var/log/tibro-xray-error.log`.

`etc/tibro/logtrim.sh` (hourly via cron) keeps `tibro.log`, `tibro-xray-error.log` and `tibro-health.log` small: a file above 512 KB is cut to its last 300 lines.

## Ping and node types

- Node ping resolves hostnames with DNS-over-HTTPS (dns.google, pinned to 8.8.8.8), so it does not depend on the active tunnel and is not fooled by tampered plain DNS. Answers pointing to loopback count as unreachable. If the TCP connect fails, ICMP is used as a fallback.
- Supported node types: VLESS (tcp, ws, grpc, xhttp) and Hysteria2 (shown with the `hysteria` badge). Hysteria2 runs over UDP, so a TCP/ICMP ping says little about whether it works; the watchdog's DNS-through-tunnel check is the reliable signal.


## Failover across subscriptions

The watchdog first looks for a working node inside the active provider. If that provider has no working node left (every candidate fails the DNS-through-tunnel check), it tries the nodes of the other configured subscriptions in the order Remnawave, Happ, Provider 3 and picks the closest one that passes. A provider counts as configured when its `SUB_*` URL is set in `tibro.conf` and its node file is not empty.

Nodes that fail are excluded for 30 minutes. The watchdog does not switch back to the first subscription while the second one works; it only moves again when the current provider has no working node.

Dry run (prints the candidates per provider, switches nothing):

    sh /etc/tibro/watchdog.sh --dry

Forced run (really switches, internet may drop for a minute or two):

    sh /etc/tibro/watchdog.sh --force

## xray without geoip.dat

Stock OpenWrt packages of xray ship without `geoip.dat`. A routing rule such as `geoip:private` then makes xray fail at start (`failed to open file: geoip.dat`) and procd gives up after a few crashes, while the TPROXY rules stay loaded and clients lose internet. For that reason `build-config.sh` lists the private subnets explicitly (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8, 169.254.0.0/16, ::1/128, fc00::/7, fe80::/10) instead of using `geoip:private`. If you add your own `geoip:` or `geosite:` rules, install the data files first.

## Network check and fallback subscriptions

Before switching nodes the watchdog makes sure the internet itself works. It opens a TCP connection to the hosts listed in `NETCHECK_HOSTS` (default `64.233.163.145 1.1.1.1`) and only falls back to ICMP ping if none of them answers. A single lost ping therefore no longer stops it from acting, and a network that drops ICMP is handled correctly. Set your own hosts in `tibro.conf`, for example a VPS of yours that is always reachable:

    NETCHECK_HOSTS="203.0.113.10 64.233.163.145"

If the uplink really is down ("external network unreachable" in the log) the watchdog does nothing, because switching nodes cannot help.

The fallback order is Remnawave, Happ, Provider 3. A fallback subscription only helps if its nodes really pass traffic, so test it before you need it: put all nodes of the first provider on the exclusion list and run `sh /etc/tibro/watchdog.sh --force`. The log should show a switch to the next provider followed by "data flows". Providers you do not use can be removed from the `for p in ...` line in `watchdog.sh`.

## XHTTP nodes: mode, extra and fm

Some providers publish XHTTP nodes whose links carry `mode=` (for example `packet-up`), `extra={...}` and `fm={...}` (a `finalmask` object, typically TLS ClientHello fragmentation). They only work if these parameters are applied. `update-sub.sh` therefore stores every vless/hysteria2 link next to the node JSON as `<provider>.raw`, with the UUID/password part removed, and `build-config.sh` reads `mode`, `extra` and `fm` for the selected node from that file and writes them into the xhttpSettings / streamSettings of the generated config. Without these parameters the connection to such nodes opens but no data passes (the watchdog reports "no data" for every node of that subscription).

Check what a given node would produce without touching the running config:

    sh /etc/tibro/build-config.sh /etc/tibro/nodes/<provider>.json <index> > /tmp/cfg.json
    xray run -test -c /tmp/cfg.json

Tested with xray 26.3.27. The parameters are applied to XHTTP nodes only; other transports are generated as before. Node lists of some providers are regenerated on every update, so a node index is not stable: use the watchdog or pick the node by name after each update.

## Subscription refresh and node tracking

`update-sub.sh` runs from cron once an hour. After each refresh `resync.sh` keeps the active node stable even when a provider reorders or regenerates its node list: the node is remembered by name (`ACTIVE_NAME` in `tibro.conf`, written by `switch-node.sh`), its new index is looked up after every update, and if the generated xray config for it changed (for example the provider rotated the address) the config is rebuilt and xray is restarted. If the node is no longer in the subscription the log says so and the watchdog picks another one when data stops flowing.

When the subscription host cannot be resolved (the tunnel DNS is down), `fetchwrap.sh` resolves it through DNS-over-HTTPS (dns.google, pinned to 8.8.8.8) and retries, so the refresh still works.

The watchdog now refreshes the subscriptions (at most once every 10 minutes) before it searches for another node: if the stored list was simply stale, the data flows again after the refresh and nothing else is switched. Set `NOREFRESH=1` to skip that step, for example when testing the failover with `sh /etc/tibro/watchdog.sh --force`.

## Shadowsocks nodes

`ss://` links in a subscription are now parsed like vless and hysteria2 ones (SIP002 `ss://BASE64(method:password)@host:port#name`, plain `method:password` userinfo, and the legacy fully base64-encoded form). They appear in the provider list with the `ss` transport and can be selected by the watchdog like any other node. For these nodes the node JSON stores `method|password` in the `password` field, and `build-config.sh` generates an xray `shadowsocks` outbound (`address`, `port`, `method`, `password`).

Limitations: SIP003 plugins (`plugin=` parameter, for example v2ray-plugin or obfs) are not supported by xray and such nodes will not work. A node whose method or password contains one of the characters `" \ , { } : |` is skipped and a line is written to `tibro.log`. Recent xray versions print a deprecation warning for Shadowsocks and it may be removed in the future; if the watchdog finds no working data path through an `ss` node it simply skips it. Test a node without touching the running config:

    sh /etc/tibro/build-config.sh /etc/tibro/nodes/<provider>.json <index> > /tmp/cfg.json
    xray run -test -c /tmp/cfg.json

## Failed subscription updates

If a subscription request fails or returns no usable nodes (for example HTTP 404 after the link was changed or revoked), `update-sub.sh` keeps the previous node list instead of overwriting it with an empty one, and writes a warning to `tibro.log` (the text is in Russian: "subscription returned 0 nodes - old list kept"). A running xray keeps working in any case, because it uses the already generated config, not the node list.

## Supported protocols

Subscription links are parsed on every update, so new nodes appear in the provider tabs without any manual step.

| Link | xray outbound | Notes |
|------|---------------|-------|
| `vless://` | vless | transports tcp (also with an HTTP header), ws, grpc (`mode=multi`), xhttp (`mode`, `extra`), httpupgrade, mkcp; security tls, reality (`pbk`, `sid`, `spx`, `pqv`), `flow`, `fp`, `alpn`, `allowInsecure`, VLESS encryption string, `fm` (finalmask) |
| `vmess://` | vmess | base64 JSON link, same transports |
| `trojan://` | trojan | same transports |
| `ss://` | shadowsocks | SIP002 and the legacy fully base64 form |
| `socks://`, `socks5://` | socks | optional user and password |
| `hysteria2://`, `hy2://` | hysteria (v2) | |

xray cannot run `tuic`, `hysteria` (v1), `anytls`, `ssr`, `wireguard` links, `naive`, `mieru`, `juicity` or `brook`. Such lines are skipped and a message is written to `tibro.log`.

mKCP: current xray no longer accepts `header` and `seed` inside `kcpSettings`. Tibro maps `headerType` and `seed` of a link to `finalmask` (`header-*`, `mkcp-aes128gcm`); if the link carries `fm`, that object is used as is.

How much of this has been tested: the generated config for every protocol above is checked offline with `xray run -test`. Live traffic has been verified for vless over xhttp, ws and grpc and for Shadowsocks; vmess, trojan, socks, kcp and reality are covered by the offline check only. Shadowsocks prints a deprecation warning in recent xray versions.

## Removing a subscription

Clear the subscription URL in the provider tab and press the save button (the page asks for confirmation). `prune.sh` then empties that provider's node list, removes its watchdog bans and its address override, and if that provider was the active one the watchdog immediately moves to a working node of another provider.

Hysteria2 links: the port may be followed by a slash (`hysteria2://auth@host:443/?sni=...`), and `pinSHA256` is passed to xray as `pinnedPeerCertSha256` (certificate pinning). Live traffic with a pinned certificate has not been verified yet; the generated config passes `xray run -test`.

`switch-node.sh` now builds the config of the target node and runs `xray run -test` before switching. If the config is invalid the switch is cancelled and an error is written to `tibro.log`, so a node that xray cannot parse can no longer take the router offline. In current xray `pinnedPeerCertSha256` is a string, not an array.
