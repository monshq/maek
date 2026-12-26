#!/bin/sh
# Installs or updates Maek from the directory this script is in. Run as root on the server.
# It never touches project files, secrets or Caddy's own config.
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
cd "$(dirname "$0")"
for tool in podman caddy curl tar logrotate; do
    command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done

install -d -m 0755 /etc/sysusers.d /etc/tmpfiles.d
install -m 0755 maek /usr/local/bin/maek
install -m 0644 maek.sysusers.conf /etc/sysusers.d/maek.conf
install -m 0644 maek.tmpfiles.conf /etc/tmpfiles.d/maek.conf
# Yours to edit, so an update keeps it.
[ -e /etc/logrotate.d/maek ] || install -m 0644 maek.logrotate.conf /etc/logrotate.d/maek
install -m 0644 systemd/maek-webhook.service systemd/maek-work.path systemd/maek-work.service /etc/systemd/system/
systemd-sysusers /etc/sysusers.d/maek.conf
systemd-tmpfiles --create /etc/tmpfiles.d/maek.conf

install -d -m 0755 /etc/maek /etc/maek/projects /srv/projects /etc/caddy/maek /etc/caddy/sites /var/log/projects
install -d -m 0700 /etc/maek/secrets
systemctl daemon-reload
systemctl enable --quiet --now maek-work.path
systemctl enable --quiet maek-webhook.service
systemctl restart maek-webhook.service

for dir in maek sites; do
    grep -qs "^import /etc/caddy/$dir/\*\.caddy" /etc/caddy/Caddyfile ||
        echo "add this line near the top of /etc/caddy/Caddyfile, maek before sites: import /etc/caddy/$dir/*.caddy"
done
echo "maek is installed"
