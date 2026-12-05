# Opinionated install: Relay behind Cloudflare Tunnel, Apache and ModSecurity

A tested way to run Jackrabbit Relay on Ubuntu 24.04 with no open web ports.
TradingView alerts take this path:

```
TradingView -> Cloudflare WAF (TradingView IPs only) -> Cloudflare Tunnel
  -> Apache 127.0.0.1:8080 with ModSecurity + OWASP CRS -> Relay 127.0.0.1:RELAY_PORT
  -> order process -> JackrabbitDLM 127.0.0.1:37373 (locks, rate limits)
```

Everything runs under systemd, pinned to one core. Run every step as root.
Replace `relay.example.com` with your hostname and `1815` with your Relay
port. The port must match the `Webhook` entries in `Config/<exchange>.cfg`.

## Files

| File | Goes to |
|---|---|
| `systemd/jackrabbit-dlm.service` | `/etc/systemd/system/` |
| `systemd/jackrabbit-relay.service` | `/etc/systemd/system/` |
| `systemd/jackrabbit-olivertwist.service` | `/etc/systemd/system/` |
| `systemd/jackrabbit-warmup.service` | `/etc/systemd/system/` |
| `systemd/jackrabbit-warmup.timer` | `/etc/systemd/system/` |
| `cloudflared/override.conf` | `/etc/systemd/system/cloudflared.service.d/` |
| `apache/ports.conf` | `/etc/apache2/` |
| `apache/relay.conf` | `/etc/apache2/sites-available/` |
| `modsecurity/relay-exclusions.conf` | append to `/etc/modsecurity/crs/RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf` |
| `tests/modsec-tester.sh` | run from anywhere |
| `tests/dlm-lockwars.sh` | run from anywhere |

## 1. Lock manager: JackrabbitDLM

Current Relay imports `DLMLocker` from `/home/JackrabbitDLM` in its main
library, its connectors and OliverTwist, so DLM is required. The old built-in
`JackrabbitLocker` is no longer started upstream.

```bash
U=https://github.com/rapmd73/JackrabbitDLM.git
git clone $U /home/GitHub/JackrabbitDLM
install -d -m 755 /home/JackrabbitDLM /home/JackrabbitDLM/Logs
cp -p /home/GitHub/JackrabbitDLM/* /home/JackrabbitDLM/
```

The unit binds DLM to `127.0.0.1` and counts as started only once the port
answers. Relay and OliverTwist require it and start after it. `JRRsupport`
picks its lock client once per process, so no process may start while DLM is
not answering.

## 2. Services

```bash
for u in dlm relay olivertwist; do
  install -m 644 systemd/jackrabbit-$u.service /etc/systemd/system/
done
systemctl daemon-reload
systemctl enable --now jackrabbit-dlm jackrabbit-relay jackrabbit-olivertwist
```

Relay and OliverTwist stop with `SIGINT` and `KillMode=process`: a restart
stops the server gently and lets order processes already running finish.

### Warm-up

TradingView gives up on a webhook after 3 seconds. The first order process
after a boot, or after a long quiet spell, reads Python and the broker
libraries from disk: after one reboot it took 3.97 s. The warm-up imports
the same modules an OANDA order imports, at boot and then every 15 minutes,
on the other core at the lowest priority. It sends no order, reads no Config
and contacts no broker.

```bash
for f in service timer; do
  install -m 644 systemd/jackrabbit-warmup.$f /etc/systemd/system/
done
systemctl daemon-reload
systemctl enable --now jackrabbit-warmup.service jackrabbit-warmup.timer
```

### Tuning

```bash
apt-get install -y tuned chrony
tuned-adm profile network-latency
tuned-adm active
chronyc tracking
```

`tuned-adm verify` then reports only three kernel boot options as missing
(`skew_tick`, `tsc=reliable` and an RCU option). They are left out on
purpose: on a VPS with `kvm-clock` they gain next to nothing.

## 3. Apache, ModSecurity, OWASP CRS

