#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PUBLIC_KEY_FILE=""
OCTO_USER="octo"

usage() {
    echo "usage: $0 [--public-key PATH] [--user NAME]" >&2
    exit 64
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --public-key)
            [ "$#" -ge 2 ] || usage
            PUBLIC_KEY_FILE=$2
            shift 2
            ;;
        --user)
            [ "$#" -ge 2 ] || usage
            OCTO_USER=$2
            shift 2
            ;;
        *)
            usage
            ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "error: run as root" >&2
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "error: python3 is required" >&2
    exit 1
fi

if ! command -v rsyslogd >/dev/null 2>&1; then
    apt-get update
    apt-get install -y rsyslog
fi

if ! getent passwd "$OCTO_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$OCTO_USER"
fi
passwd -l "$OCTO_USER" >/dev/null 2>&1 || true

install -d -m 0755 -o root -g root /usr/octo
install -d -m 0700 -o root -g root /usr/octo/private
install -m 0700 -o root -g root \
    "$SCRIPT_DIR/usr/octo/private/ssh-sessions-report.py" \
    /usr/octo/private/ssh-sessions-report.py
install -m 0755 -o root -g root \
    "$SCRIPT_DIR/usr/octo/ssh-sessions-report" \
    /usr/octo/ssh-sessions-report

install -d -m 0755 -o root -g root /etc/rsyslog.d
install -m 0644 -o root -g root \
    "$SCRIPT_DIR/etc/rsyslog.d/60-ssh-sessions.conf" \
    /etc/rsyslog.d/60-ssh-sessions.conf

install -d -m 0755 -o root -g root /etc/ssh/sshd_config.d
install -m 0644 -o root -g root \
    "$SCRIPT_DIR/etc/ssh/sshd_config.d/60-ssh-sessions.conf" \
    /etc/ssh/sshd_config.d/60-ssh-sessions.conf

install -d -m 0755 -o root -g root /etc/logrotate.d
install -m 0644 -o root -g root \
    "$SCRIPT_DIR/etc/logrotate.d/ssh-sessions" \
    /etc/logrotate.d/ssh-sessions

install -m 0644 -o root -g root \
    "$SCRIPT_DIR/etc/systemd/system/ssh-sessions-boot.service" \
    /etc/systemd/system/ssh-sessions-boot.service

install -d -m 0700 -o root -g root /var/log/ssh-sessions
if [ ! -f /var/log/ssh-sessions/events.log ]; then
    install -m 0600 -o root -g root /dev/null /var/log/ssh-sessions/events.log
fi
chmod 0600 /var/log/ssh-sessions/events.log
chown root:root /var/log/ssh-sessions/events.log

cat > /etc/sudoers.d/octo-ssh-sessions <<SUDOERS
Defaults:$OCTO_USER !requiretty
$OCTO_USER ALL=(root) NOPASSWD: /usr/octo/ssh-sessions-report
SUDOERS
chmod 0440 /etc/sudoers.d/octo-ssh-sessions
chown root:root /etc/sudoers.d/octo-ssh-sessions
visudo -cf /etc/sudoers.d/octo-ssh-sessions >/dev/null

if [ -n "$PUBLIC_KEY_FILE" ]; then
    [ -f "$PUBLIC_KEY_FILE" ] || { echo "error: public key not found: $PUBLIC_KEY_FILE" >&2; exit 1; }
    KEY=$(cat "$PUBLIC_KEY_FILE")
    [ -n "$KEY" ] || { echo "error: empty public key" >&2; exit 1; }
    KEY_BODY=$(printf '%s\n' "$KEY" | awk '{print $2}')
    RESTRICTIONS='no-agent-forwarding,no-port-forwarding,no-X11-forwarding,no-pty'
    HOME_DIR=$(getent passwd "$OCTO_USER" | cut -d: -f6)
    install -d -m 0700 -o "$OCTO_USER" -g "$OCTO_USER" "$HOME_DIR/.ssh"
    AUTH_KEYS="$HOME_DIR/.ssh/authorized_keys"
    touch "$AUTH_KEYS"
    chown "$OCTO_USER:$OCTO_USER" "$AUTH_KEYS"
    chmod 0600 "$AUTH_KEYS"
    if [ -n "$KEY_BODY" ] && grep -Fq "$KEY_BODY" "$AUTH_KEYS"; then
        if grep -F "$KEY_BODY" "$AUTH_KEYS" | grep -Fvq 'no-pty'; then
            TMP_KEYS=$(mktemp)
            grep -Fv "$KEY_BODY" "$AUTH_KEYS" > "$TMP_KEYS" || true
            cat "$TMP_KEYS" > "$AUTH_KEYS"
            rm -f "$TMP_KEYS"
            printf '%s %s\n' "$RESTRICTIONS" "$KEY" >> "$AUTH_KEYS"
        fi
    elif [ -n "$KEY_BODY" ]; then
        printf '%s %s\n' "$RESTRICTIONS" "$KEY" >> "$AUTH_KEYS"
    fi
fi

sshd -t
systemctl restart rsyslog
if systemctl list-unit-files | grep -q '^ssh\.service'; then
    systemctl reload ssh
else
    systemctl reload sshd
fi
systemctl daemon-reload
systemctl enable ssh-sessions-boot.service >/dev/null

echo "installed"
echo "verify:"
echo "  sudo -n /usr/octo/ssh-sessions-report --json --changed-since \$(date --iso-8601=seconds)"
echo "  sudo -n /usr/octo/ssh-sessions-report --log /etc/shadow   # must fail with usage (exit 64)"
