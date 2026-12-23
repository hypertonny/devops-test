# Command playbook (with screenshot checklist)

**Shell:** bash (you are in bash now). Every command is short enough that it will not wrap,
so a copy-paste never splits into two commands. **Paste one line at a time.**

`[SHOT nn]` marks where to screenshot: save as `docs/screenshots/nn-name.png`.

```bash
cd ~/hypertonny/bnh/vijaybhoomi/devops
mkdir -p docs/screenshots
```

---

## SECTION R — Reset (only needed to undo the first attempt)

```bash
sudo userdel -r bhoomi 2>/dev/null; sudo groupdel bhoomi
sudo rm -rf /opt/bhoomi-web /etc/bhoomi-web
sudo rm -rf /var/log/bhoomi-web /var/lib/bhoomi
sudo rm -rf /etc/ssl/bhoomi-web /var/cache/bhoomi-web
sudo rm -f /etc/systemd/system/bhoomi-web.service
sudo rm -f /etc/ssh/sshd_config.d/01-hardening.conf
sudo rm -f /etc/cron.d/bhoomi-healthcheck
sudo rm -f /etc/nginx/sites-available/nginx-bhoomi.conf
sudo rm -f /etc/nginx/sites-enabled/nginx-bhoomi.conf
rm -rf app/node_modules
```

Optional — remove the packages too (not required, apt is idempotent):

```bash
sudo apt-get purge -y nginx nginx-common
sudo apt-get autoremove -y
```

Check the reset is clean (all should say "No such file" / "no such user"):

```bash
id bhoomi
ls -ld /opt/bhoomi-web /etc/bhoomi-web
```

---

## SECTION 0 — Pre-flight `[SHOT 01]`

```bash
hostnamectl | head -n 8
cat /etc/os-release | head -n 3
id
uname -r
df -h /
free -h
nproc
node -v; npm -v; git --version
```
→ `docs/screenshots/01-system-info.png`

---

## SECTION 1 — Prepare the server

```bash
# 1.1 Packages  [SHOT 02]
sudo apt-get update
sudo apt-get install -y nginx openssh-server ufw curl openssl
sudo apt-get install -y rsync jq dnsutils
nginx -v; ssh -V; node -v
```
→ `docs/screenshots/02-packages-installed.png`

```bash
# 1.2 Service user: no shell, no sudo, no password  [SHOT 03]
sudo useradd -r -m -d /var/lib/bhoomi -s /usr/sbin/nologin bhoomi
id bhoomi
getent passwd bhoomi
sudo -l -U bhoomi
```
→ `docs/screenshots/03-service-user.png`
(`sudo -l -U bhoomi` saying *not allowed to run sudo* is the expected result.)

```bash
# 1.3 Directories  [SHOT 04]
sudo mkdir -p /opt/bhoomi-web/app /opt/bhoomi-web/scripts
sudo mkdir -p /etc/bhoomi-web /var/log/bhoomi-web
sudo mkdir -p /etc/ssl/bhoomi-web
sudo chown root:bhoomi /etc/bhoomi-web
sudo chmod 750 /etc/bhoomi-web
sudo chown bhoomi:bhoomi /var/log/bhoomi-web
sudo chmod 750 /var/log/bhoomi-web
sudo chown bhoomi:bhoomi /var/lib/bhoomi
sudo chmod 700 /var/lib/bhoomi
sudo chmod 755 /opt/bhoomi-web /opt/bhoomi-web/app
sudo chmod 755 /opt/bhoomi-web/scripts /etc/ssl/bhoomi-web
ls -ld /opt/bhoomi-web /opt/bhoomi-web/app
ls -ld /opt/bhoomi-web/scripts /etc/bhoomi-web
ls -ld /var/log/bhoomi-web /var/lib/bhoomi /etc/ssl/bhoomi-web
```
→ `docs/screenshots/04-directory-permissions.png`

---

## SECTION 2 — Deploy the application

