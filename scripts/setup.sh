#!/usr/bin/env bash
# =============================================================================
# setup.sh - reproduce the Bhoomi Web server setup on a fresh Ubuntu VM
# -----------------------------------------------------------------------------
# What it does (all steps are idempotent - safe to re-run):
#   1. Installs packages: nginx, openssh-server, ufw, curl, openssl, rsync, nodejs/npm
#   2. Creates the unprivileged service account `bhoomi` (nologin shell)
#   3. Creates the directory layout with least-privilege permissions
#   4. Copies the app to /opt/bhoomi-web and installs production npm deps
#   5. Writes /etc/bhoomi-web/app.env (0640 root:bhoomi) if it does not exist
#   6. Installs + enables the systemd unit bhoomi-web.service
#   7. Generates a self-signed TLS cert and enables the nginx reverse proxy
#   8. Hardens SSH (key-only login) - refuses to do so if no key is installed
#   9. Configures ufw: default deny incoming, allow 22/80/443 only
#  10. Verifies the deployment with curl against the app and nginx
#
# Usage:
#   sudo ./scripts/setup.sh                 # full setup
#   sudo ./scripts/setup.sh --skip-ssh      # leave sshd untouched
#   sudo ./scripts/setup.sh --skip-firewall # leave ufw untouched
#   sudo ./scripts/setup.sh --src-dir /path/to/repo
#
# Requirements: Ubuntu 22.04/24.04/26.04 (Debian-like), root, internet access.
# =============================================================================
set -Eeuo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
readonly APP_NAME="bhoomi-web"
readonly SERVICE_USER="bhoomi"
readonly SERVICE_GROUP="bhoomi"
readonly OPT_DIR="/opt/${APP_NAME}"
readonly ETC_DIR="/etc/${APP_NAME}"
readonly LOG_DIR="/var/log/${APP_NAME}"
readonly SSL_DIR="/etc/ssl/${APP_NAME}"
readonly BUILD_DIR="/var/cache/${APP_NAME}/build"
readonly LOG_FILE="/var/log/${APP_NAME}-setup.log"

SKIP_SSH=0
SKIP_FIREWALL=0
SRC_DIR="$REPO_DIR"

# --- Argument parsing --------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-ssh)      SKIP_SSH=1; shift ;;
    --skip-firewall) SKIP_FIREWALL=1; shift ;;
    --src-dir)       SRC_DIR="${2:?--src-dir needs a path}"; shift 2 ;;
    -h|--help)       sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "setup.sh: unknown option '$1' (try --help)" >&2; exit 64 ;;
  esac
done

# --- Logging / error handling ------------------------------------------------
log()  { printf '[setup %s] %s\n' "$(date -u +'%H:%M:%SZ')" "$*" | tee -a "$LOG_FILE" 2>/dev/null || printf '[setup] %s\n' "$*"; }
warn() { printf '[setup %s] WARN: %s\n' "$(date -u +'%H:%M:%SZ')" "$*" >&2; }
die()  { printf '[setup %s] ERROR: %s\n' "$(date -u +'%H:%M:%SZ')" "$*" >&2; exit 1; }

step() { log "==> $*"; }

on_err() {
  local rc=$? line=$1
  printf '[setup] FAILED at line %s (exit %s). See %s for the log.\n' "$line" "$rc" "$LOG_FILE" >&2
  exit "$rc"
}
trap 'on_err $LINENO' ERR

# --- Pre-flight checks -------------------------------------------------------
[[ $EUID -eq 0 ]] || die "must run as root: sudo $0"
command -v apt-get >/dev/null || die "apt-get not found - this script targets Ubuntu/Debian"
[[ -d "$SRC_DIR/app" && -d "$SRC_DIR/deploy" ]] || die "source repo not found at $SRC_DIR (use --src-dir)"
mkdir -p "$(dirname "$LOG_FILE")"
: >"$LOG_FILE"
log "starting setup from $SRC_DIR"
log "host: $(hostname) | kernel: $(uname -r) | os: $(. /etc/os-release; echo "$PRETTY_NAME")"

