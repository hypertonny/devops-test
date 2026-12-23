# Troubleshooting write-up

Four failures were produced on purpose with `scripts/troubleshoot-lab.sh`, diagnosed from
the bottom of the stack upwards (process → port → proxy → firewall), and fixed. Each
section follows the same structure: **symptom → first guess → evidence → root cause →
fix → verification → lesson**.

Useful one-liners used throughout:

```bash
systemctl status bhoomi-web --no-pager -l   # is the unit running, and since when?
systemctl is-active bhoomi-web nginx        # quick state check
sudo journalctl -u bhoomi-web -n 50         # application stdout/stderr
sudo tail -n 50 /var/log/nginx/bhoomi-web.error.log
sudo ss -tlnp | grep -E ':(80|443|3000)'    # who is listening, on which interface
sudo ufw status numbered                    # firewall rules in evaluation order
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3000/health
curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
```

---

## Scenario 1 — Application process stopped (502 Bad Gateway)

**Trigger**

```bash
sudo ./scripts/troubleshoot-lab.sh break 1     # systemctl stop bhoomi-web
```

**Symptom** — the site is reachable over TLS but every request returns 502:

```
$ curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
502
```

**Diagnosis**

1. `systemctl status bhoomi-web` → `inactive (dead)`, last exit `0` (clean stop, not a crash).
2. nginx error log → `connect() failed (111: Connection refused) while connecting to upstream, upstream: "http://127.0.0.1:3000/health"`.
3. `sudo ss -tlnp | grep :3000` → no output: nothing is listening on the app port.
4. `journalctl -u bhoomi-web -n 5` → `Received SIGTERM, shutting down` — the process was
   asked to stop, so this is not an application bug.

**Root cause** — nginx is healthy, the upstream service is not running, so nginx cannot
open a TCP connection to `127.0.0.1:3000` (ECONNREFUSED) and returns 502.

**Fix**

```bash
sudo ./scripts/troubleshoot-lab.sh fix 1        # systemctl start bhoomi-web
# https://localhost/health -> 200
```

**Lesson** — 502 always means "nginx is fine, the upstream is not". Check the unit state
and the listening socket before touching nginx.

---

## Scenario 2 — Port 80 blocked by the firewall (timeout)

**Trigger**

```bash
sudo ./scripts/troubleshoot-lab.sh break 2      # ufw deny 80/tcp
```

**Symptom** — plain HTTP hangs and then times out; HTTPS keeps working:

```
$ curl -sS --max-time 5 -o /dev/null -w '%{http_code}\n' http://localhost/health
curl: (28) Failed to connect to localhost port 80 after 0 ms: Timeout was reached
$ curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
200
```

**Diagnosis**

1. `ss -tlnp | grep ':80 '` → nginx *is* listening on 80, so nginx is not the problem.
2. `curl http://127.0.0.1:80` from the host also fails → filtering, not DNS or routing.
3. `sudo ufw status numbered` shows an explicit `DENY IN Anywhere 80/tcp` that was added
   after the earlier `ALLOW 80/tcp`; ufw evaluates the first match, so the deny wins.
4. `journalctl -u nginx` and the nginx error log are clean — no request ever arrived.

**Root cause** — an explicit deny rule for 80/tcp in ufw dropped the packets before nginx
saw them. Port 443 was unaffected, which is why the site still looked "up".

**Fix**

```bash
sudo ./scripts/troubleshoot-lab.sh fix 2        # ufw --force delete deny 80/tcp
# http://localhost/health -> 301, https://localhost/health -> 200
```

**Lesson** — a timeout (no RST, no HTTP response) points at the network/firewall layer,
not at the service. Compare a port that works with the one that does not, and always read
`ufw status numbered` top-down. This is also why `setup.sh` allows SSH *before* enabling
ufw: order matters.

---

## Scenario 3 — Port mismatch between nginx and `app.env` (502)

**Trigger**

```bash
sudo ./scripts/troubleshoot-lab.sh break 3      # APP_PORT=3001, restart service
```