```bash
# 2.1 Install deps, copy the app  [SHOT 05]
npm --prefix app install --omit=dev
sudo rsync -a --exclude .git app/ /opt/bhoomi-web/app/
sudo rsync -a scripts/ /opt/bhoomi-web/scripts/
sudo cp README.md /opt/bhoomi-web/README.md
sudo chmod +x /opt/bhoomi-web/scripts/*.sh
sudo chown -R root:root /opt/bhoomi-web/app
ls -l /opt/bhoomi-web/app
du -sh /opt/bhoomi-web/app/node_modules
```
→ `docs/screenshots/05-app-deployed.png`

```bash
# 2.2 Config file + env vars  [SHOT 06]
sudo cp deploy/app.env.example /etc/bhoomi-web/app.env
sudo chown root:bhoomi /etc/bhoomi-web/app.env
sudo chmod 640 /etc/bhoomi-web/app.env
ls -l /etc/bhoomi-web/app.env
cat /etc/bhoomi-web/app.env
```
→ `docs/screenshots/06-env-config.png`

```bash
# 2.3 systemd service  [SHOT 07]
sudo cp deploy/bhoomi-web.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now bhoomi-web
sleep 2
systemctl status bhoomi-web --no-pager
ps -o user,pid,cmd -C node
```
→ `docs/screenshots/07-systemd-service.png`

```bash
# 2.4 App answers on loopback  [SHOT 08]
curl -s http://127.0.0.1:3000/health | jq .
curl -s http://127.0.0.1:3000/api/info | jq .
```
→ `docs/screenshots/08-app-health-direct.png`

```bash
# 2.5 TLS certificate  [SHOT 09]
cd /etc/ssl/bhoomi-web
H=$(hostname)
F="-x509 -newkey rsa:2048 -nodes -days 365"
sudo openssl req $F -subj /CN=$H -keyout bhoomi.key -out bhoomi.crt
sudo chmod 600 bhoomi.key
sudo openssl x509 -in bhoomi.crt -noout -subject -dates
cd ~/hypertonny/bnh/vijaybhoomi/devops
```
→ `docs/screenshots/09-nginx-tls.png`

```bash
# 2.5b nginx reverse proxy
sudo cp deploy/nginx-bhoomi.conf /etc/nginx/sites-available/
cd /etc/nginx/sites-enabled
sudo ln -sf ../sites-available/nginx-bhoomi.conf .
sudo rm -f default
cd ~/hypertonny/bnh/vijaybhoomi/devops
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl restart nginx
systemctl is-active nginx
```
→ `docs/screenshots/09b-nginx-enabled.png`

```bash
# 2.6 Prove the proxy path  [SHOT 10]
curl -s -o /dev/null -w '%{http_code}\n' http://localhost/health
curl -sk https://localhost/health | jq .
curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/
curl -sk -I https://localhost/ | head -n 8
```
→ `docs/screenshots/10-nginx-proxy-curl.png`

---

## SECTION 3 — Secure and network it

```bash
# 3.1 Install your public key, test key-only login  [SHOT 11]
mkdir -p ~/.ssh; chmod 700 ~/.ssh
cat ~/.ssh/sojo-46.pub >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
wc -l ~/.ssh/authorized_keys
sudo systemctl enable --now ssh
ssh -i ~/.ssh/sojo-46 sojo@localhost 'echo KEY-LOGIN-OK'
ssh -i ~/.ssh/sojo-46 sojo@localhost 'whoami; hostname'
```
→ `docs/screenshots/11-ssh-key-login.png`

```bash
# 3.2 Harden sshd  [SHOT 12]
sudo cp deploy/01-hardening.conf /etc/ssh/sshd_config.d/
sudo sshd -t
sudo systemctl reload ssh
sudo sshd -T > /tmp/sshd.txt
grep -E '^(passwordaut|pubkeyaut|permitroot|allowusers)' /tmp/sshd.txt
```
→ `docs/screenshots/12-ssh-hardening.png`

