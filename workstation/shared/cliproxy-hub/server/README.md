# cliproxy-hub Server

Runs a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) hub on one
machine, so every agent CLI on your tailnet shares one Claude and one Codex
login. The hub listens on `127.0.0.1:8317`, and `tailscale serve` publishes it
on the tailnet as `https://<this machine>.<tailnet>.ts.net:8317`. Clients are
set up by the [client module](../README.md).

```bash
./workstation/shared/cliproxy-hub/server/cliproxy-hub-server.sh               # set up or check the hub
./workstation/shared/cliproxy-hub/server/cliproxy-hub-server.sh --status      # survey, change nothing
./workstation/shared/cliproxy-hub/server/cliproxy-hub-server.sh --rotate-key  # new access key
./workstation/shared/cliproxy-hub/server/cliproxy-hub-server.sh -y            # take the defaults
```

It is standalone: no menu runs it and `workstation/setup.sh` doesn't ask about
it. Run it as your normal user; it asks for sudo for the system parts. macOS
and Linux (with systemd) only.

## What It Installs

| | macOS | Linux |
|---|---|---|
| Binary | Homebrew formula `cliproxyapi` | latest GitHub release, checksum checked against the release's `checksums.txt`, to `/usr/local/bin/cliproxyapi` |
| Service | LaunchDaemon `local.cliproxy-hub` in `/Library/LaunchDaemons` | systemd unit `cliproxy-hub.service` in `/etc/systemd/system` |
| Runs as | you, with `HOME` set | you, with `HOME` set |
| Command | `<brew prefix>/opt/cliproxyapi/bin/cliproxyapi -config ~/.cli-proxy-api/config.yaml` | `/usr/local/bin/cliproxyapi -config ~/.cli-proxy-api/config.yaml` |
| Restarts | KeepAlive, RunAtLoad, ThrottleInterval 10 | `Restart=always`, `RestartSec=10` |
| Log | `~/Library/Logs/cliproxyapi.log` | the journal |

Both run from `~/.cli-proxy-api` and start at boot, before anyone logs in.

On Linux, a re-run installs a newer release when there is one, says so, and
restarts the hub. On macOS, `brew upgrade cliproxyapi` updates it; restart the
hub afterwards (see below). `upd` does neither.

A service file that differs from what the script writes is rewritten, and the
hub restarts.

## Files

```
~/.cli-proxy-api/              700  the hub's folder and its auth dir
  config.yaml                  600  written only when absent
  secrets/                     700
    access-key                 600  the key clients send
    management-key             600  the management API's key
  codex-<account>.json         600  login tokens, written by the logins
  claude-<account>.json        600
```

When `config.yaml` is absent, the script generates the keys that are missing
(`sk-cliproxy-` and 43 random URL-safe characters) and writes:

```yaml
config-version: 8
server:
  host: "127.0.0.1"
  port: 8317
  trusted-proxies: ["127.0.0.1", "::1"]
management:
  allow-remote: true
  secret-key: "<the management key>"
access:
  api-keys: ["<the access key>"]
routing:
  strategy: "round-robin"
  session-affinity: true
  session-affinity-ttl: "1h"
  retry:
    request-retry: 3
    max-retry-interval: 30
oauth:
  auth-dir: "/home/you/.cli-proxy-api"
```

On first start the hub replaces the plaintext `secret-key` with its bcrypt
hash and saves the file. The plaintext stays in `secrets/management-key`.

After that the config is yours. Re-runs keep it, the keys and the logins; they
only set the folder modes back to 700 and the file modes to 600. To change the
port, edit `server.port` and run the script again: the health check and
`tailscale serve` follow the config.

## Access Key Rotation

`--rotate-key` generates a new access key, writes it to `secrets/access-key`,
makes it the only entry in `config.yaml`'s `access.api-keys`, and restarts the
hub. Every client then needs the new key. Without an `access.api-keys` in the
config it changes nothing and says so.

## Logins

The logins come last. Each one is offered only when the auth dir has no token
file for it yet (`codex-*.json`, `claude-*.json`):

