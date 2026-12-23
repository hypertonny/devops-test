# DevOps Deployment of a Simple Web Application on a Hardened Ubuntu Server

**Project [CO4]** · **hypertonny** (rahuljp785@gmail.com) · `github.com/hypertonny/devops-test`
**Server** `sojo-46` — Ubuntu 26.04.1 LTS, kernel 7.0.0-48-generic, 8 vCPU, 7.5 GiB RAM
**App** Bhoomi Web, Node.js v22.22.1 + Express 4 · **Proxy** nginx 1.28.3 · **User** `bhoomi` (uid 997, nologin)

---

## 1. Objective

Deploy a simple web app on a real Ubuntu server: prepare the machine, run the app as a
managed service under a dedicated user, put nginx in front as a TLS reverse proxy, harden
SSH, restrict the firewall to SSH/HTTP/HTTPS, verify with `curl`/`ss`/`dig`/`ping`, break it
on purpose and fix it, add monitoring and a reproducible `setup.sh`. Every step below shows
what was done, why, the command, and the screenshot it produced.

## 2. Architecture

![Figure 1 — client → ufw → nginx (:80 redirect / :443 TLS) → systemd bhoomi-web.service as user bhoomi on 127.0.0.1:3000 → Express](figures/architecture.svg)

| Layer | Component | Where / why |
|---|---|---|
| Firewall | ufw (netfilter) | default deny incoming; only `22/tcp` (rate-limited), `80/tcp`, `443/tcp` |
| TLS + proxy | nginx 1.28.3 | `/etc/nginx/sites-available/nginx-bhoomi.conf` — 301 → HTTPS, TLS 1.2/1.3, security headers, `http2 on` |
| Application | Node.js + Express | `/opt/bhoomi-web/app`, binds `127.0.0.1:3000` only — not reachable from outside |
| Supervision | systemd | `bhoomi-web.service` — `User=bhoomi`, `Restart=on-failure`, `ProtectSystem=strict`, `NoNewPrivileges` |
| Config | env file | `/etc/bhoomi-web/app.env` (`0640 root:bhoomi`) — nothing hard-coded |
| TLS | self-signed cert | `/etc/ssl/bhoomi-web/bhoomi.{crt,key}`, CN=`sojo-46`, RSA 2048, 365 days, key `0600` |
| Monitoring | `healthcheck.sh` + cron | disk, memory, CPU, `/health`, both units → `/var/log/bhoomi-web/healthcheck.log` |
| Provisioning | `setup.sh` | idempotent, rebuilds the whole server on a fresh VM |

**Permissions:** `/opt/bhoomi-web/app` `755 root:root` (service can read code, not change it) ·
`/etc/bhoomi-web` `750 root:bhoomi` · `app.env` `640 root:bhoomi` · `/var/log/bhoomi-web`
`750 bhoomi:bhoomi` · `/var/lib/bhoomi` `700 bhoomi:bhoomi` (nologin) · TLS key `600 root:root`.

## 3. Server preparation

```text
$ sudo apt-get update
$ sudo apt-get install -y nginx openssh-server ufw curl openssl rsync jq dnsutils
$ sudo useradd -r -m -d /var/lib/bhoomi -s /usr/sbin/nologin bhoomi
$ sudo mkdir -p /opt/bhoomi-web/app /opt/bhoomi-web/scripts /etc/bhoomi-web /var/log/bhoomi-web /etc/ssl/bhoomi-web
$ sudo chown root:bhoomi /etc/bhoomi-web ; sudo chmod 750 /etc/bhoomi-web
$ sudo chown bhoomi:bhoomi /var/log/bhoomi-web ; sudo chmod 750 /var/log/bhoomi-web
$ sudo chown bhoomi:bhoomi /var/lib/bhoomi ; sudo chmod 700 /var/lib/bhoomi
```

Installed the proxy, SSH daemon, firewall and TLS/verification tooling; created a system
account with no shell and no sudo; gave each directory the tightest mode that still works.

![01 — machine facts: Ubuntu 26.04.1 LTS, kernel 7.0.0-48, node v22.22.1, npm 9.2.0](../docs/screenshots/01-system-info.png)

![02 — nginx 1.28.3, openssh-server, ufw, curl, openssl, rsync, jq, dnsutils installed](../docs/screenshots/02-packages-installed.png)

![03 — useradd bhoomi: uid 997, shell /usr/sbin/nologin, not allowed to run sudo](../docs/screenshots/03-service-user.png)

![04 — ls -ld: /opt 755 root:root, /etc/bhoomi-web 750 root:bhoomi, /var/log 750 bhoomi, /var/lib 700 bhoomi](../docs/screenshots/04-directory-permissions.png)