```bash
# 3.3 Password login must be refused  [SHOT 13]
ssh -o PubkeyAuthentication=no sojo@localhost
ssh -i ~/.ssh/sojo-46 sojo@localhost 'echo still-in-OK'
```
→ `docs/screenshots/13-ssh-password-refused.png`
(First prints `Permission denied (publickey).`, second prints `still-in-OK`.)

```bash
# 3.4 Firewall: only 22, 80, 443  [SHOT 14]
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw --force enable
sudo ufw status verbose
```
→ `docs/screenshots/14-ufw-rules.png`

```bash
# 3.5 Verify with curl, ss, dig, ping  [SHOT 15 + 16]
curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
sudo ss -tlnp | grep -E ':(22|80|443|3000) '
dig +short localhost A
dig +short github.com A
grep nameserver /etc/resolv.conf
ping -c 3 127.0.0.1
ping -c 2 -W 2 1.1.1.1
ip -4 addr show | grep inet
```
→ `docs/screenshots/15-verify-curl-ss.png`, `16-verify-ping-dig.png`

```bash
# 3.6 Break -> diagnose -> fix (4 scenarios)
sudo ./scripts/troubleshoot-lab.sh break    1
curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
./scripts/troubleshoot-lab.sh diagnose 1
sudo ./scripts/troubleshoot-lab.sh fix      1
```
→ `docs/screenshots/17-break-app-stopped.png`

```bash
sudo ./scripts/troubleshoot-lab.sh break    2
curl -sS --max-time 5 http://localhost/health
./scripts/troubleshoot-lab.sh diagnose 2
sudo ./scripts/troubleshoot-lab.sh fix      2
```
→ `docs/screenshots/18-break-port-blocked.png`

```bash
sudo ./scripts/troubleshoot-lab.sh break    3
./scripts/troubleshoot-lab.sh diagnose 3
sudo ./scripts/troubleshoot-lab.sh fix      3
```
→ `docs/screenshots/19-break-wrong-port.png`

```bash
sudo ./scripts/troubleshoot-lab.sh break    4
./scripts/troubleshoot-lab.sh diagnose 4
sudo ./scripts/troubleshoot-lab.sh fix      4
```
→ `docs/screenshots/20-break-nginx-stopped.png`

---

## SECTION 4 — Monitor and automate

```bash
# 4.1 Health check  [SHOT 21]
sudo /opt/bhoomi-web/scripts/healthcheck.sh
sudo tail -n 8 /var/log/bhoomi-web/healthcheck.log
```
→ `docs/screenshots/21-healthcheck-ok.png`

```bash
# 4.2 Thresholds + failure path  [SHOT 22]
cd /etc/bhoomi-web
printf 'DISK_WARN=1\nDISK_CRIT=2\n' | sudo tee healthcheck.env
sudo /opt/bhoomi-web/scripts/healthcheck.sh; echo "exit=$?"
sudo rm /etc/bhoomi-web/healthcheck.env
sudo systemctl stop bhoomi-web
sudo /opt/bhoomi-web/scripts/healthcheck.sh; echo "exit=$?"
sudo systemctl start bhoomi-web
sudo /opt/bhoomi-web/scripts/healthcheck.sh; echo "exit=$?"
```
→ `docs/screenshots/22-healthcheck-warn-crit.png`

```bash
# 4.3 Every 5 minutes via cron  [SHOT 23]
L='*/5 * * * * bhoomi /opt/bhoomi-web/scripts/healthcheck.sh -q'
printf 'SHELL=/bin/bash\n' | sudo tee /etc/cron.d/bhoomi-healthcheck
printf '%s\n' "$L" | sudo tee -a /etc/cron.d/bhoomi-healthcheck
sudo chmod 644 /etc/cron.d/bhoomi-healthcheck
cat /etc/cron.d/bhoomi-healthcheck
```
→ `docs/screenshots/23-cron-schedule.png`