# --- 1. Packages -------------------------------------------------------------
step "Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  nginx openssh-server ufw curl openssl rsync ca-certificates \
  jq iproute2 dnsutils iputils-ping nodejs npm >/dev/null
log "installed: nginx $(nginx -v 2>&1 | awk -F/ '{print $2}'), $(ssh -V 2>&1 | awk -F'[_,]' '{print $1}'), node $(node -v), npm $(npm -v)"

# --- 2. Service account ------------------------------------------------------
step "Creating service account $SERVICE_USER"
if id "$SERVICE_USER" >/dev/null 2>&1; then
  log "user $SERVICE_USER already exists (uid $(id -u "$SERVICE_USER"))"
else
  useradd --system --create-home --home-dir "/var/lib/${APP_NAME}" \
          --shell /usr/sbin/nologin --comment "Bhoomi Web service account" "$SERVICE_USER"
  log "created system user $SERVICE_USER (uid $(id -u "$SERVICE_USER"), shell $(getent passwd "$SERVICE_USER" | cut -d: -f7))"
fi
getent group "$SERVICE_GROUP" >/dev/null || groupadd --system "$SERVICE_GROUP"

# --- 3. Directory layout + permissions ---------------------------------------
step "Creating directory layout"
install -d -m 0755 -o root    -g root          "$OPT_DIR"
install -d -m 0755 -o root    -g "$SERVICE_GROUP" "$OPT_DIR/app"
install -d -m 0755 -o root    -g root          "$OPT_DIR/scripts"
install -d -m 0750 -o root    -g "$SERVICE_GROUP" "$ETC_DIR"
install -d -m 0750 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "$LOG_DIR"
install -d -m 0700 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "/var/lib/${APP_NAME}"
install -d -m 0755 -o root    -g root          "$SSL_DIR"
log "dirs: $OPT_DIR (0755 root:root), $ETC_DIR (0750 root:$SERVICE_GROUP), $LOG_DIR (0750 $SERVICE_USER:$SERVICE_GROUP)"

# --- 4. Application code -----------------------------------------------------
step "Deploying application to $OPT_DIR"
# Build in a writable staging dir owned by the service user, then install the
# result as root-owned read-only files. This way npm never needs write access
# to /opt/bhoomi-web (which the service must not be able to modify).
install -d -m 0750 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "$BUILD_DIR"
rsync -a --delete --exclude node_modules --exclude '.git' "$SRC_DIR/app/" "$BUILD_DIR/"
chown -R "$SERVICE_USER:$SERVICE_GROUP" "$BUILD_DIR"

step "Installing production npm dependencies (as $SERVICE_USER)"
if runuser -u "$SERVICE_USER" -- env HOME="$BUILD_DIR" \
      npm install --prefix "$BUILD_DIR" --omit=dev --no-audit --no-fund >/dev/null 2>&1; then
  log "npm dependencies installed ($(du -sh "$BUILD_DIR/node_modules" | cut -f1) in node_modules)"
else
  die "npm install failed - run it manually to see the error"
fi

rsync -a --delete --exclude '.git' "$BUILD_DIR/" "$OPT_DIR/app/"
rsync -a --delete "$SRC_DIR/scripts/" "$OPT_DIR/scripts/"
chmod +x "$OPT_DIR/scripts/"*.sh
install -m 0644 -o root -g root "$SRC_DIR/README.md" "$OPT_DIR/README.md" 2>/dev/null || true
chown -R root:root "$OPT_DIR/app"
chmod -R a+rX,go-w "$OPT_DIR/app"
log "app files are root-owned and read-only for the service user"

# --- 5. Environment file -----------------------------------------------------
step "Writing configuration $ETC_DIR/app.env"
if [[ -f "$ETC_DIR/app.env" ]]; then
  log "kept existing $ETC_DIR/app.env (not overwritten)"
else
  install -m 0640 -o root -g "$SERVICE_GROUP" "$SRC_DIR/deploy/app.env.example" "$ETC_DIR/app.env"
  log "created $ETC_DIR/app.env from deploy/app.env.example (0640 root:$SERVICE_GROUP)"