## 4. Application deployment

```text
$ npm --prefix app install --omit=dev          # 68 packages, 0 vulnerabilities, 4.6M
$ sudo rsync -a --exclude .git app/ /opt/bhoomi-web/app/ ; sudo chown -R root:root /opt/bhoomi-web/app
$ sudo cp deploy/app.env.example /etc/bhoomi-web/app.env
$ sudo chown root:bhoomi /etc/bhoomi-web/app.env ; sudo chmod 640 /etc/bhoomi-web/app.env
$ sudo cp deploy/bhoomi-web.service /etc/systemd/system/
$ sudo systemctl daemon-reload && sudo systemctl enable --now bhoomi-web
```

Code is copied root-owned so the service can read but not modify it; settings live in
`app.env` (not in the code); systemd runs `node server.js` as `bhoomi` with an env file,
journald logging and restart-on-failure.

```text
$ systemctl status bhoomi-web --no-pager
● bhoomi-web.service - Bhoomi Web (Node.js/Express) behind nginx
     Loaded: loaded (/etc/systemd/system/bhoomi-web.service; enabled)
     Active: active (running) since Wed 2026-12-23 14:59:22 IST
   Main PID: 10289 (node)   Tasks: 7   Memory: 24.2M
$ ps -o user,pid,cmd -C node
bhoomi  10289 /usr/bin/node /opt/bhoomi-web/app/server.js
```

![05 — npm install 68 packages, root-owned /opt/bhoomi-web/app, node_modules 4.6M](../docs/screenshots/05-app-deployed.png)

![06 — /etc/bhoomi-web/app.env: 0640 root:bhoomi, APP_HOST=127.0.0.1, APP_PORT=3000](../docs/screenshots/06-env-config.png)

![07 — systemd unit enabled + active, Main PID 10289 running as user bhoomi](../docs/screenshots/07-systemd-service.png)

![08 — app answers on loopback: /health status ok, /api/info node v22.22.1](../docs/screenshots/08-app-health-direct.png)

### TLS certificate and nginx reverse proxy

```text
$ sudo openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
      -subj /CN=$(hostname) -keyout /etc/ssl/bhoomi-web/bhoomi.key -out /etc/ssl/bhoomi-web/bhoomi.crt
$ sudo chmod 600 /etc/ssl/bhoomi-web/bhoomi.key
$ sudo cp deploy/nginx-bhoomi.conf /etc/nginx/sites-available/
$ sudo ln -sf ../sites-available/nginx-bhoomi.conf /etc/nginx/sites-enabled/ ; sudo rm -f /etc/nginx/sites-enabled/default
$ sudo nginx -t && sudo systemctl enable --now nginx && sudo systemctl restart nginx
$ curl -s -o /dev/null -w '%{http_code}\n' http://localhost/health      → 301
$ curl -sk https://localhost/health | jq .status                        → "ok"
```

Port 80 only redirects to HTTPS; 443 terminates TLS 1.2/1.3, adds HSTS / `X-Frame-Options`
/ `X-Content-Type-Options` / `Referrer-Policy`, and proxies to `127.0.0.1:3000` with
`X-Forwarded-*` headers.

![09 — certificate CN=sojo-46, valid 23 Dec 2026 → 23 Dec 2027, key chmod 600](../docs/screenshots/09-nginx-tls.png)

![09b — nginx site enabled, default removed, nginx -t ok, nginx active](../docs/screenshots/09b-nginx-enabled.png)

![10 — 301 on HTTP, HTTP/2 200 on HTTPS with the nginx security headers](../docs/screenshots/10-nginx-proxy-curl.png)

## 5. Security and networking

```text
$ cat ~/.ssh/sojo-46.pub >> ~/.ssh/authorized_keys ; chmod 600 ~/.ssh/authorized_keys
$ sudo systemctl enable --now ssh
$ ssh -i ~/.ssh/sojo-46 sojo@localhost 'echo KEY-LOGIN-OK'          → KEY-LOGIN-OK
$ sudo cp deploy/01-hardening.conf /etc/ssh/sshd_config.d/
$ sudo sshd -t && sudo systemctl reload ssh
$ sudo sshd -T | grep -E '^(passwordaut|pubkeyaut|permitroot|allowusers)'
passwordauthentication no      pubkeyauthentication yes
permitrootlogin no             allowusers sojo
$ ssh -o PubkeyAuthentication=no sojo@localhost                     → Permission denied (publickey).
$ sudo ufw default deny incoming ; sudo ufw default allow outgoing
$ sudo ufw limit 22/tcp ; sudo ufw allow 80/tcp ; sudo ufw allow 443/tcp ; sudo ufw --force enable
```

