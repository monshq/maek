#!/bin/sh
# Installs Maek on a throwaway Ubuntu machine and deploys real images there.
# Needs dist/linux-arm64 or dist/linux-x64 for this computer (scripts/build.sh).
set -eu
cd "$(dirname "$0")/../.."
case "$(podman info --format '{{.Host.Arch}}')" in arm64) dist=dist/linux-arm64 ;; *) dist=dist/linux-x64 ;; esac
[ -x "$dist/maek" ] || { echo "run scripts/build.sh first" >&2; exit 1; }

box=maek-e2e-machine registry=maek-e2e-registry net=maek-e2e
cleanup() { podman rm -f -t 1 "$box" "$registry" >/dev/null 2>&1 || :; podman network rm "$net" >/dev/null 2>&1 || :; }
cleanup
[ -n "${KEEP:-}" ] || trap cleanup EXIT

fails=0
check() { # check NAME EXPECTED ACTUAL: ACTUAL must contain EXPECTED
    case "$3" in *"$2"*) echo "ok    $1" ;; *) echo "FAIL  $1"; echo "      wanted: $2"; echo "      got:    $3"; fails=$((fails + 1)) ;; esac
}
# Nothing after a failed `need` could mean anything, so it ends the run.
need() { check "$@"; [ "$fails" = 0 ] || exit 1; }
on() { podman exec "$box" sh -c "$1" 2>&1 || :; }
page() { on "curl -s -m 5 -H 'Host: blog.test' http://127.0.0.1/"; }

podman build -q -t maek-e2e test/e2e >/dev/null
podman network create "$net" >/dev/null
podman run -d --name "$registry" --network "$net" -p 127.0.0.1:5055:5000 docker.io/library/registry:2 >/dev/null
podman run -d --name "$box" --network "$net" --privileged --systemd=always maek-e2e >/dev/null
for v in v1 v2 broken; do podman build -q --build-arg VERSION=$v -t localhost:5055/blog:$v test/e2e/app >/dev/null; done
publish() { podman tag localhost:5055/blog:$1 localhost:5055/blog:latest; podman push -q --tls-verify=false localhost:5055/blog:latest >/dev/null; }
publish v1

for _ in $(seq 30); do case "$(on 'systemctl is-system-running')" in running|degraded) break ;; esac; sleep 1; done
podman cp "$dist" "$box:/root/maek"
on "printf '{\n auto_https off\n}\nimport /etc/caddy/maek/*.caddy\nimport /etc/caddy/sites/*.caddy\nother.test:80 {\n respond \"still here\"\n}\n' > /etc/caddy/Caddyfile; systemctl restart caddy"
need "install" "maek is installed" "$(on /root/maek/install.sh)"
check "installing again is safe" "maek is installed" "$(on /root/maek/install.sh)"
podman cp examples "$box:/root/examples"
on "cp /root/examples/*.yaml /etc/maek/projects/; umask 077; : > /etc/maek/secrets/phoenix.env; : > /etc/maek/secrets/blood-browser.env"
check "the examples are valid" "4 project files are valid" "$(on 'maek validate')"
on "rm /etc/maek/projects/*.yaml"

on "cat > /etc/maek/projects/blog.yaml <<Y
image: $registry:5000/blog:latest
port: 4000
hosts: ['blog.test:80']
env: {MODE: 'quiet mode'}
env_file: /etc/maek/secrets/blog.env
data: /data
memory: 128M
health_path: /
health_timeout: 20
Y
printf 'SECRET=s3cret\n' > /etc/maek/secrets/blog.env; chmod 644 /etc/maek/secrets/blog.env"
check "a readable secret is refused" "readable by every user" "$(on 'maek deploy blog')"
on "chmod 600 /etc/maek/secrets/blog.env"

on "systemd-run --quiet --unit=squatter caddy file-server --root /etc/maek/projects --listen 127.0.0.1:4000"; sleep 1
check "a port in use is refused" "port 4000 is already in use" "$(on 'maek deploy blog')"
on "systemctl stop squatter"
need "first deploy" "is live" "$(on 'maek deploy blog')"
first=$(page)
need "the page is served through Caddy" "v1|50% off & \"more\"|quiet mode|s3cret|" "$first"
check "current links to the live release" "v1" "$(on 'cat /srv/projects/blog/current/rootfs/srv/app/version')"
check "the release is read-only" "release_writable=no" "$first"
check "a \$ in the command is kept" 'arg=$HOME' "$first"
check "runs as the project's user" "|uid=$(on 'id -u maek-blog')|" "$first"
check "other sites keep working" "still here" "$(on "curl -s -H 'Host: other.test' http://127.0.0.1/")"
check "status" "running" "$(on 'maek status')"
check "deploying the same build changes nothing" "nothing to do" "$(on 'maek deploy blog')"

