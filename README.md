# Bhoomi Web — server setup, deployment and operations

DevOps project for a small Node.js/Express web app. Everything needed to take the app
from "works on my laptop" to "running on a hardened Ubuntu server behind nginx, monitored
by a shell script, reproducible on a fresh VM, and reviewed through a Git workflow".

* **Service account:** `bhoomi` (system user, `/usr/sbin/nologin`)
* **App directory:** `/opt/bhoomi-web`
* **Config:** `/etc/bhoomi-web/app.env`
* **Systemd unit:** `bhoomi-web.service`
* **Reverse proxy / TLS:** nginx on `:80` (301 → HTTPS) and `:443`
* **Firewall:** ufw, default deny incoming, only `22`, `80`, `443` allowed

---

## 1. Purpose

The goal is a complete, reproducible deployment of a simple web app on a fresh Ubuntu VM:

1. **Server setup** — directory layout, dedicated service user, least-privilege permissions,
   required packages.
2. **Deployment** — managed background process under the service user (systemd), nginx
   reverse proxy in front, configuration kept in a config file and environment variables.
3. **Security & networking** — SSH key-only login, password login disabled, firewall
   allowing only SSH/HTTP/HTTPS, verification with `curl`, `ss`, `ping`/`dig`, plus a
   documented break-fix exercise.
4. **Monitoring & automation** — `healthcheck.sh` (disk, memory, CPU, `/health` endpoint,
   timestamped log, threshold warnings) and `setup.sh` (reproduces everything on a fresh VM).
5. **Git workflow** — scripts, configs and docs in a GitHub repository, meaningful commits,
   feature branches merged via pull requests, a resolved merge conflict, and a `v1.0` tag.

## 2. Architecture

```
Client ──HTTPS(443)──► ufw ──► nginx (TLS termination, static headers)
                                 │  proxy_pass http://127.0.0.1:3000
                                 ▼
                        systemd: bhoomi-web.service (User=bhoomi)
                                 │
                                 ▼
                        Node.js 22 + Express  /  /health  /api/info
```

Full component table, filesystem layout, trust boundaries and design rationale:
[`docs/architecture.md`](docs/architecture.md).
How one HTTP request travels through DNS, TCP/IP, TLS and HTTP to the app:
[`docs/http-request-flow.md`](docs/http-request-flow.md).

## 3. Repository layout

```
.
├── app/                        # the web application (Express)
│   ├── package.json
│   ├── server.js               # /, /health, /api/info, 404 JSON, graceful shutdown
│   └── public/index.html       # dashboard page that polls /health
├── deploy/                     # files that are installed onto the server
│   ├── bhoomi-web.service      # hardened systemd unit
│   ├── nginx-bhoomi.conf       # reverse proxy + TLS + security headers
│   ├── app.env.example         # template for /etc/bhoomi-web/app.env
│   └── 01-hardening.conf       # sshd drop-in: key-only login
├── scripts/
│   ├── setup.sh                # idempotent full server setup (fresh VM)
│   ├── healthcheck.sh          # disk/memory/CPU/app probe with thresholds + exit codes
│   ├── verify.sh               # curl/ss/dig/ping/sshd -T verification report
│   └── troubleshoot-lab.sh     # deliberate break → diagnose → fix scenarios
├── patches/                    # patches used by the two feature branches
├── docs/
│   ├── architecture.md
│   ├── http-request-flow.md
│   ├── troubleshooting.md      # break/fix write-up
│   ├── git-workflow.md         # branches, PRs, conflict resolution
│   ├── playbook.md             # exact command sequence + screenshot checklist
│   ├── report-outline.md       # structure of the 4-6 page report
│   └── screenshots/            # evidence captured while running the playbook
├── .gitignore
└── README.md
```

## 4. Prerequisites

* Ubuntu 22.04 / 24.04 / 26.04 (Debian-like) with `systemd`
* A user with `sudo`
* An SSH key pair (`ssh-keygen -t ed25519 -f ~/.ssh/bhoomi-key`) for the SSH hardening step
* Outbound internet access (apt, npm)
* Node.js 20+ locally if you want to run the app outside systemd (`node -v`)

## 5. Setup on a fresh VM

