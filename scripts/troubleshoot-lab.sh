#!/usr/bin/env bash
# =============================================================================
# troubleshoot-lab.sh - deliberately break things, then diagnose and fix them
# -----------------------------------------------------------------------------
# Each scenario has three phases so you can screenshot the breakage, the
# diagnosis and the recovery:
#
#   sudo ./scripts/troubleshoot-lab.sh break   <1|2|3|4>
#        ./scripts/troubleshoot-lab.sh diagnose <1|2|3|4>
#   sudo ./scripts/troubleshoot-lab.sh fix     <1|2|3|4>
#
# Scenarios:
#   1  app-stopped     service bhoomi-web is stopped      -> nginx answers 502
#   2  port-blocked    ufw denies 80/tcp                  -> curl times out
#   3  wrong-port      app.env points at port 3001        -> nginx answers 502
#   4  nginx-stopped   nginx is stopped                   -> connection refused
# =============================================================================
set -uo pipefail

ACTION="${1:-}"
SCENARIO="${2:-}"
APP_NAME="bhoomi-web"
ETC_ENV="/etc/bhoomi-web/app.env"

hr() { printf '\n--- %s ---\n' "$*"; }

require_root() {
  [[ $EUID -eq 0 ]] || { echo "this action needs root: sudo $0 $ACTION $SCENARIO" >&2; exit 1; }
}

usage() { sed -n '2,22p' "$0"; exit 64; }

[[ -n "$ACTION" && -n "$SCENARIO" ]] || usage