**Symptom** — 502 again, but this time the unit is *active*:

```
$ systemctl is-active bhoomi-web
active
$ curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
502
```

**Diagnosis**

1. `systemctl is-active` says `active`, so the "service is down" explanation is wrong.
2. `sudo ss -tlnp | grep -E ':300[01]'` → `node` listening on `127.0.0.1:3001`, nothing on 3000.
3. `grep APP_PORT /etc/bhoomi-web/app.env` → `APP_PORT=3001`, while
   `grep 'server 127.0.0.1' /etc/nginx/sites-available/nginx-bhoomi.conf` → `server 127.0.0.1:3000`.
4. nginx error log again reports `Connection refused ... upstream: "http://127.0.0.1:3000/health"`.

**Root cause** — configuration drift: the app was restarted with `APP_PORT=3001` from the
environment file, but the nginx upstream still targets port 3000. Both are "correct" in
isolation; the contract between them broke.

**Fix**

```bash
sudo ./scripts/troubleshoot-lab.sh fix 3        # restore app.env from backup, restart
# ss shows 127.0.0.1:3000 again; https://localhost/health -> 200
```

**Lesson** — read the *actual* listening socket with `ss`, not what the config claims.
The port is a contract between two files; `setup.sh` keeps `APP_PORT=3000` and the nginx
upstream in sync, and `verify.sh` checks both sides.

---

## Scenario 4 — nginx stopped (connection refused on 443)

**Trigger**

```bash
sudo ./scripts/troubleshoot-lab.sh break 4      # systemctl stop nginx
```

**Symptom**

```
$ curl -sk --max-time 5 https://localhost/health
curl: (7) Failed to connect to localhost port 443: Connection refused
```

**Diagnosis**

1. `systemctl is-active nginx` → `inactive`.
2. `ss -tlnp | grep -E ':(80|443) '` → no listeners at all.
3. `curl http://127.0.0.1:3000/health` → 200, so the application tier is healthy and the
   fault is isolated to the proxy tier.
4. `sudo nginx -t` → `syntax is ok` (the config is fine, the process simply is not running).

**Root cause** — nginx was stopped, so nothing binds 80/443. The app still answers on
loopback; no client can reach it.

**Fix**

```bash
sudo ./scripts/troubleshoot-lab.sh fix 4        # nginx -t && systemctl start nginx
# https://localhost/health -> 200
```

**Lesson** — "connection refused" means *nothing is listening on that port* (kernel sent
RST), whereas 502 means *nginx is listening and the upstream refused*. Always validate with
`nginx -t` before a restart so a config error is not mistaken for a process problem.

---

## Quick diagnosis matrix

| HTTP result | nginx | app unit | port 3000 | ufw | Typical cause |
|---|---|---|---|---|---|
| 200 | active | active | listening | allow 443 | healthy |
| 301 on :80 | active | — | — | allow 80 | expected redirect to HTTPS |
| 502 | active | inactive | no listener | allow 443 | app stopped / crashed (S1) |
| 502 | active | active | listening on another port | allow 443 | config drift (S3) |
| timeout | active | — | — | deny rule | firewall drop (S2) |
| connection refused | inactive | active | listening | allow 443 | proxy down (S4) |
| 500/404 from nginx | active | active | listening | allow 443 | nginx config/upstream path bug |

## Preventative measures added after the exercise

* `setup.sh` runs `nginx -t` and `sshd -t` **before** reloading either service, and rolls
  back the sshd drop-in if the syntax check fails.
* `setup.sh` allows `22/tcp` before enabling ufw, so a remote operator cannot lock
  themselves out.
* `setup.sh` refuses to disable SSH password login when no public key is installed in
  `authorized_keys`.
* `healthcheck.sh` checks the app through the real HTTP path *and* the systemd units, so a
  stopped unit or a hung endpoint exits non-zero (1/2) instead of passing silently.
* `verify.sh` compares the nginx upstream port with the app's listening socket, which
  catches the Scenario 3 class of bug immediately.
