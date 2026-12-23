# Report outline (4-6 pages)

Copy this skeleton into your report document (`report/report.md` or `.docx`) and paste the
real screenshots from `docs/screenshots/` where marked. Every placeholder tells you which
screenshot number to insert.

---

## Title block

**DevOps Deployment of a Simple Web Application on a Hardened Ubuntu Server**
Name / roll number / course / date
Repository: `https://github.com/hypertonny/devops-test` · Tag: `v1.0`
Host: `sojo-46`, Ubuntu 26.04.1 LTS, kernel 7.0.0-48-generic, 8 vCPU, 7.5 GiB RAM

---

## 1. Objective and scope (¼ page)

One paragraph: deploy a Node.js/Express web app on a fresh Ubuntu server; prepare the
server (user, permissions, packages), run it as a managed service under an unprivileged
user, put nginx in front as a reverse proxy with TLS, harden SSH, restrict the firewall to
SSH/HTTP/HTTPS, verify the result with `curl`/`ss`/`ping`/`dig`, break it on purpose and fix
it, add monitoring and a reproducible setup script, and manage everything with Git
(branches, PRs, a resolved conflict, a `v1.0` tag).

## 2. Architecture (¾ page)

* Insert the ASCII/box diagram from `docs/architecture.md` as a figure.
  Suggested caption: *Figure 1 — Request path: client → ufw → nginx (:443, TLS) →
  systemd `bhoomi-web.service` (user `bhoomi`, 127.0.0.1:3000) → Express → response.*
* Component table (layer / component / location / purpose) — copy from
  `docs/architecture.md`.
* Filesystem + permissions table:

| Path | Mode | Owner | Why |
|---|---|---|---|
| `/opt/bhoomi-web/app` | 0755 | root:root (read-only for `bhoomi`) | code the service cannot modify |
| `/etc/bhoomi-web/app.env` | 0640 | root:bhoomi | config readable by the service only |
| `/var/log/bhoomi-web` | 0750 | bhoomi:bhoomi | log dir the service may write |
| `/etc/ssl/bhoomi-web/bhoomi.key` | 0600 | root:root | TLS private key |
| `/var/lib/bhoomi` | 0700 | bhoomi:bhoomi | home dir, `nologin` shell |

* Short paragraph on trust boundaries: only nginx binds a public port; the app is
  loopback-only; the service user has no shell, no sudo and no capabilities.

## 3. Server setup and deployment (1 page)

| Step | Key command | Evidence (screenshot) |
|---|---|---|
| Machine facts | `hostnamectl`, `df -h`, `free -h`, `nproc` | 01 |
| Packages | `apt-get install nginx openssh-server ufw curl openssl rsync jq …` | 02 |
| Service user | `useradd --system --shell /usr/sbin/nologin … bhoomi`; `id bhoomi` | 03 |
| Permissions | `install -d -m 0750 -o root -g bhoomi /etc/bhoomi-web`; `ls -ld …` | 04 |
| App + deps | `runuser -u bhoomi -- npm install --omit=dev`; `ls -l /opt/bhoomi-web/app` | 05 |
| Config | `/etc/bhoomi-web/app.env` (`0640 root:bhoomi`) | 06 |
| systemd | `systemctl enable --now bhoomi-web`; `systemctl status`; `ps -o user …` | 07 |
| App direct | `curl -s http://127.0.0.1:3000/health \| jq` | 08 |
| nginx + TLS | `nginx -t`; `systemctl status nginx`; `openssl x509 -noout -dates` | 09 |
| Proxy path | 301 on :80, 200 + headers on :443 | 10 |

Add 3-4 sentences on **why systemd and a dedicated user**: supervised restarts
(`Restart=on-failure`), journald logging, and least privilege (`ProtectSystem=strict`,
`NoNewPrivileges`, `PrivateTmp`, empty capability set) — paste the relevant lines of
`deploy/bhoomi-web.service`.

## 4. Networking and security (1 page)

* **SSH hardening** — paste the effective config:

  ```
  $ sudo sshd -T | grep -E 'passwordauthentication|pubkeyauthentication|permitrootlogin|allowusers'
  passwordauthentication no
  pubkeyauthentication yes
  permitrootlogin no
  allowusers sojo
  ```

  Evidence: screenshot 11 (key login works *before* the change), 12 (`sshd -T`),
  13 (`Permission denied (publickey).` when forcing password auth).
  Mention the safety order: install the key → test → `sshd -t` → reload → re-test.

* **Firewall** — paste `sudo ufw status verbose` (14) and explain: default deny incoming,
  default allow outgoing, `22/tcp` rate-limited via `ufw limit`, `80/tcp`, `443/tcp` only.
  Note that SSH is allowed *before* `ufw enable`.

* **Verification table** — fill with the real output from screenshots 15 and 16:

  | Check | Command | Observed result |
  |---|---|---|
  | HTTPS app response | `curl -sk -o /dev/null -w '%{http_code}' https://localhost/health` | 200 |
  | HTTP redirect | `curl -s -o /dev/null -w '%{http_code}' http://localhost/health` | 301 |
  | Listeners | `sudo ss -tlnp \| grep -E ':(22\|80\|443\|3000)'` | nginx :443/:80, node 127.0.0.1:3000, sshd :22 |
  | Loopback reachability | `ping -c 3 127.0.0.1` | 0% packet loss |
  | Name resolution | `dig +short localhost A` | 127.0.0.1 |
  | External DNS | `dig +short github.com A` | (your result) |
  | Resolver config | `cat /etc/resolv.conf` | `nameserver 127.0.0.53` (systemd-resolved) |

## 5. How an HTTP request reaches the app (¾ page)

Condense `docs/http-request-flow.md` into four numbered stages, one short paragraph each:

1. **DNS** — name → IP; `/etc/hosts` for `localhost`, `systemd-resolved` at `127.0.0.53`
   otherwise; `A`/`AAAA` records and TTL.
2. **TCP (Layer 4)** — three-way handshake to `<ip>:443`; packet crosses `ufw`/netfilter
   before reaching the listening socket; timeout (filtered) vs. connection refused (no
   listener) vs. 502 (listener present, upstream refused).
3. **TLS (Layers 5-6)** — handshake, certificate served by nginx, TLS 1.2/1.3 only,
   everything after this is encrypted.
4. **HTTP (Layer 7)** — nginx matches `server`/`location`, adds `X-Forwarded-*` headers,
   proxies over loopback `127.0.0.1:3000` with keepalive; Express answers `/health`;
   response passes back through nginx, which adds HSTS / `X-Frame-Options` /
   `X-Content-Type-Options` / `Referrer-Policy`.

Include the OSI/layer mapping table from `docs/http-request-flow.md` trimmed to 4 rows.

## 6. Troubleshooting write-up (1 page)

Summarise the four deliberate failures; one compact table plus a short narrative for the
scenario you consider most instructive (usually Scenario 2 or 3):

| # | Injected fault | Symptom | Key evidence | Root cause | Fix |
|---|---|---|---|---|---|
| 1 | `systemctl stop bhoomi-web` | 502 Bad Gateway | unit `inactive`, nginx `Connection refused … upstream 127.0.0.1:3000`, `ss` shows no :3000 | upstream not running | `systemctl start bhoomi-web` |
| 2 | `ufw deny 80/tcp` | HTTP times out, HTTPS fine | nginx listening on :80, `ufw status numbered` shows DENY before ALLOW, nginx log empty | firewall dropped packets | delete the deny rule |
| 3 | `APP_PORT=3001` in `app.env` | 502 while unit is `active` | `ss` shows :3001, nginx upstream :3000 | configuration drift between two files | restore `app.env`, restart |
| 4 | `systemctl stop nginx` | connection refused on :443 | `ss` shows no 80/443, app healthy on loopback | proxy tier down | `nginx -t && systemctl start nginx` |

Insert screenshots 17-20. End with 2-3 sentences on the diagnostic method: check the layer
closest to the failure first (unit state → listening socket → proxy log → firewall), and
distinguish *timeout* / *connection refused* / *502* because each points to a different
layer. Mention the preventative measures added afterwards (config test before reload,
allow SSH before enabling ufw, key check before disabling password login).

## 7. Monitoring and automation (¾ page)

* `healthcheck.sh`: what it checks (disk on `/`, memory via `/proc/meminfo`, CPU load per
  core via `/proc/loadavg`, `/health` through HTTP, systemd units), thresholds, log format
  with ISO-8601 UTC timestamps, exit codes 0/1/2. Paste screenshot 21 (all OK) and 22
  (WARN/CRIT with non-zero exit). Mention the cron entry (23).
* Paste one real log snippet:

  ```
  <timestamp> OK   disk: 12% used on /
  <timestamp> OK   memory: 42% used (3.2/7.5 GiB)
  <timestamp> OK   cpu: load1=0.35 on 8 cores (0.04/core)
  <timestamp> OK   app: http://127.0.0.1:3000/health -> HTTP 200 status=ok
  <timestamp> OK   result: OK
  ```

* `setup.sh`: idempotent, `set -Eeuo pipefail` + `ERR` trap with line number, root and
  distro checks, refuses to disable SSH password login when no key is present, `nginx -t`
  and `sshd -t` before reload, allows SSH before enabling ufw, verifies with curl at the end.
  Screenshot 24 (idempotent re-run) and 25 (`verify.sh --full`).

## 8. Git workflow (¾ page)

* 9+ commits (`git log --oneline` — screenshot 26), `.gitignore` contents and what is
  excluded (`node_modules`, `app.env`, `*.key`, logs).
* Branch/PR table:

  | Branch | PR | Change | Outcome |
  |---|---|---|---|
  | `feature/api-metrics` | #1 | `/api/metrics` + `X-Request-Count` header | merged cleanly |
  | `feature/request-logging` | #2 | JSON request logging to journald | conflict in `app/server.js`, resolved keeping both blocks |

* Conflict write-up: why it happened (both branches insert middleware at the same anchor
  `app.use(express.json());`, cut from the same base), what the markers looked like
  (screenshot 29), how it was resolved (`git add` → `git commit` → push →
  PR mergeable, screenshots 28/30), and how it was verified (`node --check`, redeploy,
  `/api/metrics` returns counters and journald shows JSON log lines).
* Release: annotated tag `v1.0` (screenshot 31), graph (32), repo home (33).

## 9. Conclusion (¼ page)

What works, what you verified with real commands, and what you would do with more time
(Let's Encrypt/certbot certificate, systemd timer instead of cron, Prometheus node_exporter
+ alerting, Docker/Ansible for provisioning, off-host log shipping, UFW rules for Docker
published ports).

---

## Appendix A — Repository map (short)

`screenshots/` index (01-33) with a one-line caption each — reuse the table at the end of
`docs/playbook.md`.

## Page budget

| Section | Pages |
|---|---|
| 1 Objective | 0.25 |
| 2 Architecture + tables | 0.75 |
| 3 Server setup & deployment | 1.0 |
| 4 Networking & security | 1.0 |
| 5 HTTP request flow | 0.75 |
| 6 Troubleshooting | 1.0 |
| 7 Monitoring & automation | 0.75 |
| 8 Git workflow | 0.75 |
| 9 Conclusion | 0.25 |
| **Total** | **≈ 6 pages including figures** |