case "$ACTION:$SCENARIO" in

  # ---------------------------------------------------------------- 1. app stopped
  break:1)
    require_root
    hr "BREAK 1: stopping $APP_NAME"
    systemctl stop "$APP_NAME"
    systemctl is-active "$APP_NAME" || true
    echo "Expect: curl through nginx now returns 502 Bad Gateway."
    ;;
  diagnose:1)
    hr "DIAGNOSE 1: app stopped"
    echo "\$ systemctl status $APP_NAME"
    systemctl status "$APP_NAME" --no-pager -l | head -n 12
    echo "\$ curl -sk -o /dev/null -w '%{http_code}\\n' https://localhost/health"
    curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
    echo "\$ sudo tail -n 3 /var/log/nginx/${APP_NAME}.error.log"
    sudo tail -n 3 "/var/log/nginx/${APP_NAME}.error.log" 2>/dev/null
    echo "\$ sudo ss -tlnp | grep 3000   # nothing listening on 3000"
    sudo ss -tlnp | grep ':3000' || echo "(no listener on 127.0.0.1:3000)"
    echo "\$ sudo journalctl -u $APP_NAME -n 5 --no-pager"
    sudo journalctl -u "$APP_NAME" -n 5 --no-pager
    echo
    echo "Root cause: nginx got 'connection refused' from 127.0.0.1:3000 because"
    echo "the systemd unit $APP_NAME.service was stopped."
    ;;
  fix:1)
    require_root
    hr "FIX 1: starting $APP_NAME and re-testing"
    systemctl start "$APP_NAME"
    sleep 1
    systemctl is-active "$APP_NAME"
    curl -sk -o /dev/null -w 'https://localhost/health -> %{http_code}\n' https://localhost/health
    ;;

  # ---------------------------------------------------------------- 2. port blocked
  break:2)
    require_root
    hr "BREAK 2: ufw deny 80/tcp"
    ufw deny 80/tcp comment 'troubleshooting lab'
    ufw status | grep -E '80|22|443'
    echo "Expect: plain HTTP now times out, but HTTPS still works (443 is untouched)."
    ;;
  diagnose:2)
    hr "DIAGNOSE 2: HTTP blocked by firewall"
    echo "\$ curl -sS --max-time 5 -o /dev/null -w '%{http_code}\\n' http://localhost/health"
    curl -sS --max-time 5 -o /dev/null -w '%{http_code}\n' http://localhost/health || echo "curl exit=$? (28 = timeout)"
    echo "\$ curl -sk -o /dev/null -w '%{http_code}\\n' https://localhost/health   # HTTPS still fine"
    curl -sk -o /dev/null -w '%{http_code}\n' https://localhost/health
    echo "\$ sudo ss -tlnp | grep ':80 '   # nginx IS listening -> not an nginx problem"
    sudo ss -tlnp | grep ':80 ' || true
    echo "\$ sudo ufw status numbered"
    sudo ufw status numbered
    echo
    echo "Root cause: nginx listens on :80 and the app is healthy, but ufw has an"
    echo "explicit DENY rule for 80/tcp which overrides the earlier ALLOW."
    ;;
  fix:2)
    require_root
    hr "FIX 2: remove the deny rule and re-test"
    ufw --force delete deny 80/tcp >/dev/null
    ufw status | grep -E '80|22|443'
    curl -sS -o /dev/null -w 'http://localhost/health -> %{http_code}\n' http://localhost/health
    ;;

  # ---------------------------------------------------------------- 3. wrong port
  break:3)
    require_root
    hr "BREAK 3: APP_PORT changed to 3001 in $ETC_ENV"
    cp -a "$ETC_ENV" "${ETC_ENV}.bak"
    sed -i 's/^APP_PORT=.*/APP_PORT=3001/' "$ETC_ENV"
    systemctl restart "$APP_NAME"
    sleep 1
    echo "Expect: 502 from nginx; the app is up but on the wrong port."
    ;;
  diagnose:3)
    hr "DIAGNOSE 3: port mismatch between nginx upstream and app.env"
    echo "\$ systemctl is-active $APP_NAME   # the service looks healthy..."
    systemctl is-active "$APP_NAME"
    echo "\$ sudo ss -tlnp | grep -E ':300[01]'   # ...but it listens on 3001"
    sudo ss -tlnp | grep -E ':300[01]' || true
    echo "\$ grep APP_PORT $ETC_ENV"
    grep APP_PORT "$ETC_ENV" 2>/dev/null || sudo grep APP_PORT "$ETC_ENV"
    echo "\$ grep -n 'server 127.0.0.1' /etc/nginx/sites-available/nginx-bhoomi.conf"
    grep -n 'server 127.0.0.1' "/etc/nginx/sites-available/nginx-bhoomi.conf"
    echo "\$ sudo tail -n 2 /var/log/nginx/${APP_NAME}.error.log"
    sudo tail -n 2 "/var/log/nginx/${APP_NAME}.error.log" 2>/dev/null
    echo
    echo "Root cause: nginx proxies to 127.0.0.1:3000, but the app was restarted"
    echo "with APP_PORT=3001, so the upstream connection was refused."
    ;;
  fix:3)
    require_root
    hr "FIX 3: restore app.env and restart"
    mv -f "${ETC_ENV}.bak" "$ETC_ENV"
    chown root:bhoomi "$ETC_ENV"; chmod 0640 "$ETC_ENV"
    systemctl restart "$APP_NAME"
    sleep 1
    grep APP_PORT "$ETC_ENV"
    sudo ss -tlnp | grep ':3000'
    curl -sk -o /dev/null -w 'https://localhost/health -> %{http_code}\n' https://localhost/health
    ;;

  # ---------------------------------------------------------------- 4. nginx stopped
  break:4)
    require_root
    hr "BREAK 4: stopping nginx"
    systemctl stop nginx
    echo "Expect: connection refused on 443/80 even though the app is healthy."
    ;;
  diagnose:4)
    hr "DIAGNOSE 4: nginx down"
    echo "\$ curl -sk --max-time 5 https://localhost/health"
    curl -sk --max-time 5 https://localhost/health || echo "curl exit=$? (7 = connection refused)"
    echo "\$ systemctl is-active nginx"
    systemctl is-active nginx || true
    echo "\$ sudo ss -tlnp | grep -E ':(80|443) '   # no listeners"
    sudo ss -tlnp | grep -E ':(80|443) ' || echo "(nothing listening on 80/443)"
    echo "\$ curl -sS http://127.0.0.1:3000/health   # app itself is still healthy"
    curl -sS --max-time 5 http://127.0.0.1:3000/health
    echo "\$ sudo journalctl -u nginx -n 5 --no-pager"
    sudo journalctl -u nginx -n 5 --no-pager
    echo
    echo "Root cause: nginx was stopped, so nothing is listening on 80/443."
    echo "The Node app is healthy on loopback - the fault is the proxy tier."
    ;;
  fix:4)
    require_root
    hr "FIX 4: start nginx, validate config first"
    nginx -t
    systemctl start nginx
    systemctl is-active nginx
    curl -sk -o /dev/null -w 'https://localhost/health -> %{http_code}\n' https://localhost/health
    ;;

  *) usage ;;
esac