```bash
# 1. Clone the repository
git clone git@github.com:hypertonny/devops-test.git
cd bhoomi-web

# 2. Make sure your public key is installed for your admin user
#    (setup.sh refuses to disable password login without one)
ssh-copy-id -i ~/.ssh/bhoomi-key.pub "$USER"@localhost

# 3. One-shot reproducible setup (packages, user, dirs, app, systemd, nginx, TLS,
#    SSH hardening, firewall, verification)
sudo ./scripts/setup.sh

# 4. Verify
./scripts/verify.sh --full
```

`setup.sh` is idempotent — running it again keeps the existing `app.env` and TLS
certificate and simply reconciles the rest. Flags:

| Flag | Effect |
|---|---|
| `--skip-ssh` | do not touch `sshd` (useful when testing without a key installed) |
| `--skip-firewall` | do not touch `ufw` |
| `--src-dir PATH` | install from a different checkout of the repository |

### Manual equivalent (what `setup.sh` automates)

```bash
# packages
sudo apt-get update
sudo apt-get install -y nginx openssh-server ufw curl openssl rsync jq iproute2 dnsutils iputils-ping nodejs npm

# service user
sudo useradd --system --create-home --home-dir /var/lib/bhoomi --shell /usr/sbin/nologin bhoomi

# directories + permissions
sudo install -d -m 0755 -o root  -g root    /opt/bhoomi-web /opt/bhoomi-web/app /opt/bhoomi-web/scripts
sudo install -d -m 0750 -o root  -g bhoomi  /etc/bhoomi-web
sudo install -d -m 0750 -o bhoomi -g bhoomi /var/log/bhoomi-web
sudo install -d -m 0755 -o root  -g root    /etc/ssl/bhoomi-web

# app + dependencies
sudo rsync -a --delete --exclude node_modules app/ /opt/bhoomi-web/app/
sudo chown -R root:bhoomi /opt/bhoomi-web/app
cd /opt/bhoomi-web/app && sudo runuser -u bhoomi -- npm install --omit=dev

# config
sudo install -m 0640 -o root -g bhoomi deploy/app.env.example /etc/bhoomi-web/app.env

# systemd
sudo install -m 0644 deploy/bhoomi-web.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now bhoomi-web

# TLS + nginx
sudo openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
  -keyout /etc/ssl/bhoomi-web/bhoomi.key -out /etc/ssl/bhoomi-web/bhoomi.crt \
  -subj "/CN=$(hostname)"
sudo install -m 0644 deploy/nginx-bhoomi.conf /etc/nginx/sites-available/nginx-bhoomi.conf
sudo ln -sfn /etc/nginx/sites-available/nginx-bhoomi.conf /etc/nginx/sites-enabled/nginx-bhoomi.conf
sudo rm -f /etc/nginx/sites-enabled/default && sudo nginx -t && sudo systemctl restart nginx

# ssh hardening (only after your key is in ~/.ssh/authorized_keys)
sudo install -m 0644 deploy/01-hardening.conf /etc/ssh/sshd_config.d/01-hardening.conf
sudo sshd -t && sudo systemctl reload ssh

# firewall (allow SSH first!)
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit 22/tcp && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw enable
```

## 6. Configuration

The app reads everything from the environment; systemd loads the values from
`/etc/bhoomi-web/app.env` (`0640 root:bhoomi`).

| Variable | Default | Purpose |
|---|---|---|
| `APP_NAME` | `bhoomi-web` | name reported by `/health` and `/api/info` |
| `APP_VERSION` | `1.0.0` | version string reported by the API |
| `APP_ENV` | `production` | environment label |
| `APP_HOST` | `127.0.0.1` | bind address (loopback only — nginx is the only client) |
| `APP_PORT` | `3000` | bind port; must match the `upstream bhoomi_app` in the nginx config |

Change a value, then:

```bash
sudo systemctl restart bhoomi-web
curl -s http://127.0.0.1:3000/health | jq
```

`healthcheck.sh` thresholds are tunable through `/etc/bhoomi-web/healthcheck.env`
(`DISK_WARN/CRIT`, `MEM_WARN/CRIT`, `CPU_WARN/CRIT`, `HEALTH_URL`, `LOG_FILE`).

## 7. Monitoring

