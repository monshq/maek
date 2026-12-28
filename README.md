<img src="assets/icon.svg" alt="A drop of blood with the Korean syllable 맥" width="120">

# Maek

Maek (맥, "pulse") runs small projects on one machine. CI pushes an image to a registry; Maek unpacks it, runs it with systemd, and points Caddy at it. No container runs, and once a project is up, Maek itself doesn't need to.

- **systemd** starts, restarts, limits and isolates each program.
- **Caddy** handles HTTPS and hosts, and serves static sites.
- **Podman** only downloads and unpacks images.
- Postgres, Redis and the like run on the machine as usual. Maek doesn't manage them.

Maek is written in [Blood](https://github.com/anomalyco/blood), which is pre-alpha. [mise](https://mise.jdx.dev) installs the compiler: run `mise install`. Its version is pinned in `mise.toml`, `package.blood` and `deploy/build/Containerfile`; change them together.

## A project

One file, `/etc/maek/projects/<name>.yaml`:

```yaml
image: cr.example.com/blog:latest
port: 4000                # also uses 4001
hosts: [blog.example.com]
health_path: /healthz
memory: 256M
env:
  LOG_LEVEL: info
env_file: /etc/maek/secrets/blog.env
```

| Key | Default | Meaning |
|---|---|---|
| `image` | required | What to pull |
| `type` | `app` | `app`, or `static` for files that Caddy serves |
| `port` | none | The program listens on `port` or `port + 1`, whichever Maek tells it. Leave it out for a worker |
| `port_env` | `PORT` | The variable that tells the program its port |
| `hosts` | none | Hosts Caddy serves it on. Copied once into [your own files](#your-own-files) |
| `command` | the image's | A list: the program and its arguments |
| `env`, `env_file` | none | Variables. Put secrets in `env_file`, with mode `600` |
| `data` | none | Where the program expects its files. They live in `/srv/projects/<name>/data` |
| `memory` | none | A hard limit, such as `256M`. Copied once into [your own files](#your-own-files) |
| `strategy` | `blue_green` | `restart` never runs two copies, at the cost of a pause |
| `health_path` | none | Must answer with a status below 400. Without it, any answer will do |
| `health_timeout` | `60` | Seconds to become healthy |
| `root` | | For `static`: the directory in the image to serve |
| `keep` | `5` | Releases kept on disk |

More in [`examples/`](examples).

The program sees its image as `/`, read-only. It can write to `/tmp`, which is emptied when it stops, and to `data`. It runs as its own user, `maek-<name>`, and the image's `USER` is ignored. It shares the machine's network, so `localhost` is the machine, and it should listen on `127.0.0.1`.

## Commands

```sh
sudo maek validate
sudo maek status                     # what runs, and every config and log file behind it
sudo maek deploy blog
sudo maek deploy blog --image cr.example.com/blog:v12
sudo maek releases blog
sudo maek rollback blog              # the last release that worked
sudo maek rollback blog 8d4fdc7b53e9
sudo maek stop blog                  # webhooks leave it alone until `start` or `deploy`
sudo maek reset-config blog          # write its systemd and Caddy files again
maek logs blog -f
sudo maek logs                       # webhooks and the deploys they start
sudo maek exec blog bin/blog remote  # any command from the image, in the running release
```

A deploy starts the new release beside the old one, waits until it's healthy, moves Caddy to it, and stops the old one. If anything fails first, the old release keeps running and Maek prints the new one's last log lines. `/srv/projects/<name>/current` links to the live release; its files are in `current/rootfs`.

A release is an exact build, so a rollback never depends on what a tag means today, or on the registry.

A rollback also pins the project: webhooks skip it, so CI can't bring the bad release back. `maek deploy` gets the latest build and removes the pin.

`maek exec` starts a separate process with the program's files, user and variables. It has a `/tmp` of its own. It needs `/usr/bin/env` in the image.

After you edit a project file or its `env_file`, run `maek deploy` to apply it.

## Your own files

The first deploy writes two files that are yours from then on. Maek reads them but never changes them again:

| File | For example |
|---|---|
| `/etc/systemd/system/maek-<name>@.service` | Memory limit, sandboxing, what to start after |
| `/etc/caddy/sites/<name>.caddy`, if the project has `hosts` | Hosts, headers, extra routes |

What changes with a release is kept apart, and every deploy rewrites it: the command, port and variables in `maek-<name>@<slot>.service.d/10-maek.conf`, and the Caddy snippet `maek_<name>` in `/etc/caddy/maek/<name>.caddy`.

After you edit the unit, run `maek deploy <name>`. If the new copy doesn't start, the old one keeps running. After you edit the site, `systemctl reload caddy` is enough.

`memory` and `hosts` in the project file are only used to write these files. If you change them later, `maek deploy` and `maek status` tell you that your files don't match. Edit those, or run `maek reset-config <name>`, which writes both again and keeps the old ones as `<file>.before-<time>`. A rollback brings back a release, not your edits.

A program that needs another service at boot, such as local storage, goes in the unit:

```ini
Wants=network-online.target storage.service
After=network-online.target postgresql.service redis-server.service storage.service
```

`After` sets the order. `Wants` also starts the other service, even if it isn't enabled.

### Without `hosts`

Leave out `hosts` to write the site anywhere you like, such as in your Caddyfile, and import the snippet there:

```
blog.example.com {
    respond /private/* 404
    import maek_blog
}
```

### A service for other projects

A project moves between two ports, so other programs can't rely on either. Let Caddy give it one address that only this machine can reach, in `/etc/caddy/sites/<name>.caddy`:

```
http://127.0.0.1:9222 {
    bind 127.0.0.1
    import maek_<name>
}
```

[`examples/blood-browser.yaml`](examples/blood-browser.yaml) is a complete one.

## Logs

Everything a program prints goes to `/var/log/projects/<name>/app.log`. Lines are written as they are, so a program that wants timestamps adds its own. Every user on the machine can read it, so `maek logs <name>` needs no `sudo`, and programs should keep secrets out of their output.

`/etc/logrotate.d/maek` rotates these files daily and keeps 14. It's yours to edit; updating Maek doesn't replace it. A few lines can be lost at the moment of rotation, because the running program keeps the file open.

Starts, stops and crashes are in the journal: `journalctl -u 'maek-<name>@*'`. Webhooks and the deploys they start are there too: `maek logs`, without a name.

## Webhook

```sh
curl -fsS -X POST https://deploy.example.com/webhook/deploy \
  -H 'Content-Type: application/json' \
  -d '{"service":"blog"}'
```

It answers `202` once the deploy is queued, not when it's done; follow it with `sudo maek logs -f`. Asking for an unknown project does nothing, and the image always comes from the project file.

To require a token, put `MAEK_WEBHOOK_TOKEN=...` (16 characters or more) in `/etc/maek/webhook.env` with mode `600`, restart `maek-webhook`, and send it as `X-Webhook-Token`.

The part that listens has no privileges: it can only write a project's name to `/run/maek/queue`. systemd then starts `maek work` as root, which reads that name and nothing else.

## Install

The server needs systemd, Podman, Caddy, curl, tar and logrotate.

```sh
just build
scp -r dist/linux-x64 server:maek-install
ssh -t server 'sudo ./maek-install/install.sh && rm -r maek-install'
```

To update, do the same again.

Add these as the first lines of `/etc/caddy/Caddyfile`, after the global options block if there is one:

```
import /etc/caddy/maek/*.caddy
import /etc/caddy/sites/*.caddy
```

For a private registry: `sudo podman login --authfile /etc/maek/registry-auth.json cr.example.com`.

## Development

`just test` runs the unit tests against a simulated machine. `just e2e` installs Maek on a throwaway Ubuntu 24.04 with real systemd, Podman and Caddy, and deploys, breaks, rolls back and reboots it.

Git ignores `local/`. Keep what belongs to your own servers there: `just` also loads tasks from `local/justfile`.