check "exec runs in the image as the project's user" "$(on 'id -u maek-blog')|v1|quiet mode|s3cret|4000|\$HOME" "$(on 'maek exec blog sh -c '\''echo "$(id -u)|$(cat version)|$MODE|$SECRET|$PORT|$1"'\'' sh "\$HOME"')"
check "exec keeps the exit code" "exit=7" "$(on 'maek exec blog sh -c "exit 7"; echo "exit=$?"')"
check "exec reads its input" "typed" "$(on 'echo typed | maek exec blog cat')"
check "exec has a terminal when there is one" "/dev/" "$(podman exec -t "$box" maek exec blog tty)"
publish v2
on "(while [ ! -e /tmp/stop ]; do curl -s -f -m 5 -H 'Host: blog.test' http://127.0.0.1/ | grep -q '^v[12]|' && echo ok || echo bad; sleep 0.02; done > /tmp/hits) >/dev/null 2>&1 &"
token=0123456789abcdef
check "without a token the webhook is open" "unknown_service" "$(on "curl -s -m 5 -X POST -H 'Content-Type: application/json' -d '{\"service\":\"nope\"}' http://127.0.0.1:8099/webhook/deploy")"
on "umask 077; echo MAEK_WEBHOOK_TOKEN=$token > /etc/maek/webhook.env; systemctl restart maek-webhook"
hook() { on "curl -s -m 5 -X POST -H 'Content-Type: application/json' -H 'X-Webhook-Token: $1' -d '{\"service\":\"$2\"}' http://127.0.0.1:8099/webhook/deploy"; }
check "a webhook with a wrong token is refused" "unauthorized" "$(hook nope blog)"
check "a webhook for an unknown project is refused" "unknown_service" "$(hook "$token" nope)"
check "a webhook is queued" '"status":"queued"' "$(hook "$token" blog)"
for _ in $(seq 40); do case "$(page)" in v2*) break ;; esac; sleep 0.5; done
check "the webhook deployed v2" "v2|" "$(page)"
sleep 2; on "touch /tmp/stop"; sleep 0.3
check "no request failed during the switch" "bad=0" "$(on 'echo "bad=$(grep -c bad /tmp/hits) of $(wc -l < /tmp/hits)"')"
echo "      $(on 'echo "$(wc -l < /tmp/hits) requests during the deploy"')"
check "only one copy is left" "1" "$(on "systemctl list-units --state=running --no-legend 'maek-blog@*' | wc -l")"

on "printf 'type: static\nimage: $registry:5000/blog:latest\nroot: /srv/app\nhosts: [\"site.test:80\"]\n' > /etc/maek/projects/site.yaml
printf 'image: $registry:5000/blog:latest\nport: 4100\ndata: /data\nstrategy: restart\nhealth_path: /\n' > /etc/maek/projects/solo.yaml"
check "a static site is deployed" "is live" "$(on 'maek deploy site')"
check "and served from the image" "v2" "$(on "curl -s -H 'Host: site.test' http://127.0.0.1/version")"
check "a project without hosts is deployed" "is live" "$(on 'maek deploy solo')"
on "printf 'solo.test:80 {\n handle /private { \n  respond 404\n }\n handle {\n  import maek_solo\n }\n}\n' >> /etc/caddy/Caddyfile; systemctl reload caddy"
check "its snippet works in a site of your own" "v2|" "$(on "curl -s -H 'Host: solo.test' http://127.0.0.1/")"
on "echo 'env: {MODE: second}' >> /etc/maek/projects/solo.yaml"
check "the restart strategy stops the old copy first" "stopping the old release" "$(on 'maek deploy solo')"
check "and the new settings apply" "|second|" "$(on "curl -s -H 'Host: solo.test' http://127.0.0.1/")"
check "overlapping ports are refused" "overlap" "$(on "sed 's/4100/4101/' /etc/maek/projects/solo.yaml > /etc/maek/projects/twin.yaml; maek validate; rm /etc/maek/projects/twin.yaml")"

publish broken
broken=$(on 'maek deploy blog; echo "exit=$?"')
check "a broken build fails" "keeping the old one" "$broken"
check "with an exit code" "exit=1" "$broken"
check "and shows its log" "cannot start: broken build" "$broken"
check "v2 still serves" "v2|" "$(page)"
check "and current still links to it" "v2" "$(on 'cat /srv/projects/blog/current/rootfs/srv/app/version')"

unit=/etc/systemd/system/maek-blog@.service site=/etc/caddy/sites/blog.caddy
on "sed -i 's/^MemoryMax=.*/MemoryMax=200M/; s/^\(Wants\|After\)=.*/& storage.service/' $unit
printf '[Unit]\nBefore=nothing.target\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/bin/sleep 2\n' > /etc/systemd/system/storage.service
sed -i 's/^\timport.*/&\n\theader X-Mine yes/' $site"
publish v2
need "a deploy with edited files works" "is live" "$(on 'maek deploy blog')"
check "the edited unit is used" "200M" "$(on 'maek status blog | grep memory')"
check "the edited site is used" "X-Mine: yes" "$(on "curl -si -H 'Host: blog.test' http://127.0.0.1/")"
on "sed -i 's/128M/96M/' /etc/maek/projects/blog.yaml"
check "a setting that can't apply is reported" "changed, but $unit is yours" "$(on 'maek deploy blog; maek status blog')"
check "a broken unit doesn't stop the old copy" "keeping the old one" "$(on "cp -p $unit /root/unit; sed -i 's/^User=.*/User=nobody-here/' $unit; maek deploy blog; cp -p /root/unit $unit")"
check "v2 serves on" "v2|" "$(page)"