```bash
# run once, print + log
sudo -u bhoomi /opt/bhoomi-web/scripts/healthcheck.sh

# look at the log
tail -n 20 /var/log/bhoomi-web/healthcheck.log
```

Example output:

```
2026-01-14T09:12:03Z INFO --- healthcheck start (host=sojo-46, url=http://127.0.0.1:3000/health) ---
2026-01-14T09:12:03Z OK   disk: 12% used on /
2026-01-14T09:12:03Z OK   memory: 42% used (3.2/7.5 GiB)
2026-01-14T09:12:03Z OK   cpu: load1=0.35 on 8 cores (0.04/core)
2026-01-14T09:12:03Z OK   app: http://127.0.0.1:3000/health -> HTTP 200 status=ok
2026-01-14T09:12:03Z OK   service: nginx is active
2026-01-14T09:12:03Z OK   service: bhoomi-web is active
2026-01-14T09:12:03Z OK   result: OK
```

Exit codes: `0` OK, `1` WARN, `2` CRIT. Schedule it every five minutes with cron:

```cron
*/5 * * * * /opt/bhoomi-web/scripts/healthcheck.sh --quiet || logger -t bhoomi-health "healthcheck exited $?"
```

## 8. Security posture

* SSH: `PasswordAuthentication no`, `PubkeyAuthentication yes`, `PermitRootLogin no`,
  `AllowUsers <admin>`, `MaxAuthTries 3`, no X11/agent/TCP forwarding.
* Firewall: default deny incoming; only `22/tcp` (rate-limited), `80/tcp`, `443/tcp`.
* Service: dedicated `bhoomi` system user with `nologin` shell; app files root-owned and
  read-only to the service; systemd sandboxing (`ProtectSystem=strict`, `NoNewPrivileges`,
  `PrivateTmp`, `ProtectHome`, `RestrictNamespaces`, empty capability set).
* Network exposure: the Node process listens on `127.0.0.1:3000` only; nginx terminates
  TLS and adds HSTS, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`,
  `server_tokens off`.
* Secrets: `/etc/bhoomi-web/app.env` is `0640 root:bhoomi`; TLS key is `0600`; `.gitignore`
  excludes `app.env`, `.env*`, `*.key`, `*.pem`.

## 9. Git workflow

* `main` is protected by convention: every change lands through a pull request.
* Two features were developed on separate branches and merged via PRs:
  `feature/api-metrics` and `feature/request-logging`.
* Merging the second branch produced a real conflict in `app/server.js` (both features
  insert middleware at the same anchor); it was resolved by keeping both blocks — the
  write-up is in [`docs/git-workflow.md`](docs/git-workflow.md) and
  [`docs/troubleshooting.md`](docs/troubleshooting.md).
* Release: `v1.0` (annotated tag) marks the deployed, verified state.

```bash
git log --oneline --graph --decorate --all
git tag -n
```

## 10. Documentation index

| Document | Contents |
|---|---|
| [`docs/architecture.md`](docs/architecture.md) | diagram, components, permissions, trust boundaries, rationale |
| [`docs/http-request-flow.md`](docs/http-request-flow.md) | how a request travels: DNS → TCP → TLS → HTTP → nginx → app, OSI layers, IP/ports |
| [`docs/playbook.md`](docs/playbook.md) | exact commands per section + what to screenshot |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | four break/fix scenarios with diagnosis and resolution |
| [`docs/git-workflow.md`](docs/git-workflow.md) | commits, branches, PRs, conflict resolution, tag |
| [`docs/report-outline.md`](docs/report-outline.md) | structure of the 4-6 page report |

## 11. Common commands

```bash
sudo systemctl status bhoomi-web nginx        # service state
sudo journalctl -u bhoomi-web -f              # live app logs
sudo tail -f /var/log/nginx/bhoomi-web.error.log
curl -s http://127.0.0.1:3000/health | jq     # app direct (loopback)
curl -sk https://localhost/health | jq        # through nginx (TLS)
sudo ss -tlnp | grep -E ':(22|80|443|3000)'   # listeners
sudo ufw status numbered                      # firewall
sudo sshd -T | grep -E 'passwordauthentication|permitrootlogin'
sudo nginx -t && sudo systemctl reload nginx  # validate + apply proxy changes
```