fi
install -m 0644 -o root -g root "$SRC_DIR/deploy/app.env.example" "$ETC_DIR/app.env.example"

# --- 6. systemd unit ---------------------------------------------------------
step "Installing systemd unit ${APP_NAME}.service"
install -m 0644 -o root -g root "$SRC_DIR/deploy/${APP_NAME}.service" "/etc/systemd/system/${APP_NAME}.service"
systemctl daemon-reload
systemctl enable "${APP_NAME}.service" >/dev/null
systemctl restart "${APP_NAME}.service"
sleep 2
systemctl is-active --quiet "${APP_NAME}.service" \
  || { journalctl -u "${APP_NAME}.service" -n 30 --no-pager; die "${APP_NAME}.service failed to start"; }
log "service active: $(systemctl show -p ActiveState,MainPID,User --value "${APP_NAME}.service" | paste -sd' ')"

# --- 7. TLS certificate + nginx ---------------------------------------------
step "TLS certificate (self-signed) in $SSL_DIR"
if [[ -f "$SSL_DIR/bhoomi.crt" && -f "$SSL_DIR/bhoomi.key" ]]; then
  log "kept existing certificate $(openssl x509 -in "$SSL_DIR/bhoomi.crt" -noout -enddate)"
else
  openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
    -keyout "$SSL_DIR/bhoomi.key" -out "$SSL_DIR/bhoomi.crt" \
    -subj "/C=IN/ST=Karnataka/L=Bengaluru/O=Bhoomi Project/CN=$(hostname)" >/dev/null 2>&1
  chmod 0600 "$SSL_DIR/bhoomi.key"
  chmod 0644 "$SSL_DIR/bhoomi.crt"
  log "generated self-signed certificate (valid 365 days)"
fi

step "Configuring nginx reverse proxy"
# One canonical site filename, matching the manual runbook. Remove any older
# names first, otherwise nginx includes two copies of the same upstream block
# and fails with: duplicate upstream "bhoomi_app".
SITE_NAME="nginx-bhoomi.conf"
for stale in "bhoomi-web.conf" "nginx-${APP_NAME}.conf"; do
  [[ "$stale" == "$SITE_NAME" ]] && continue
  rm -f "/etc/nginx/sites-enabled/$stale" "/etc/nginx/sites-available/$stale"
  log "removed stale nginx site: $stale"
done
install -m 0644 -o root -g root "$SRC_DIR/deploy/nginx-bhoomi.conf" "/etc/nginx/sites-available/$SITE_NAME"
ln -sfn "/etc/nginx/sites-available/$SITE_NAME" "/etc/nginx/sites-enabled/$SITE_NAME"
rm -f /etc/nginx/sites-enabled/default
# Ubuntu's stock nginx.conf has `server_tokens off;` already in http{}; the copy
# inside our server{} is allowed and harmless.
nginx -t >/dev/null
systemctl enable nginx >/dev/null
systemctl restart nginx
log "nginx configured and reloaded ($(nginx -v 2>&1 | awk -F/ '{print "nginx/"$2}'))"

# --- 8. SSH hardening --------------------------------------------------------
if [[ "$SKIP_SSH" -eq 1 ]]; then
  log "skipping SSH hardening (--skip-ssh)"
else
  step "Hardening SSH"
  ADMIN_USER="${SUDO_USER:-sojo}"
  ADMIN_HOME="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
  AUTH_KEYS="$ADMIN_HOME/.ssh/authorized_keys"
  if [[ ! -s "$AUTH_KEYS" ]]; then
    warn "no authorized_keys for $ADMIN_USER at $AUTH_KEYS"
    warn "refusing to disable password login without a key (would lock you out)."
    warn "add a key with:  ssh-copy-id -i ~/.ssh/sojo-46.pub $ADMIN_USER@localhost"
    warn "then re-run:     sudo $0"
  else
    KEY_COUNT="$(grep -cE '^(ssh-(rsa|ed25519)|ecdsa-sha2-)' "$AUTH_KEYS" || true)"
    if [[ "$KEY_COUNT" -lt 1 ]]; then
      warn "no valid public key found in $AUTH_KEYS - not touching sshd"
    else
      # Keep the admin user in AllowUsers so we do not lock the only admin out.
      sed "s/^AllowUsers .*/AllowUsers ${ADMIN_USER}/" "$SRC_DIR/deploy/01-hardening.conf" \
        > "/etc/ssh/sshd_config.d/01-hardening.conf"
      chmod 0644 /etc/ssh/sshd_config.d/01-hardening.conf
      if sshd -t; then
        systemctl enable ssh >/dev/null 2>&1 || true
        systemctl reload-or-restart ssh
        log "sshd reloaded: $(sshd -T | grep -E '^(passwordauthentication|pubkeyauthentication|permitrootlogin) ' | paste -sd', ')"
      else
        rm -f /etc/ssh/sshd_config.d/01-hardening.conf
        die "sshd config test failed - rolled back the hardening drop-in"
      fi
    fi
  fi