| Login | With a browser | Over SSH, or Linux without a display |
|---|---|---|
| Codex | `cliproxyapi -config … -codex-login` | `-codex-device-login` (a code to type in on any device) |
| Claude | `cliproxyapi -config … -claude-login` | `-claude-login -no-browser`: open the printed URL. The callback goes to port 54545 on the hub, so forward it as the hub prints: `ssh -L 54545:127.0.0.1:54545 …` |

They run as you and write into the auth dir. The running hub picks a new token
up without a restart. Without a terminal, the script prints the commands
instead. Run a login command by hand any time to add another account.

## Tailscale

The script runs `sudo tailscale serve --bg --https=8317 http://127.0.0.1:8317`
unless `tailscale serve status` already shows it. Tailscale must be installed
and logged in: [`workstation/macos/tailscale.sh`](../../../macos/tailscale.sh)
on a Mac, `shared/linux/tailscale/tailscale-setup.sh` on Linux. Without it, the
hub stays local and the summary says how to finish. The tailnet needs HTTPS
certificates turned on (admin console, DNS).

The URL is printed at the end and in `--status`. It is never written anywhere.

## Handing the Key to Clients

On each client, run [`cliproxy-hub.sh`](../README.md) with the hub URL and a
copy of the access key. Send the key with Taildrop:

```bash
tailscale file cp ~/.cli-proxy-api/secrets/access-key <machine>:
```

On a Linux client, `tailscale file get ~/.config/cliproxy-hub/` receives it; a
Mac puts it in Downloads. `chmod 600` it either way. On the hub machine itself,
give `cliproxy-hub.sh` the key file `~/.cli-proxy-api/secrets/access-key`.

## Another Hub Already Installed

The plan phase looks for any other service that runs CLIProxyAPI: LaunchDaemons
and LaunchAgents (including `brew services`) on macOS, systemd units on Linux.
If it finds one, it lists it and stops: two hubs would fight over the port and
`~/.cli-proxy-api`. `--status` shows it as an `other-hub` row.

To take it over instead, run with its name, for example
`CLIPROXY_HUB_LABEL=com.example.cliproxyapi`. Its service file is compared
with the one this script writes and rewritten if it differs, which restarts
the hub. Its config and logins are kept.

## Status

`--status` shows one row each for the binary, `hub-dir`, `config`,
`access-key`, `management-key`, `service`, `tailscale-serve`, `health` (a
`GET /v1/models` on 127.0.0.1 with the access key) and `login-codex` /
`login-claude`, plus any `other-hub`.

## Restart and Logs

| | macOS | Linux |
|---|---|---|
| Restart | `sudo launchctl kickstart -k system/local.cliproxy-hub` | `sudo systemctl restart cliproxy-hub` |
| Log | `tail -f ~/Library/Logs/cliproxyapi.log` | `journalctl -u cliproxy-hub -f` |
| State | `launchctl print system/local.cliproxy-hub` | `systemctl status cliproxy-hub` |

## Uninstall

macOS:

```bash
sudo launchctl bootout system/local.cliproxy-hub
sudo rm /Library/LaunchDaemons/local.cliproxy-hub.plist
sudo tailscale serve --https=8317 off
brew uninstall cliproxyapi
```

Linux:

```bash
sudo systemctl disable --now cliproxy-hub
sudo rm /etc/systemd/system/cliproxy-hub.service
sudo systemctl daemon-reload
sudo tailscale serve --https=8317 off
sudo rm /usr/local/bin/cliproxyapi
```

Then `rm -rf ~/.cli-proxy-api` to delete the config, the keys and the logins.
Clients stop working once the hub is gone; `cliproxy-hub.sh --undo` on each
removes its settings.

## Answers Up Front

| Variable | Values |
|---|---|
| `CLIPROXY_HUB_LOGIN_CODEX` | `yes` / `no`: log the hub into Codex at the end |
| `CLIPROXY_HUB_LOGIN_CLAUDE` | `yes` / `no`: log the hub into Claude at the end |
| `CLIPROXY_HUB_LABEL` | macOS LaunchDaemon label (default `local.cliproxy-hub`) |
| `CLIPROXY_HUB_UNIT` | Linux systemd unit name (default `cliproxy-hub`) |
| `CLIPROXY_HUB_SYSROOT` | tests only: a prefix for every system path |