```bash
# 4.4 Reproducible setup: re-run setup.sh (idempotent)  [SHOT 24]
sudo bash ./scripts/setup.sh 2>&1 | tee /tmp/setup-rerun.log
```
→ `docs/screenshots/24-setup-sh-rerun.png`

```bash
# 4.5 Full verification  [SHOT 25]
bash ./scripts/verify.sh --full 2>&1 | tee /tmp/verify-full.log
```
→ `docs/screenshots/25-verify-full.png`

---

## SECTION 5 — Git: commits, branches, PRs, conflict, tag

```bash
git config --global --list | grep -E 'user\.|init\.'
git init -b main
```

One commit per block:

```bash
git add .gitignore app/package.json app/server.js
git commit -m "chore: bootstrap Node/Express app and ignores"
git add app/public/index.html
git commit -m "feat(app): add dashboard page that polls /health"
git add deploy/bhoomi-web.service deploy/app.env.example
git commit -m "feat(deploy): add hardened systemd unit and env template"
git add deploy/nginx-bhoomi.conf
git commit -m "feat(deploy): add nginx reverse proxy with TLS"
git add deploy/01-hardening.conf
git commit -m "feat(security): add sshd drop-in for key-only login"
git add scripts/setup.sh
git commit -m "feat(scripts): add idempotent setup.sh for fresh VM"
git add scripts/healthcheck.sh
git commit -m "feat(monitoring): add healthcheck.sh with thresholds"
git add scripts/verify.sh scripts/troubleshoot-lab.sh patches/
git commit -m "feat(ops): add verify.sh and break/fix lab"
git add README.md docs/
git commit -m "docs: add README, architecture and runbooks"
```

```bash
git log --oneline
```
→ `docs/screenshots/26-git-commits.png`

```bash
git remote add origin git@github.com:hypertonny/devops-test.git
git push -u origin main
BASE=$(git rev-parse HEAD)
```

**Branch 1 → PR 1 (clean merge)**

```bash
git checkout -b feature/api-metrics
git apply patches/feature-api-metrics.patch
git add app/server.js
git commit -m "feat(api): add /api/metrics and X-Request-Count"
git push -u origin feature/api-metrics
```
GitHub: **New pull request → feature/api-metrics → main → Create → Merge**.
→ `docs/screenshots/27-pr1-merged.png`

**Branch 2 → PR 2 (deliberate conflict)**

```bash
git checkout -b feature/request-logging $BASE
git apply patches/feature-request-logging.patch
git add app/server.js
git commit -m "feat(logging): log each request as JSON to journal"
git push -u origin feature/request-logging
```
GitHub: **New pull request → feature/request-logging → main** → it reports the conflict.
→ `docs/screenshots/28-pr2-conflict-reported.png`

Resolve locally:

```bash
git fetch origin
git checkout main
git merge --ff-only origin/main
git checkout feature/request-logging
git merge main
git status
sed -n '25,65p' app/server.js
```
→ `docs/screenshots/29-conflict-markers.png`

Edit `app/server.js`: keep **both** blocks (metrics first, then the logging middleware),
delete every `<<<<<<<`, `=======`, `>>>>>>>` line — exact final code is in
`docs/git-workflow.md` under "Conflict resolution". Then:

```bash
node --check app/server.js
grep -n '<<<<<<<' app/server.js; echo "exit=$?"
git add app/server.js
git commit -m "merge: keep metrics and request logging"
git push
```
GitHub: PR #2 is now mergeable → **Merge pull request → Confirm merge**.
→ `docs/screenshots/30-pr2-merged.png`

Redeploy and confirm both features, then tag the release:

```bash
git checkout main
git pull
npm --prefix app install --omit=dev
sudo rsync -a --exclude .git app/ /opt/bhoomi-web/app/
sudo chown -R root:root /opt/bhoomi-web/app
sudo systemctl restart bhoomi-web
curl -s http://127.0.0.1:3000/api/metrics | jq .
curl -s -D- -o /dev/null http://127.0.0.1:3000/health | grep -i x-request
sudo journalctl -u bhoomi-web -n 5 --no-pager
```
→ `docs/screenshots/31-both-features-live.png`

```bash
git tag -a v1.0 -m "v1.0: production deployment"
git push origin v1.0
git tag -n
git log --oneline --graph --decorate --all | head -n 20
```
→ `docs/screenshots/32-release-tag.png`

```bash
cp ~/Pictures/*.png docs/screenshots/
git add docs/screenshots/
git commit -m "docs: add evidence screenshots"
git push
```
→ `docs/screenshots/33-github-repo.png`

---

## Screenshot checklist

| # | File | What it must show |
|---|---|---|
| 01 | `01-system-info.png` | hostname, Ubuntu version, user, disk/memory/CPU |
| 02 | `02-packages-installed.png` | nginx/ssh/node versions after apt |
| 03 | `03-service-user.png` | `id bhoomi`, nologin shell, no sudo |
| 04 | `04-directory-permissions.png` | `ls -ld` for app/config/log/home dirs |
| 05 | `05-app-deployed.png` | `/opt/bhoomi-web/app` root-owned, node_modules |
| 06 | `06-env-config.png` | `app.env` contents, `-rw-r----- root bhoomi` |
| 07 | `07-systemd-service.png` | `systemctl status` active + node as `bhoomi` |
| 08 | `08-app-health-direct.png` | `/health` + `/api/info` JSON on :3000 |
| 09 | `09-nginx-tls.png` | cert subject/dates, `chmod 600` key |
| 09b | `09b-nginx-enabled.png` | `nginx -t`, symlink, nginx active |
| 10 | `10-nginx-proxy-curl.png` | 301 on HTTP, 200 + headers on HTTPS |
| 11 | `11-ssh-key-login.png` | key-only SSH printing KEY-LOGIN-OK |
| 12 | `12-ssh-hardening.png` | `sshd -T`: passwordauthentication no |
| 13 | `13-ssh-password-refused.png` | `Permission denied (publickey).` |
| 14 | `14-ufw-rules.png` | ufw: 22 limit, 80/443 allow, default deny |
| 15 | `15-verify-curl-ss.png` | curl result + `ss -tlnp` listeners |
| 16 | `16-verify-ping-dig.png` | dig + ping output |
| 17 | `17-break-app-stopped.png` | 502, diagnosis, recovery to 200 |
| 18 | `18-break-port-blocked.png` | timeout, ufw deny rule, recovery |
| 19 | `19-break-wrong-port.png` | unit active on 3001, upstream refused, fix |
| 20 | `20-break-nginx-stopped.png` | connection refused, app healthy, restart |
| 21 | `21-healthcheck-ok.png` | all OK lines with timestamps |
| 22 | `22-healthcheck-warn-crit.png` | WARN/CRIT with non-zero exit codes |
| 23 | `23-cron-schedule.png` | `/etc/cron.d/bhoomi-healthcheck` |
| 24 | `24-setup-sh-rerun.png` | setup.sh idempotent re-run, SETUP COMPLETE |
| 25 | `25-verify-full.png` | verify.sh --full sections |
| 26 | `26-git-commits.png` | `git log --oneline` with 9 commits |
| 27 | `27-pr1-merged.png` | PR #1 merged on GitHub |
| 28 | `28-pr2-conflict-reported.png` | PR #2 showing the conflict |
| 29 | `29-conflict-markers.png` | conflict markers in `app/server.js` |
| 30 | `30-pr2-merged.png` | PR #2 merged after resolution |
| 31 | `31-both-features-live.png` | `/api/metrics` + X-Request-Count + log lines |
| 32 | `32-release-tag.png` | `git tag -n`, graph with merges |
| 33 | `33-github-repo.png` | repository home page |