fi

# --- 9. Firewall -------------------------------------------------------------
if [[ "$SKIP_FIREWALL" -eq 1 ]]; then
  log "skipping firewall (--skip-firewall)"
else
  step "Configuring ufw (default deny incoming; allow 22, 80, 443)"
  ufw --force reset >/dev/null
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  # IMPORTANT: allow SSH *before* enabling, so we never lock ourselves out.
  ufw limit 22/tcp comment 'SSH (rate-limited)' >/dev/null
  ufw allow 80/tcp  comment 'HTTP (redirects to HTTPS)' >/dev/null
  ufw allow 443/tcp comment 'HTTPS' >/dev/null
  ufw --force enable >/dev/null
  log "ufw enabled: $(ufw status | tr '\n' ' ' | sed 's/  */ /g')"
fi

# --- 9b. Cron schedule for the health check ---------------------------------
step "Installing cron entry for healthcheck.sh (every 5 minutes, as $SERVICE_USER)"
cat > /etc/cron.d/${APP_NAME}-healthcheck <<CRON
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Bhoomi health check: exit 1 = WARN, exit 2 = CRIT (see /var/log/${APP_NAME}/healthcheck.log)
*/5 * * * * ${SERVICE_USER} ${OPT_DIR}/scripts/healthcheck.sh --quiet >/dev/null 2>&1
CRON
chmod 0644 /etc/cron.d/${APP_NAME}-healthcheck
systemctl reload-or-restart cron >/dev/null 2>&1 || systemctl reload-or-restart crond >/dev/null 2>&1 || true
log "cron entry written to /etc/cron.d/${APP_NAME}-healthcheck"

# --- 10. Verification --------------------------------------------------------
step "Verifying the deployment"
APP_CODE="$(curl -fsS --max-time 5 "http://127.0.0.1:3000/health" -o /tmp/setup-health-app.json -w '%{http_code}' || echo 000)"
WEB_CODE="$(curl -fsS -k --max-time 5 "https://127.0.0.1/health" -o /tmp/setup-health-web.json -w '%{http_code}' || echo 000)"
HTTP_REDIRECT="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1/health" || echo 000)"
log "app  http://127.0.0.1:3000/health      -> HTTP $APP_CODE"
log "nginx https://127.0.0.1/health        -> HTTP $WEB_CODE"
log "nginx http://127.0.0.1/health         -> HTTP $HTTP_REDIRECT (expect 301)"
[[ "$APP_CODE" == "200" ]] || { journalctl -u "${APP_NAME}.service" -n 30 --no-pager; die "app is not answering on 3000"; }
[[ "$WEB_CODE" == "200" ]] || { tail -n 30 /var/log/nginx/bhoomi-web.error.log 2>/dev/null; die "nginx is not proxying to the app"; }

log "SETUP COMPLETE"
log "  app dir : $OPT_DIR          user: $SERVICE_USER (nologin), service: $APP_NAME.service"
log "  config  : $ETC_DIR/app.env  (0640 root:$SERVICE_GROUP)"
log "  logs    : $LOG_DIR/  journalctl -u $APP_NAME"
log "  check   : $OPT_DIR/scripts/healthcheck.sh"
log "  browse  : https://$(hostname -I | awk '{print $1}')/  (self-signed certificate)"