Key login was proven **before** passwords were disabled, and `sshd -t` ran before the reload.
The firewall allows nothing but 22 (rate-limited), 80 and 443, and SSH is allowed before ufw
is enabled.

![11 — key installed, sshd enabled, key-only login prints KEY-LOGIN-OK](../docs/screenshots/11-ssh-key-login.png)

![12 — sshd -T: passwordauthentication no, pubkeyauthentication yes, permitrootlogin no, allowusers sojo](../docs/screenshots/12-ssh-hardening.png)

![13 — forcing password auth is refused (Permission denied publickey), key login still works](../docs/screenshots/13-ssh-password-refused.png)

![14 — ufw active: default deny incoming, 22/tcp LIMIT, 80/tcp ALLOW, 443/tcp ALLOW](../docs/screenshots/14-ufw-rules.png)

### Verification with curl, ss, dig and ping

```text
$ sudo ss -tlnp | grep -E ':(22|80|443|3000) '
0.0.0.0:80 nginx · 0.0.0.0:443 nginx · 0.0.0.0:22 sshd · 127.0.0.1:3000 node
$ dig +short localhost A → 127.0.0.1        $ dig +short github.com A → 20.247.166.64
$ grep nameserver /etc/resolv.conf → nameserver 127.0.0.53
$ ping -c 3 127.0.0.1 → 0% loss   ping -c 3 10.80.63.23 → 0% loss   ping -c 2 1.1.1.1 → 0% loss
```

Only nginx (80/443), sshd (22) and node on loopback (3000) are listening — exactly what the
ufw rules allow.

![15 — ss listeners, dig answers, resolver, three pings, interface addresses](../docs/screenshots/15-verify-ss-dig-ping.png)

## 6. Break and fix: stopped the app (502)

```text
$ sudo systemctl stop bhoomi-web
$ curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health     → 502
$ systemctl status bhoomi-web --no-pager | head -n 5                     → inactive (dead)
$ sudo tail -n 3 /var/log/nginx/bhoomi-web.error.log
connect() failed (111: Connection refused) while connecting to upstream, upstream: "http://127.0.0.1:3000/health"
$ sudo systemctl start bhoomi-web
$ curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health     → 200
```

nginx was healthy but its upstream had no listener, so the kernel replied `RST`
(ECONNREFUSED) and nginx returned 502; the nginx error log names the failing upstream, which
distinguishes an app fault (502) from a proxy fault (refused) or a firewall drop (timeout).

![17 — 502 while stopped, nginx error log shows the refused upstream, 200 after start](../docs/screenshots/17-break-app-stopped.png)

## 7. Monitoring and automation

`healthcheck.sh` checks disk, memory, CPU load per core, the app's `/health` (body must be
`status=ok`) and both units, logging every line with an ISO-8601 UTC timestamp; exit codes
`0` OK / `1` WARN / `2` CRIT, thresholds overridable in `/etc/bhoomi-web/healthcheck.env`.

```text
$ sudo /opt/bhoomi-web/scripts/healthcheck.sh
2026-12-23T10:44:08Z OK   disk: 13% used on /
2026-12-23T10:44:08Z OK   memory: 61% used (4.6/7.5 GiB)
2026-12-23T10:44:08Z OK   cpu: load1=1.02 on 8 cores (0.13/core)
2026-12-23T10:44:08Z OK   app: http://127.0.0.1:3000/health -> HTTP 200 status=ok
2026-12-23T10:44:08Z OK   service: nginx is active   ·   service: bhoomi-web is active
2026-12-23T10:44:08Z OK   result: OK
$ cat /etc/cron.d/bhoomi-healthcheck
SHELL=/bin/bash
*/5 * * * * bhoomi /opt/bhoomi-web/scripts/healthcheck.sh -q
```

![21 — health check all OK with UTC timestamps (disk 13%, mem 61%, load 1.02/8, HTTP 200)](../docs/screenshots/21-healthcheck-ok.png)

![22 — service stopped: CRIT app unreachable, exit=2, then result OK exit=0 after start](../docs/screenshots/22-healthcheck-warn-crit.png)

![23 — /etc/cron.d/bhoomi-healthcheck runs the script every 5 minutes as user bhoomi](../docs/screenshots/23-cron-schedule.png)