podman stop -t 1 "$registry" >/dev/null
check "rollback works without the registry" "is live" "$(on 'maek rollback blog')"
check "v1 serves again" "v1|" "$(page)"
check "current follows a rollback" "v1" "$(on 'cat /srv/projects/blog/current/rootfs/srv/app/version')"
check "a webhook after a rollback is accepted" '"status":"queued"' "$(hook "$token" blog)"
sleep 1
check "but skipped, because the project is pinned" "skipped, a person rolled it back" "$(on 'maek logs')"
check "maek logs shows the webhook too" "webhook: queued blog" "$(on 'maek logs')"
check "and can follow" "webhook: queued blog" "$(on 'timeout 2 maek logs -f')"
report=$(on 'maek status blog')
check "status shows the pin" "pinned" "$report"
for file in /etc/maek/projects/blog.yaml /etc/maek/secrets/blog.env /etc/systemd/system/maek-blog@.service /10-maek.conf /etc/caddy/maek/blog.caddy /etc/caddy/sites/blog.caddy /srv/projects/blog/data /var/log/projects/blog/app.log; do
    check "status lists $file" "$file" "$report"
done
check "status finds nothing missing" "missing=0" "missing=$(on 'maek status | grep -c missing')"
check "status has no colors in a pipe" "colors=0" "colors=$(on "maek status | grep -c '\[32m'")"
check "status has colors in a terminal" "[32mrunning" "$(podman exec -t -e TERM=xterm "$box" maek status)"
[ -z "${REPORT:-}" ] || podman exec -t -e TERM=xterm "$box" maek status > "$REPORT"
check "data survives deploys" "v1 v2 v2 v1" "$(on "tr '\n' ' ' < /srv/projects/blog/data/starts")"
check "releases lists the failure" "FAILED" "$(on 'maek releases blog')"

on "maek stop blog"
check "stopped" "stopped" "$(on 'maek status')"
on "maek start blog"; sleep 1
check "started" "v1|" "$(page)"

podman restart -t 5 "$box" >/dev/null
for _ in $(seq 40); do case "$(page)" in v1*) break ;; esac; sleep 0.5; done
check "after a reboot it runs without Maek or the registry" "v1|" "$(page)"
check "after the service it waits for" "in order" "$(on '
a=$(systemctl show -P ActiveEnterTimestampMonotonic storage.service)
slot=$(systemctl list-units --no-legend --plain "maek-blog@*" | cut -d" " -f1)
b=$(systemctl show -P ExecMainStartTimestampMonotonic "$slot")
[ "$a" -gt 0 ] && [ "$b" -ge "$a" ] && echo "in order" || echo "storage=$a blog=$b"')"
check "reset-config writes the unit again" "MemoryMax=96M" "$(on "maek reset-config blog; cat $unit")"
check "and keeps the old one" "MemoryMax=200M" "$(on "cat $unit.before-*")"
check "and the old site" "X-Mine" "$(on "cat $site.before-*")"
check "and Caddy uses the new one" "mine=0" "mine=$(on "curl -si -H 'Host: blog.test' http://127.0.0.1/ | grep -c X-Mine")"
check "the program's output is in its log" "starting v1" "$(on 'cat /var/log/projects/blog/app.log')"
check "any user can read it" "tick v1" "$(on 'setpriv --reuid=nobody --regid=nogroup --clear-groups maek logs blog')"
check "maek logs shows it" "tick v1" "$(on 'maek logs blog')"
check "the program can't change its log" "root:root" "$(on 'stat -c %U:%G /var/log/projects/blog/app.log')"
check "logrotate accepts its config" "exit=0" "$(on 'logrotate -f /etc/logrotate.d/maek; echo "exit=$?"')"
check "the old log is kept" "starting v1" "$(on 'zcat /var/log/projects/blog/app.log.1.gz')"
sleep 3
check "any user can read the rotated log" "starting v1" "$(on 'setpriv --reuid=nobody --regid=nogroup --clear-groups zcat /var/log/projects/blog/app.log.1.gz')"
check "the running program keeps writing after rotation" "tick v1" "$(on 'cat /var/log/projects/blog/app.log')"
check "to an emptied file" "starts=0" "starts=$(on 'grep -c starting /var/log/projects/blog/app.log')"
on "echo '# mine' >> /etc/logrotate.d/maek; /root/maek/install.sh >/dev/null"
check "an update keeps your logrotate config" "# mine" "$(on 'cat /etc/logrotate.d/maek')"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
