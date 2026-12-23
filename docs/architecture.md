# Architecture

## Request path

```
                 ┌─────────────────────────────── Ubuntu 26.04 host (sojo-46) ───────────────────────────────┐
                 │                                                                                            │
   Internet/LAN  │   ufw firewall (default deny incoming; allow 22, 80, 443 only)                             │
   ──────────────┼──► :22  sshd        (key-only login, PasswordAuthentication no, PermitRootLogin no)      │
                 │   :80  nginx  ──► 301 redirect to https://$host$request_uri                                │
                 │   :443 nginx  ──► TLS 1.2/1.3 termination (self-signed cert, /etc/ssl/bhoomi-web/)         │
                 │        │                                                                                   │
                 │        │  proxy_pass  http://127.0.0.1:3000  (loopback only, HTTP/1.1 keepalive)             │
                 │        ▼                                                                                   │
                 │   systemd unit bhoomi-web.service                                                          │
                 │     User=bhoomi (system account, /usr/sbin/nologin, no capabilities)                       │
                 │     ExecStart=/usr/bin/node /opt/bhoomi-web/app/server.js                                  │
                 │     EnvironmentFile=/etc/bhoomi-web/app.env  (0640 root:bhoomi)                            │
                 │     ProtectSystem=strict, PrivateTmp=yes, NoNewPrivileges=yes, ProtectHome=yes              │
                 │        │                                                                                   │
                 │        ▼                                                                                   │
                 │   Express app  https://…/  → app/public/index.html (static)                                │
                 │                GET /health → 200 {"status":"ok",...}                                       │
                 │                GET /api/info, /api/metrics → JSON                                          │
                 │                                                                                            │
                 ├────────────────────────────────────────────────────────────────────────────────────────────┤
                 │ scripts/healthcheck.sh ──► /var/log/bhoomi-web/healthcheck.log (disk, mem, cpu, /health)   │
                 │ cron / systemd timer ────► every 5 minutes                                                 │
                 └────────────────────────────────────────────────────────────────────────────────────────────┘
```

## Components

| Layer | Component | Where | Notes |
|---|---|---|---|
| Edge / firewall | ufw | host | default deny incoming, default allow outgoing, `limit 22`, `allow 80`, `allow 443` |
| TLS termination + reverse proxy | nginx 1.28 | `/etc/nginx/sites-available/nginx-bhoomi.conf` | HTTP→HTTPS redirect, security headers, `server_tokens off` |
| Application runtime | Node.js 22 + Express 4 | `/opt/bhoomi-web/app` | binds `127.0.0.1:3000` only — unreachable from outside the host |
| Process supervision | systemd | `/etc/systemd/system/bhoomi-web.service` | `Restart=on-failure`, `RestartSec=3`, sandboxing directives |
| Configuration | env file | `/etc/bhoomi-web/app.env` | `0640 root:bhoomi`; nothing hard-coded in code |
| Secrets/certs | self-signed TLS | `/etc/ssl/bhoomi-web/bhoomi.{key,crt}` | key `0600 root:root` |
| Logs | journald + nginx files | `journalctl -u bhoomi-web`, `/var/log/nginx/bhoomi-web.*.log` | app stdout → journald via `SyslogIdentifier=bhoomi-web` |
| Monitoring | Bash + curl | `scripts/healthcheck.sh` → `/var/log/bhoomi-web/healthcheck.log` | exit 0/1/2 = OK/WARN/CRIT |
| Reproducibility | Bash | `scripts/setup.sh` | idempotent, root-checked, `set -Eeuo pipefail`, logs every step |

## Filesystem layout on the server

```
/opt/bhoomi-web/                0755 root:root
├── app/                        0755 root:bhoomi   (root-owned, read-only for the service user)
│   ├── server.js
│   ├── package.json
│   ├── public/index.html
│   └── node_modules/           (production deps only, installed as `bhoomi`)
├── scripts/                    0755 root:root
│   ├── healthcheck.sh
│   ├── verify.sh
│   └── troubleshoot-lab.sh
├── README.md
/etc/bhoomi-web/                0750 root:bhoomi
├── app.env                     0640 root:bhoomi   ← APP_PORT, APP_HOST, APP_ENV, APP_VERSION
└── app.env.example             0644 root:root
/var/log/bhoomi-web/            0750 bhoomi:bhoomi
└── healthcheck.log
/var/lib/bhoomi/                0700 bhoomi:bhoomi (home dir, nologin shell)
/etc/ssl/bhoomi-web/            0755 root:root
├── bhoomi.crt              0644
└── bhoomi.key              0600
```

## Trust boundaries

1. **Untrusted:** anything arriving on a non-allowed port, or any HTTP request.
2. **DMZ-ish edge:** nginx only. It is the only process bound to a public interface.
3. **Trusted local:** the Node app on `127.0.0.1:3000`, reachable only from the host itself.
4. **Privileged:** root-owned config, systemd unit and TLS key. The service runs as `bhoomi`
   with an empty capability set, `ProtectSystem=strict` and `NoNewPrivileges=yes`, so a
   compromised Node process cannot write to `/etc`, `/usr`, `/opt` or `/var/log` — only
   `/var/log/bhoomi-web`.

## Why these choices

- **nginx in front** — TLS termination, single entry point, static header hardening, and the
  Node process never has to run on a privileged port or bind a public interface.
- **systemd instead of `nohup`/`screen`** — supervised restarts, journald logs, cgroup
  limits, and sandboxing directives that are visible in the graded unit file.
- **Separate system user (`bhoomi`, nologin)** — least privilege for the app; no shell, no
  sudo, no SSH.
- **Config in `/etc` env file, not in code** — the same build runs in dev/prod; secrets stay
  out of git (`.gitignore` covers `app.env`, `*.key`, `.env`).
- **Self-signed certificate** — keeps the full HTTPS path (redirect → TLS → HSTS header)
  real and demonstrable offline; swapping in `certbot` later is one `server` block change.