```bash
apt-get install -y apache2 libapache2-mod-security2 modsecurity-crs
a2enmod proxy proxy_http headers remoteip security2
a2dissite 000-default
install -m 644 apache/ports.conf /etc/apache2/
install -m 644 apache/relay.conf /etc/apache2/sites-available/
M=/etc/modsecurity/modsecurity.conf
cp $M-recommended $M
sed -i 's/^SecRuleEngine .*/SecRuleEngine DetectionOnly/' $M
sed -i 's/^SecAuditLogParts .*/SecAuditLogParts ABFHZ/' $M
F=/etc/modsecurity/crs/RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf
cat modsecurity/relay-exclusions.conf >> $F
a2ensite relay
apachectl configtest && systemctl restart apache2
```

- Audit parts `ABFHZ` keep request bodies out of the audit log. Every Relay
  request body carries the Identity.
- `relay-exclusions.conf` stops CRS inspecting the `Identity` field, so a rule
  hit can never quote part of it in `relay-error.log`.
- Run `tests/modsec-tester.sh` with your own alert shapes. When none trips a
  rule, set `SecRuleEngine On` and restart Apache.

## 4. Cloudflare Tunnel and WAF

1. Install `cloudflared` from https://pkg.cloudflare.com (signed apt repo).
2. Zero Trust, Networks, Tunnels: create a tunnel and run its
   `cloudflared service install <token>` on the server. Keep the token secret.
3. Public hostname `relay.example.com`, type **HTTP**, URL `127.0.0.1:8080`.
   HTTPS, `localhost` or the server IP give error 502.
4. Delete any A record that points the hostname at the server's IP.
5. WAF custom rule, action Block:
   ```
   (http.host eq "relay.example.com" and not ip.src in {52.89.214.238 34.212.75.30 54.218.53.128 52.32.178.7})
   ```
   Check TradingView's webhook help page for the current list.
6. `ufw delete allow 443/tcp`. Only SSH needs to be open.
7. Give `cloudflared` more time to connect at boot. The package's unit allows
   15 s, then kills and restarts it; after one reboot the network needed
   about 70 s to reach Cloudflare, and the tunnel only came up on the third
   start. The override allows 3 minutes and restarts it whatever happens:
   ```bash
   D=/etc/systemd/system/cloudflared.service.d
   install -d $D
   install -m 644 cloudflared/override.conf $D/
   systemctl daemon-reload
   systemctl show -p TimeoutStartUSec,Restart cloudflared
   ```

## Checks

| Check | Expect |
|---|---|
| `tests/modsec-tester.sh` | every alert shape reaches Relay and is refused on the fake Identity |
| a canary such as `?q=<script>` | HTTP 403 from Apache |
| request from a non-TradingView IP to the hostname | Cloudflare block page |
| TradingView test alert with a fake Identity | refused by Relay; `relay-access.log` shows a TradingView IP |
| `tests/dlm-lockwars.sh 10 1000` and `... aggressive` | `RESULT: PASS` |
| reply to an order | starts with `Using JackrabbitDLM` |
| reboot, then `systemctl --failed` | nothing failed; DLM, Relay, OliverTwist and the warm-up came up in that order |
| first fake-Identity alert after a reboot | well under 3 s (1.08 s on the test box) |
| `curl -s http://127.0.0.1:20241/ready` | `"readyConnections":4` (cloudflared's metrics port may differ) |

## Things to know

- **IPList.cfg.** Behind Apache every request reaches Relay from `127.0.0.1`.
  Relay's own IP check then passes everything, so the Cloudflare WAF rule is
  the real IP filter. `127.0.0.1` must be in `IPList.cfg`; OliverTwist's
  webhooks need it anyway.
- **Relay listens on all interfaces** (`('', port)` in the code). Keep its port
  closed in the firewall.
- **TradingView gives up after 3 seconds.** Relay answers after the order
  process ends. With lazy connector loading an OANDA alert takes about
  0.4 to 1.8 s on a small VPS; the warm-up keeps the first one after a boot
  in that range.
- **Any local user can reach DLM** on `127.0.0.1:37373`. It holds locks and
  rate-limit state, not keys.
- **Use a fake Identity for every test.** A real one would end up in logs.