`setup.sh` builds the whole server in one command (packages, user, dirs, staging npm install,
config, systemd, TLS, nginx, SSH hardening, ufw, cron, curl self-check) with
`set -Eeuo pipefail` + `ERR` trap, root/distro checks, timestamped log, and safety ordering
(SSH allowed before ufw, `sshd -t` before reload with rollback, refuses to disable password
login without a key). Re-running it on the configured host keeps `app.env` and the
certificate and ends in `SETUP COMPLETE`. The first re-run exposed a real bug, now fixed: the
script derived the nginx site name from `APP_NAME` (`nginx-bhoomi-web.conf`) while the manual
setup used `nginx-bhoomi.conf`, so `sites-enabled/*` loaded the same `upstream bhoomi_app`
twice (`duplicate upstream "bhoomi_app"`); it now uses one canonical `SITE_NAME` and removes
stale site files.

![24 — setup.sh re-run: kept app.env and certificate, units reloaded, 200/200/301, SETUP COMPLETE](../docs/screenshots/24-setup-sh-rerun.png)

`verify.sh --full` audits the finished server in ten labelled sections (units, app direct,
nginx, sockets, firewall, DNS, ping, `sshd -T`, permissions, health check).

![25-1 — verify.sh: units active, node process, app 200 on 127.0.0.1:3000](../docs/screenshots/25-verify-full-1.png)

![25-2 — verify.sh: 301 redirect, HTTP/2 200 through nginx with headers](../docs/screenshots/25-verify-full-2.png)

![25-3 — verify.sh: ss -tlnp listeners and ufw status verbose](../docs/screenshots/25-verify-full-3.png)

![25-4 — verify.sh: ufw numbered rules and DNS resolution with resolver 127.0.0.53](../docs/screenshots/25-verify-full-4.png)

![25-5 — verify.sh: ping 127.0.0.1 / 10.80.63.23 / 1.1.1.1 and sshd -T](../docs/screenshots/25-verify-full-5.png)

![25-6 — verify.sh: permissions and final health check result OK](../docs/screenshots/25-verify-full-6.png)

### Reboot check

```text
$ systemctl is-enabled bhoomi-web nginx ssh      → enabled / enabled / enabled
$ sudo reboot
$ systemctl is-active bhoomi-web nginx ssh       → active active active
$ sudo ufw status                                → Status: active, 22/tcp LIMIT, 80/tcp ALLOW
$ curl -sk https://localhost/health | jq .status  → "ok"   (uptime 17s = fresh process)
$ sudo ss -tlnp | grep -E ':(22|80|443|3000) '   → nginx :80/:443, sshd :22, node 127.0.0.1:3000
```

The units are enabled, and the config, certificate and cron file are on disk, so the whole
deployment comes back after a reboot without any manual step.

![25c — after reboot: units active, ufw active, health 200, the same four listeners](../docs/screenshots/25c-after-reboot.png)

## 8. How an HTTP request reaches the app

**DNS** — the client needs an IP first. `localhost` comes from `/etc/hosts` → `127.0.0.1`;
other names go to the stub resolver `127.0.0.53` (systemd-resolved), which walks
root → TLD → authoritative for a public name. Result: an IP and a port (443 / 80).

**TCP (Layer 4)** — three-way handshake from an ephemeral port to `<ip>:443`. The SYN must
pass ufw's netfilter `INPUT` rules, which is why 443 is allowed. Filtered port → **timeout**;
no listener → **connection refused** (`RST`); proxy up but upstream dead → **502**.

**TLS (Layers 5–6)** — `ClientHello` → nginx sends `bhoomi.crt` → key exchange → session
keys, TLS 1.2/1.3 only; the cert is self-signed, hence `curl -k`. Everything after is
encrypted.

**HTTP (Layer 7)** — `GET /health HTTP/1.1`; nginx matches `server`/`location`, reuses a
keepalive connection to `127.0.0.1:3000` (loopback, never leaves the host) and adds
`X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`; Express answers `200 {"status":"ok"}`;
nginx adds the security headers on the way back. Port 80 only ever answers `301`.

| OSI layer | In this deployment |
|---|---|
| 7 Application — HTTP | request line, headers, JSON; nginx `location` → Express routes |
| 6 Presentation — TLS | cipher suite, certificate, JSON encoding |
| 5 Session — TLS | session keys, `ssl_session_cache shared:SSL:10m` |
| 4 Transport — TCP | ports 80/443/3000, handshake, keepalive, RST vs timeout |
| 3 Network — IP | addressing, routing, loopback, ufw/netfilter |
| 2 Data link | frames on `wlp2s0`, ARP |
| 1 Physical | the link |

## 9. Git repository

