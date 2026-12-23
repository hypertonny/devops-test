#!/usr/bin/env bash
# =============================================================================
# verify.sh - prove the deployment works: app, nginx, sockets, DNS, firewall
# -----------------------------------------------------------------------------
# Produces clearly-labelled sections that are easy to screenshot for the report.
# Read-only: it changes nothing.
#
# Usage: ./scripts/verify.sh            (does not need root)
#        ./scripts/verify.sh --full     (also shows ufw status and file perms)
# =============================================================================
set -uo pipefail

FULL=0
[[ "${1:-}" == "--full" ]] && FULL=1

FQDN="${FQDN:-localhost}"
HOST_IP="${HOST_IP:-$(hostname -I | awk '{print $1}')}"

hr()  { printf '\n=============== %s ===============\n' "$*"; }
run() { printf '\n$ %s\n' "$*"; eval "$@" 2>&1 || printf '(command exited %s)\n' "$?"; }

hr "1. Service state (systemd)"
run "systemctl is-active bhoomi-web nginx ssh"
run "systemctl status bhoomi-web --no-pager -l | head -n 14"
run "ps -o user,pid,ppid,cmd -C node | head -n 5"

hr "2. App direct on loopback (bypasses nginx)"
run "curl -sS -i http://127.0.0.1:3000/health"
run "curl -sS http://127.0.0.1:3000/api/info | jq ."

hr "3. Through nginx: HTTP redirect + HTTPS proxy"
run "curl -sS -o /dev/null -w 'http  -> %{http_code} redirect: %{redirect_url}\n' http://localhost/health"
run "curl -sS -k -i https://localhost/health"
run "curl -sS -k -o /dev/null -w 'https -> %{http_code}  tls: %{ssl_verify_result}  size: %{size_download}B  time: %{time_total}s\n' https://localhost/"
run "curl -sS -k -I https://localhost/ | head -n 12"

hr "4. Listening sockets (ss)"
run "sudo ss -tlnp | grep -E ':(22|80|443|3000)\b' || ss -tln"
run "sudo ss -tlnp | awk 'NR==1 || /:80 |:443 |:3000 /'"

hr "5. Firewall (ufw)"
if [[ "$FULL" -eq 1 ]]; then
  run "sudo ufw status verbose"
  run "sudo ufw status numbered"
else
  run "sudo ufw status"
fi

hr "6. DNS resolution (dig / getent)"
run "dig +short localhost A"
run "dig +short $FQDN A @127.0.0.53 || dig +short $FQDN A"
run "getent hosts $FQDN"
run "dig +short github.com A"
run "cat /etc/resolv.conf | grep -E 'nameserver|search'"

hr "7. Reachability (ping)"
run "ping -c 3 127.0.0.1"
run "ping -c 3 $HOST_IP"
run "ping -c 2 -W 2 1.1.1.1"

hr "8. SSH configuration"
run "sudo sshd -T | grep -E '^(port|passwordauthentication|pubkeyauthentication|permitrootlogin|allowusers|x11forwarding) '"
run "sudo grep -rE '^(PasswordAuthentication|PubkeyAuthentication|PermitRootLogin|AllowUsers)' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null"
run "ls -l ~/.ssh/authorized_keys && awk '{print \$1, \$3}' ~/.ssh/authorized_keys"

if [[ "$FULL" -eq 1 ]]; then
  hr "9. Users, groups and permissions"
  # /etc/bhoomi-web and /var/log/bhoomi-web are 750 root:bhoomi, so reading inside them
  # needs root - use sudo here or the section prints Permission denied.
  run "id bhoomi; getent passwd bhoomi"
  run "sudo ls -ld /opt/bhoomi-web /opt/bhoomi-web/app /etc/bhoomi-web /var/log/bhoomi-web /etc/ssl/bhoomi-web"
  run "sudo ls -l /etc/bhoomi-web/app.env /opt/bhoomi-web/app/server.js"
  run "sudo stat -c '%A %U:%G %n' /etc/bhoomi-web/app.env /opt/bhoomi-web/app/server.js /var/log/bhoomi-web"
  hr "10. Health check script"
  run "sudo /opt/bhoomi-web/scripts/healthcheck.sh"
fi

hr "Done"