```text
$ git config --global --list | grep -E 'user\.|init\.'
user.name=hypertonny   user.email=rahuljp785@gmail.com   init.defaultbranch=main
$ git init -b main
$ git log --oneline
5588a79 chore: bootstrap Node/Express app and ignores
5429d5b feat(app): add dashboard page that polls /health
f4f7deb feat(deploy): add hardened systemd unit and env template
a19856a feat(deploy): add nginx reverse proxy with TLS
7833b88 feat(security): add sshd drop-in for key-only SSH login
5eea130 feat(scripts): add idempotent setup.sh for fresh VM
92226a8 feat(monitoring): add healthcheck.sh with thresholds
fcbd162 feat(ops): add verify.sh and break/fix lab
33d053e docs: add README, architecture and runbooks
$ git remote add origin git@github.com:hypertonny/devops-test.git
$ git push -u origin main            # new branch main, 79 objects, 10.34 MiB
$ BASE=$(git rev-parse HEAD)         # 33d053e… pre-feature base
$ git checkout -b feature/api-metrics && git apply patches/feature-api-metrics.patch
$ git commit -m "feat(api): add /api/metrics and X-Request-Count"        # 6f9d284, 13 insertions
$ git push -u origin feature/api-metrics
$ git checkout -b feature/request-logging $BASE
$ git apply patches/feature-request-logging.patch
$ git commit -m "feat(logging): log each request as JSON to journal"     # 7bfd38d, 17 insertions
$ git push -u origin feature/request-logging
$ git tag -a v1.0 -m "v1.0: production deployment" && git push origin v1.0
```

Nine self-contained commits on `main`; the two features were developed on separate branches
cut from the same base commit, so both insert their middleware at the same anchor
(`app.use(express.json());`) in `app/server.js`. `.gitignore` keeps `node_modules/`,
`app.env`, `.env*`, `*.key`, `*.pem`, logs and build output out of the repository, so only
`deploy/app.env.example` (no secrets) is committed.

![26-1 — git init on main and the first commits (app, unit, nginx, sshd, setup.sh, healthcheck)](../docs/screenshots/26-git-commits-1.png)

![26-2 — commit 8 (verify.sh + break/fix lab) and commit 9 (docs + runbooks)](../docs/screenshots/26-git-commits-2.png)

![26b — origin added, main pushed to github.com/hypertonny/devops-test, BASE recorded (33d053e)](../docs/screenshots/26b-push-main.png)

![27 — feature/api-metrics: patch applied, committed 6f9d284 (13 insertions), branch pushed](../docs/screenshots/27-feature-api-metrics-branch.png)

![28 — feature/request-logging cut from $BASE, committed 7bfd38d (17 insertions), branch pushed](../docs/screenshots/28-feature-request-logging-branch.png)

![31 — main redeployed: npm install 69 packages 0 vulnerabilities, rsync to /opt, service restarted, health + metrics checked](../docs/screenshots/31-redeploy-main.png)

![32 — annotated tag v1.0 created and pushed, commit graph with both feature branches](../docs/screenshots/32-release-tag.png)

## 10. Results

| Requirement | Result | Evidence |
|---|---|---|
| Layout, service user, permissions, packages | done | 01–04 |
| App as managed service under the service user | systemd `bhoomi-web.service`, `User=bhoomi`, PID 10289 | 07 |
| nginx in front as reverse proxy | 301 on :80, TLS + proxy on :443 → 127.0.0.1:3000 | 09b, 10 |
| Config file + env vars, not hard-coded | `/etc/bhoomi-web/app.env` `0640 root:bhoomi` | 06 |
| SSH key login, password login disabled | `passwordauthentication no`, `permitrootlogin no` | 11–13 |
| Firewall only SSH, HTTP, HTTPS | ufw 22 LIMIT / 80 / 443, default deny | 14 |
| Verify with curl, ss, ping, dig | listeners, DNS, ping, HTTP codes | 15, 25 |
| Break, diagnose, fix | app stopped → 502 → log evidence → 200 | 17 |
| Health-check script with thresholds + timestamps | disk/mem/CPU/app/units, exit 0/1/2, UTC log | 21–23 |
| `setup.sh` for a fresh VM | idempotent re-run → `SETUP COMPLETE` | 24 |

**Repository:** `app/` (Express) · `deploy/` (systemd unit, nginx site, `app.env.example`,
sshd drop-in) · `scripts/` (`setup.sh`, `healthcheck.sh`, `verify.sh`,
`troubleshoot-lab.sh`) · `docs/` (architecture, request flow, troubleshooting, git workflow,
runbook, screenshots) · `report/` (this report and its figure).
