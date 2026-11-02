#!/bin/bash
# Runs a CLIProxyAPI hub on this machine: one Claude/Codex login shared by
# every agent CLI on the tailnet. Standalone only; no menu runs it.
#
# The hub listens on 127.0.0.1 and `tailscale serve` publishes it over HTTPS
# on the same port. It runs as you, from ~/.cli-proxy-api, as a system service
# so it is up at boot without a login: a LaunchDaemon on macOS (Homebrew's
# cliproxyapi), a systemd unit on Linux (the latest GitHub release).
#
# config.yaml and the keys in secrets/ are written only when config.yaml is
# absent; after that they are yours, and only --rotate-key changes the access
# key. Logins come last and are offered only for a provider with no token
# file in the auth dir yet.
#
# Stops in the plan phase when another CLIProxyAPI service is installed: two
# hubs would fight over the port and the folder. Set CLIPROXY_HUB_LABEL (or
# CLIPROXY_HUB_UNIT) to that service's name to adopt it instead.
#
# Must stay bash 3.2 compatible.

set -e

SERVER_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SERVER_HOME/../../../.." && pwd)"
if [ "$(uname -s)" = Darwin ]; then
    # shellcheck source=../../../macos/macos-lib.sh
    . "$REPO_ROOT/workstation/macos/macos-lib.sh"
else
    # shellcheck source=../../../linux/linux-lib.sh
    . "$REPO_ROOT/workstation/linux/linux-lib.sh"
fi

OS="$(uname -s)"
UPSTREAM="https://github.com/router-for-me/CLIProxyAPI"
DEFAULT_PORT=8317

HUB_DIR="$HOME/.cli-proxy-api"
HUB_CONFIG="$HUB_DIR/config.yaml"
SECRETS_DIR="$HUB_DIR/secrets"
ACCESS_KEY="$SECRETS_DIR/access-key"
MGMT_KEY="$SECRETS_DIR/management-key"

# Prefixes every system path, so tests can run the whole setup with stubs.
SYSROOT="${CLIPROXY_HUB_SYSROOT:-}"

if [ "$OS" = Darwin ]; then
    LABEL="${CLIPROXY_HUB_LABEL:-local.cliproxy-hub}"
    SVC_NAME="$LABEL"
    if [ -z "${HOMEBREW_PREFIX:-}" ]; then
        if [ "$(uname -m)" = arm64 ]; then HOMEBREW_PREFIX=/opt/homebrew; else HOMEBREW_PREFIX=/usr/local; fi
    fi
    HUB_BIN="$SYSROOT$HOMEBREW_PREFIX/opt/cliproxyapi/bin/cliproxyapi"
    SVC_FILE="$SYSROOT/Library/LaunchDaemons/$LABEL.plist"
    HUB_LOG="$HOME/Library/Logs/cliproxyapi.log"
else
    UNIT="${CLIPROXY_HUB_UNIT:-cliproxy-hub}"
    SVC_NAME="$UNIT"
    HUB_BIN="$SYSROOT/usr/local/bin/cliproxyapi"
    SVC_FILE="$SYSROOT/etc/systemd/system/$UNIT.service"
fi
case "$SVC_NAME" in
    ""|*[!A-Za-z0-9._-]*) die "the service name \"$SVC_NAME\" may only use letters, digits, . _ and -" ;;
esac

TAB="$(printf '\t')"
ROTATE=""
RESTART=""
LOADED_NOW=""

module_help() {
    cat <<EOF
Usage: $0 [-y] [--status] [--rotate-key]

Runs a CLIProxyAPI hub as a system service under your user, publishes it on
your tailnet with tailscale serve, and offers the Codex and Claude logins.

  --status      survey, change nothing
  --rotate-key  make a new access key, put it in secrets/access-key and
                config.yaml, and restart the hub; every client needs it again
  -y, --yes     take the default answer for every question

Answers can be given up front as environment variables:
  CLIPROXY_HUB_LOGIN_CODEX   yes | no   log the hub into Codex at the end
  CLIPROXY_HUB_LOGIN_CLAUDE  yes | no   log the hub into Claude at the end
  CLIPROXY_HUB_LABEL   macOS LaunchDaemon label (default local.cliproxy-hub)
  CLIPROXY_HUB_UNIT    Linux systemd unit name (default cliproxy-hub)
EOF
}

# shellcheck disable=SC2088  # a literal ~ is the point
tilde() {
    case "$1" in
        "$HOME") echo "~" ;;
        "$HOME"/*) echo "~/${1#"$HOME"/}" ;;
        *) echo "$1" ;;
    esac
}

# GNU stat first: BSD stat rejects -c, while GNU stat -f means something else
# and still succeeds.
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null; }

SUDO_PRIMED=""
need_sudo() {
    [ -n "$SUDO_PRIMED" ] && return 0
    sudo_keepalive
    SUDO_PRIMED=1
}

# cfg_get SECTION KEY: a scalar one level under SECTION, or the legacy
# top-level KEY (pre-v8 layout) when SECTION has none. Its output must never
# reach the terminal: mgmt_state reads secret-key with it.
cfg_get() {
    [ -r "$HUB_CONFIG" ] || return 0
    awk -v s="$1" -v k="$2" -v q="'" '
        function clean(v) {
            sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
            if (v ~ "^[\"" q "].*[\"" q "]$") v = substr(v, 2, length(v) - 2)
            return v
        }
        /^[^ \t#]/ {
            insec = ($0 ~ "^" s ":[ \t]*(#.*)?$"); ind = ""
            if ($0 ~ "^" k ":") { v = $0; sub("^" k ":[ \t]*", "", v); top = clean(v) }
            next
        }
        !insec || /^[ \t]*(#.*)?$/ { next }
        {
            match($0, /^[ \t]+/); cur = substr($0, 1, RLENGTH)
            if (ind == "") ind = cur
            if (cur == ind && substr($0, RLENGTH + 1) ~ "^" k ":") {
                v = substr($0, RLENGTH + 1); sub("^" k ":[ \t]*", "", v)
                nested = clean(v); found = 1
            }
        }
        END { if (found) print nested; else if (top != "") print top }
    ' "$HUB_CONFIG"
}

hub_port() {
    local p
    p="$(cfg_get server port)"
    case "$p" in ""|*[!0-9]*) p="$DEFAULT_PORT" ;; esac
    echo "$p"
}

# shellcheck disable=SC2088  # matching a literal ~
auth_dir() {
    local d
    d="$(cfg_get oauth auth-dir)"
    case "$d" in
        "") d="$HUB_DIR" ;;
        "~") d="$HOME" ;;
        "~/"*) d="$HOME/${d#"~/"}" ;;
    esac
    echo "${d%/}"
}

# off | hashed | plaintext. The hub replaces a plaintext secret-key with its
# bcrypt hash when it loads the file (upstream LoadConfigOptional), so a
# plaintext one only lasts until the first start.
mgmt_state() {
    local s
    s="$(cfg_get management secret-key)"
    [ -n "$s" ] || s="$(cfg_get remote-management secret-key)"
    case "$s" in
        "") echo off ;;
        "\$2a\$"*|"\$2b\$"*|"\$2y\$"*) echo hashed ;;
        *) echo plaintext ;;
    esac
}

# One line of URL-safe characters: the only shape written into YAML quotes and
# a curl header, and grep -F -f treats a blank line as a match-all pattern.
key_ok() {
    [ -s "$1" ] && [ -r "$1" ] && [ "$(grep -c '' "$1")" -eq 1 ] &&
        grep -qxE '[A-Za-z0-9._~+/=-]+' "$1"
}

key_in_config() { key_ok "$ACCESS_KEY" && grep -qF -f "$ACCESS_KEY" "$HUB_CONFIG" 2>/dev/null; }

# mktemp makes the file 0600, before any byte of the key is in it.
new_key() {
    local tmp
    tmp="$(mktemp "$1.XXXXXX")"
    { printf 'sk-cliproxy-'; LC_ALL=C tr -dc 'A-Za-z0-9_-' < /dev/urandom | head -c 43; } > "$tmp"
    mv "$tmp" "$1"
}

write_config() {
    local tmp
    tmp="$(mktemp "$HUB_CONFIG.XXXXXX")"
    # allow-remote: tailscale serve connects from 127.0.0.1, and trusted-proxies
    # makes the hub see the tailnet client's address instead, so management
    # over the tailnet counts as remote.
    cat > "$tmp" <<EOF
# Written by cliproxy-hub-server.sh. The hub swaps secret-key for its bcrypt
# hash on first start; the plaintext stays in secrets/management-key.
config-version: 8
server:
  host: "127.0.0.1"
  port: $DEFAULT_PORT
  trusted-proxies: ["127.0.0.1", "::1"]
management:
  allow-remote: true
  secret-key: "$(cat "$MGMT_KEY")"
access:
  api-keys: ["$(cat "$ACCESS_KEY")"]
routing:
  strategy: "round-robin"
  session-affinity: true
  session-affinity-ttl: "1h"
  retry:
    request-retry: 3
    max-retry-interval: 30
oauth:
  auth-dir: "$HUB_DIR"
EOF
    mv "$tmp" "$HUB_CONFIG"
}

# Replaces access.api-keys (flow or block list) with the one key in KEYFILE.
# awk reads the key from the file, so it never reaches argv.
set_api_key() {
    awk -v keyfile="$1" '
        BEGIN { if ((getline key < keyfile) <= 0) exit 2; close(keyfile) }
        /^[^ \t#]/ { insec = ($0 ~ /^access:[ \t]*(#.*)?$/); skipping = 0 }
        skipping {
            if ($0 ~ /^[ \t]*$/) { print; next }
            if (index($0, ind " ") == 1 || index($0, ind "\t") == 1 || index($0, ind "-") == 1) next
            skipping = 0
        }
        insec && !done && /^[ \t]+api-keys:/ {
            match($0, /^[ \t]+/); ind = substr($0, 1, RLENGTH)
            print ind "api-keys: [\"" key "\"]"
            done = 1; skipping = 1; next
        }
        { print }
        END { if (!done) exit 3 }
    ' "$HUB_CONFIG"
}

rotate_key() {
    local tmpkey tmpcfg rc=0
    tmpkey="$(mktemp "$ACCESS_KEY.XXXXXX")"
    new_key "$tmpkey"
    tmpcfg="$(mktemp "$HUB_CONFIG.XXXXXX")"
    set_api_key "$tmpkey" > "$tmpcfg" || rc=$?
    if [ "$rc" -ne 0 ] || ! grep -qF -f "$tmpkey" "$tmpcfg"; then
        rm -f "$tmpkey" "$tmpcfg"
        die "found no access.api-keys in $(tilde "$HUB_CONFIG"); nothing changed. Add one by hand, then run --rotate-key again"
    fi
    chmod "$(file_mode "$HUB_CONFIG")" "$tmpcfg"
    mv "$tmpcfg" "$HUB_CONFIG"
    mv "$tmpkey" "$ACCESS_KEY"
    log_ok "new access key in $(tilde "$ACCESS_KEY") and config.yaml"
    note "- The access key changed: every client needs the new $(tilde "$ACCESS_KEY") (see below), then cliproxy-hub.sh again there"
    RESTART=1
}

hub_plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>UserName</key>
	<string>$(id -un)</string>
	<key>GroupName</key>
	<string>$(id -gn)</string>
	<key>ProgramArguments</key>
	<array>
		<string>$HUB_BIN</string>
		<string>-config</string>
		<string>$HUB_CONFIG</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>HOME</key>
		<string>$HOME</string>
	</dict>
	<key>WorkingDirectory</key>
	<string>$HUB_DIR</string>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>StandardOutPath</key>
	<string>$HUB_LOG</string>
	<key>StandardErrorPath</key>
	<string>$HUB_LOG</string>
</dict>
</plist>
EOF
}

hub_unit() {
    cat <<EOF
[Unit]
Description=CLIProxyAPI hub (cliproxy-hub-server.sh)
After=network-online.target
Wants=network-online.target

[Service]
User=$(id -un)
Group=$(id -gn)
Environment=HOME=$HOME
WorkingDirectory=$HUB_DIR
ExecStart=$HUB_BIN -config $HUB_CONFIG
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

svc_def() { if [ "$OS" = Darwin ]; then hub_plist; else hub_unit; fi; }

svc_loaded() {
    if [ "$OS" = Darwin ]; then
        launchctl print "system/$LABEL" >/dev/null 2>&1
    else
        systemctl is-enabled --quiet "$UNIT" 2>/dev/null
    fi
}

svc_state() {
    if [ "$OS" = Darwin ]; then
        launchctl print "system/$LABEL" 2>/dev/null | sed -n "s/^${TAB}state = //p" | head -1
    else
        systemctl is-active "$UNIT" 2>/dev/null || true
    fi
}

svc_running() {
    case "$(svc_state)" in running|active) return 0 ;; *) return 1 ;; esac
}

# Prints "name <TAB> file <TAB> state" for each CLIProxyAPI service that isn't
# this script's.
other_hubs() {
    local f name state dom seen=""
    if [ "$OS" = Darwin ]; then
        for f in "$SYSROOT"/Library/LaunchDaemons/*.plist "$SYSROOT"/Library/LaunchAgents/*.plist \
                 "$HOME"/Library/LaunchAgents/*.plist; do
            grep -qE 'cliproxyapi|cli-proxy-api' "$f" 2>/dev/null || continue
            name="$(plutil -extract Label raw -o - "$f" 2>/dev/null)" || name="$(basename "$f" .plist)"
            [ "$name" = "$LABEL" ] && continue
            case "$f" in */Library/LaunchDaemons/*) dom=system ;; *) dom="gui/$(id -u)" ;; esac
            state="$(launchctl print "$dom/$name" 2>/dev/null | sed -n "s/^${TAB}state = //p" | head -1)"
            printf '%s\t%s\t%s\n' "$name" "$f" "${state:-not loaded}"
        done
    else
        for f in "$SYSROOT"/etc/systemd/system/*.service "$SYSROOT"/lib/systemd/system/*.service \
                 "$SYSROOT"/usr/lib/systemd/system/*.service "$HOME"/.config/systemd/user/*.service; do
            grep -qE '^ExecStart=.*(cliproxyapi|cli-proxy-api)' "$f" 2>/dev/null || continue
            name="$(basename "$f" .service)"
            [ "$name" = "$UNIT" ] && continue
            # /lib is often a link to /usr/lib.
            case " $seen " in *" $name "*) continue ;; esac
            seen="$seen $name"
            case "$f" in
                "$HOME"/*) state="$(systemctl --user is-active "$name" 2>/dev/null || true)" ;;
                *) state="$(systemctl is-active "$name" 2>/dev/null || true)" ;;
            esac
            printf '%s\t%s\t%s\n' "$name" "$f" "${state:-unknown}"
        done
    fi
}

# launchd tears a job down asynchronously; bootstrapping the label again too
# soon fails with "Input/output error".
wait_unloaded() {
    local i=0
    while launchctl print "system/$LABEL" >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
        sleep 0.5
        i=$((i + 1))
    done
}

install_service() {
    local tmp changed=""
    if ! svc_def | cmp -s - "$SVC_FILE" 2>/dev/null; then
        need_sudo
        tmp="$(mktemp "${TMPDIR:-/tmp}/cliproxy-hub.XXXXXX")"
        svc_def > "$tmp"
        sudo mkdir -p "$(dirname "$SVC_FILE")"
        sudo install -m 644 "$tmp" "$SVC_FILE"
        rm -f "$tmp"
        changed=1
        log_ok "wrote $SVC_FILE"
    fi
    if [ "$OS" = Darwin ]; then
        mkdir -p "$(dirname "$HUB_LOG")"
        if [ -n "$changed" ] && svc_loaded; then
            sudo launchctl bootout "system/$LABEL" 2>/dev/null || true
            wait_unloaded
        fi
        if ! svc_loaded; then
            need_sudo
            sudo launchctl enable "system/$LABEL"
            sudo launchctl bootstrap system "$SVC_FILE"
            LOADED_NOW=1
            log_ok "loaded system/$LABEL"
        else
            log_ok "system/$LABEL loaded ($(svc_state))"
        fi
    else
        [ -z "$changed" ] || sudo systemctl daemon-reload
        if ! svc_loaded; then
            need_sudo
            sudo systemctl enable --quiet "$UNIT"
        fi
        if ! svc_running; then
            need_sudo
            sudo systemctl start "$UNIT"
            LOADED_NOW=1
            log_ok "started $UNIT"
        elif [ -n "$changed" ]; then
            RESTART=1
        else
            log_ok "$UNIT running"
        fi
    fi
}

restart_hub() {
    need_sudo
    if [ "$OS" = Darwin ]; then
        sudo launchctl kickstart -k "system/$LABEL"
    else
        sudo systemctl restart "$UNIT"
    fi
    log_ok "restarted the hub"
}

# The first DNSName in `tailscale status --json` is Self's: Self comes before
# Peer.
ts_url() {
    local name
    name="$(tailscale status --json 2>/dev/null | sed -n 's/.*"DNSName": *"\([^"]*\)".*/\1/p' | head -1)"
    name="${name%.}"
    [ -n "$name" ] && echo "https://$name:$(hub_port)"
}

serve_json() {
    tailscale serve status --json 2>/dev/null || sudo -n tailscale serve status --json 2>/dev/null
}

# tr and grep, not jq: a fresh Linux server may have no jq.
serving() {
    local p
    p="$(hub_port)"
    printf '%s' "$1" | tr -d ' \t\r\n' |
        grep -qE "\"[^\"]*:$p\":\{\"Handlers\":\{(\"[^\"]*\":\{[^}]*\},)*\"/\":\{\"Proxy\":\"http://(127\.0\.0\.1|localhost):$p/?\""
}

ts_setup_hint() {
    if [ "$OS" = Darwin ]; then
        echo "workstation/macos/tailscale.sh"
    else
        echo "sudo shared/linux/tailscale/tailscale-setup.sh"
    fi
}

ensure_serve() {
    local p json
    p="$(hub_port)"
    if ! have tailscale; then
        log_warn "Tailscale is not installed; the hub is on 127.0.0.1:$p only"
        note "- Install Tailscale and log in ($(ts_setup_hint)), then run $(tilde "$SERVER_HOME")/cliproxy-hub-server.sh again to publish the hub on the tailnet"
        return 0
    fi
    if [ "$(ts_state)" != Running ]; then
        log_warn "Tailscale is not logged in; the hub is on 127.0.0.1:$p only"
        note "- Log Tailscale in (sudo tailscale up), then run $(tilde "$SERVER_HOME")/cliproxy-hub-server.sh again to publish the hub on the tailnet"
        return 0
    fi
    json="$(serve_json || true)"
    if serving "$json"; then
        log_ok "tailscale serve: https :$p -> 127.0.0.1:$p"
        return 0
    fi
    need_sudo
    if sudo tailscale serve --bg --https="$p" "http://127.0.0.1:$p"; then
        log_ok "tailscale serve: https :$p -> 127.0.0.1:$p"
    else
        log_warn "tailscale serve failed; the tailnet may need HTTPS certificates turned on (admin console, DNS)"
        note "- Publish the hub: sudo tailscale serve --bg --https=$p http://127.0.0.1:$p"
    fi
}

# hub_models BODYFILE: prints the HTTP status of GET /v1/models, 000 when
# nothing answers. The key goes to curl on stdin as a config line, never in argv.
hub_models() {
    { printf 'header = "Authorization: Bearer '; tr -d '\r\n' < "$ACCESS_KEY"; printf '"\n'; } |
        curl -K - -sS -o "$1" -w '%{http_code}' --max-time 5 "http://127.0.0.1:$(hub_port)/v1/models" 2>/dev/null ||
        true
}

# Sets HEALTH (ok | auth | down | other | nokey) and HEALTH_DETAIL.
check_health() {
    local tries="${1:-1}" body code n i=0
    HEALTH=""; HEALTH_DETAIL=""
    if ! key_ok "$ACCESS_KEY"; then
        HEALTH=nokey; HEALTH_DETAIL="no usable $(tilde "$ACCESS_KEY") to test with"
        return 0
    fi
    body="$(mktemp "${TMPDIR:-/tmp}/cliproxy-hub.XXXXXX")"
    while :; do
        code="$(hub_models "$body")"
        code="${code:-000}"
        i=$((i + 1))
        [ "$code" = 000 ] && [ "$i" -lt "$tries" ] || break
        sleep 1
    done
    case "$code" in
        200)
            n="$(grep -o '"id" *:' "$body" | wc -l | tr -d ' ')"
            HEALTH=ok; HEALTH_DETAIL="127.0.0.1:$(hub_port)/v1/models answers, $n models"
            ;;
        401|403) HEALTH=auth; HEALTH_DETAIL="$code: the hub rejects $(tilde "$ACCESS_KEY"); it doesn't match config.yaml" ;;
        000) HEALTH=down; HEALTH_DETAIL="nothing answers on 127.0.0.1:$(hub_port)" ;;
        *) HEALTH=other; HEALTH_DETAIL="127.0.0.1:$(hub_port)/v1/models returned HTTP $code" ;;
    esac
    rm -f "$body"
}

log_hint() {
    if [ "$OS" = Darwin ]; then
        echo "tail -f $(tilde "$HUB_LOG")"
    else
        echo "journalctl -u $UNIT -f"
    fi
}

brew_version() { brew list --versions cliproxyapi 2>/dev/null | awk '{print $NF}'; }

# -config /dev/null: before parsing flags the binary reads the config for
# plugin settings.
installed_version() {
    [ -x "$HUB_BIN" ] || return 0
    "$HUB_BIN" -config /dev/null -h 2>&1 | sed -n 's/^CLIProxyAPI Version: \([^,]*\),.*/\1/p' | head -1
}

release_arch() {
    case "$(uname -m)" in
        x86_64|amd64) echo amd64 ;;
        aarch64|arm64) echo aarch64 ;;
        *) return 1 ;;
    esac
}

# The redirect of /releases/latest names the tag; no API call, no rate limit.
latest_tag() {
    curl -fsSLI -o /dev/null -w '%{url_effective}' --max-time 20 "$UPSTREAM/releases/latest" 2>/dev/null |
        sed -n 's#.*/releases/tag/\(v[0-9][0-9.]*\)$#\1#p'
}

sha256_of() {
    if have sha256sum; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'
}

install_release() {
    local arch tag ver cur asset url dir want
    arch="$(release_arch)" || die "CLIProxyAPI publishes no Linux release for $(uname -m)"
    cur="$(installed_version)"
    tag="$(latest_tag)"
    if [ -z "$tag" ]; then
        [ -n "$cur" ] || die "can't reach GitHub for the latest CLIProxyAPI release"
        log_warn "can't reach GitHub to look for a newer CLIProxyAPI; keeping $cur"
        return 0
    fi
    ver="${tag#v}"
    if [ "$cur" = "$ver" ]; then
        log_ok "cliproxyapi $cur (the latest release)"
        return 0
    fi
    if [ -n "$cur" ]; then log_info "updating cliproxyapi $cur -> $ver"; else log_info "installing cliproxyapi $ver"; fi
    asset="CLIProxyAPI_${ver}_linux_${arch}.tar.gz"
    url="$UPSTREAM/releases/download/$tag"
    dir="$(mktemp -d "${TMPDIR:-/tmp}/cliproxy-hub.XXXXXX")"
    if ! curl -fsSL --retry 3 -o "$dir/$asset" "$url/$asset"; then
        rm -rf "$dir"; die "download failed: $url/$asset"
    fi
    if curl -fsSL --retry 3 -o "$dir/checksums.txt" "$url/checksums.txt" 2>/dev/null; then
        want="$(awk -v a="$asset" '$2 == a {print $1}' "$dir/checksums.txt")"
        if [ -z "$want" ] || [ "$(sha256_of "$dir/$asset")" != "$want" ]; then
            rm -rf "$dir"; die "$asset does not match the release's checksums.txt; nothing installed"
        fi
        log_ok "checksum matches checksums.txt"
    else
        log_warn "the release has no checksums.txt; $asset is not verified"
    fi
    mkdir "$dir/x"
    if ! tar -xzf "$dir/$asset" -C "$dir/x" cli-proxy-api; then
        rm -rf "$dir"; die "$asset has no cli-proxy-api binary"
    fi
    need_sudo
    sudo mkdir -p "$(dirname "$HUB_BIN")"
    sudo install -m 755 "$dir/x/cli-proxy-api" "$HUB_BIN"
    rm -rf "$dir"
    log_ok "installed $HUB_BIN $ver"
    [ -z "$cur" ] || RESTART=1
}

login_count() {
    local d f n=0
    d="$(auth_dir)"
    for f in "$d/$1"-*.json; do
        [ -f "$f" ] && n=$((n + 1))
    done
    echo "$n"
}

provider_label() { case "$1" in codex) echo "Codex (ChatGPT)" ;; claude) echo "Claude" ;; esac; }

login_var() { case "$1" in codex) echo CLIPROXY_HUB_LOGIN_CODEX ;; claude) echo CLIPROXY_HUB_LOGIN_CLAUDE ;; esac; }

# Over SSH the OAuth page would open on the far machine, or nowhere.
has_browser() {
    [ -z "${SSH_CONNECTION:-}${SSH_TTY:-}" ] || return 1
    [ "$OS" = Darwin ] || [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]
}

# Codex has a device-code flow; Claude doesn't, so without a browser it prints
# the URL and upstream explains the SSH tunnel for its callback port.
login_flags() {
    case "$1" in
        codex) if has_browser; then echo -codex-login; else echo -codex-device-login; fi ;;
        claude) if has_browser; then echo -claude-login; else echo "-claude-login -no-browser"; fi ;;
    esac
}

run_login() {
    local p="$1" flags
    flags="$(login_flags "$p")"
    log_step "Log the hub into $(provider_label "$p")"
    log_info "running cliproxyapi $flags"
    # shellcheck disable=SC2086
    if "$HUB_BIN" -config "$HUB_CONFIG" $flags < /dev/tty && [ "$(login_count "$p")" -gt 0 ]; then
        log_ok "$(provider_label "$p") logged in; the running hub picks the token up itself"
    else
        log_warn "the $(provider_label "$p") login didn't finish"
        note "- Log the hub into $(provider_label "$p"): $(tilde "$HUB_BIN") -config $(tilde "$HUB_CONFIG") $flags"
    fi
}

mode_note() {
    local m
    m="$(file_mode "$1")"
    [ "$m" = "$2" ] || printf '; mode %s, will set %s' "$m" "$2"
}

status_binary() {
    local v
    if [ "$OS" = Darwin ]; then
        v="$(brew_version)"
        if [ -n "$v" ]; then status_row cliproxyapi present "brew $v"
        else status_row cliproxyapi missing "will brew install cliproxyapi"; fi
    else
        v="$(installed_version)"
        if [ -n "$v" ]; then status_row cliproxyapi present "$(tilde "$HUB_BIN") $v; replaced when a newer release is out"
        else status_row cliproxyapi missing "will install the latest release to $HUB_BIN"; fi
    fi
}

status_files() {
    local m
    if [ -d "$HUB_DIR" ]; then
        m="$(mode_note "$HUB_DIR" 700)"
        status_row hub-dir "$([ -z "$m" ] && echo present || echo partial)" "$(tilde "$HUB_DIR")$m"
    else
        status_row hub-dir missing "will create $(tilde "$HUB_DIR")"
    fi
    if [ ! -f "$HUB_CONFIG" ]; then
        status_row config missing "will write config.yaml (port $DEFAULT_PORT, management on)"
        if key_ok "$ACCESS_KEY"; then status_row access-key present "$(tilde "$ACCESS_KEY"), goes into the new config"
        else status_row access-key missing "will generate"; fi
        if key_ok "$MGMT_KEY"; then status_row management-key present "$(tilde "$MGMT_KEY"), goes into the new config"
        else status_row management-key missing "will generate"; fi
        return 0
    fi
    m="$(mode_note "$HUB_CONFIG" 600)"
    case "$(mgmt_state)" in
        off) status_row config "$([ -z "$m" ] && echo present || echo partial)" "config.yaml, port $(hub_port), management off$m; kept as it is" ;;
        hashed) status_row config "$([ -z "$m" ] && echo present || echo partial)" "config.yaml, port $(hub_port), management key hashed$m; kept as it is" ;;
        plaintext) status_row config partial "config.yaml, port $(hub_port), management key not hashed yet (the hub does it on start)$m" ;;
    esac
    if [ ! -f "$ACCESS_KEY" ]; then
        status_row access-key partial "no $(tilde "$ACCESS_KEY"); --rotate-key makes one config.yaml shares"
    elif ! key_ok "$ACCESS_KEY"; then
        status_row access-key partial "$(tilde "$ACCESS_KEY") is not one line of URL-safe characters"
    elif ! key_in_config; then
        status_row access-key partial "$(tilde "$ACCESS_KEY") is not in config.yaml's api-keys; --rotate-key fixes both"
    else
        m="$(mode_note "$ACCESS_KEY" 600)"
        status_row access-key "$([ -z "$m" ] && echo present || echo partial)" "$(tilde "$ACCESS_KEY"), in config.yaml$m"
    fi
    if [ -f "$MGMT_KEY" ]; then
        m="$(mode_note "$MGMT_KEY" 600)"
        status_row management-key "$([ -z "$m" ] && echo present || echo partial)" "$(tilde "$MGMT_KEY")$m"
    elif [ "$(mgmt_state)" = off ]; then
        status_row management-key present "none; management is off in config.yaml"
    else
        status_row management-key partial "no $(tilde "$MGMT_KEY"); only its hash is in config.yaml"
    fi
}

status_service() {
    local kind
    if [ "$OS" = Darwin ]; then kind="system/$LABEL"; else kind="$UNIT.service"; fi
    if [ ! -f "$SVC_FILE" ]; then
        status_row service missing "will install $SVC_FILE"
    elif ! svc_def | cmp -s - "$SVC_FILE"; then
        status_row service partial "$SVC_FILE differs; will rewrite it and restart"
    elif ! svc_loaded; then
        status_row service partial "$SVC_FILE in place, not loaded; will start it"
    elif svc_running; then
        status_row service present "$kind running"
    else
        status_row service partial "$kind loaded, $(svc_state); see $(log_hint)"
    fi
}

status_others() {
    local name file state var
    if [ "$OS" = Darwin ]; then var=CLIPROXY_HUB_LABEL; else var=CLIPROXY_HUB_UNIT; fi
    while IFS="$TAB" read -r name file state; do
        [ -n "$name" ] || continue
        status_row other-hub found "$name ($file), $state; setup stops unless $var=$name"
    done <<EOF
$(other_hubs)
EOF
}

status_serve() {
    local p json
    p="$(hub_port)"
    if ! have tailscale; then status_row tailscale-serve missing "Tailscale not installed; will be skipped"; return 0; fi
    if [ "$(ts_state)" != Running ]; then status_row tailscale-serve missing "Tailscale not logged in; will be skipped"; return 0; fi
    if ! json="$(serve_json)"; then
        status_row tailscale-serve partial "can't read tailscale serve status without sudo"
    elif serving "$json"; then
        status_row tailscale-serve present "$(ts_url) -> 127.0.0.1:$p"
    else
        status_row tailscale-serve missing "will serve https :$p -> 127.0.0.1:$p"
    fi
}

status_health() {
    if [ ! -f "$HUB_CONFIG" ]; then
        status_row health missing "no hub yet"
        return 0
    fi
    check_health 1
    case "$HEALTH" in
        ok) status_row health present "$HEALTH_DETAIL" ;;
        down) status_row health missing "$HEALTH_DETAIL" ;;
        *) status_row health partial "$HEALTH_DETAIL" ;;
    esac
}

status_logins() {
    local p n
    for p in codex claude; do
        n="$(login_count "$p")"
        if [ "$n" -gt 0 ]; then status_row "login-$p" present "$n token file(s) in $(tilde "$(auth_dir)")"
        else status_row "login-$p" missing "will offer the $(provider_label "$p") login"; fi
    done
}

module_status() {
    status_binary
    status_files
    status_service
    status_others
    status_serve
    status_health
    status_logins
}

module_plan() {
    local others p var
    require_user
    [ "$OS" = Darwin ] || have systemctl || die "this needs systemd"
    log_step "cliproxy-hub server"
    status_row COMPONENT STATUS DETAIL
    module_status
    others="$(other_hubs)"
    if [ -n "$others" ]; then
        if [ "$OS" = Darwin ]; then var=CLIPROXY_HUB_LABEL; else var=CLIPROXY_HUB_UNIT; fi
        log_error "another CLIProxyAPI service is installed: $(printf '%s' "$others" | cut -f1 | tr '\n' ' ')"
        log_error "Two hubs would fight over the port and $(tilde "$HUB_DIR"). Either remove it, or adopt it"
        log_error "with $var=<its name>: its service file is then rewritten to this script's layout"
        exit 1
    fi
    if [ -n "$ROTATE" ] && [ ! -f "$HUB_CONFIG" ]; then
        die "--rotate-key: there is no config.yaml yet; run without it first"
    fi
    for p in codex claude; do
        [ "$(login_count "$p")" -eq 0 ] || continue
        var="$(login_var "$p")"
        ask_yn "$var" "At the end, log the hub into $(provider_label "$p")?" y
    done
}

module_deps() {
    log_step "cliproxy-hub server: CLIProxyAPI"
    if [ "$OS" = Darwin ]; then
        have brew || die "Homebrew is needed: run workstation/macos/homebrew.sh first"
        if [ -n "$(brew_version)" ]; then
            log_ok "cliproxyapi $(brew_version) (brew upgrade cliproxyapi, then a restart, updates it)"
        else
            brew install cliproxyapi
        fi
    else
        have curl || apt_install curl ca-certificates
        install_release
    fi
}

ensure_mode() {
    [ "$(file_mode "$1")" = "$2" ] && return 0
    chmod "$2" "$1"
    log_ok "$(tilde "$1"): mode $2"
}

module_auto() {
    local f
    log_step "cliproxy-hub server: files"
    mkdir -p "$SECRETS_DIR"
    ensure_mode "$HUB_DIR" 700
    ensure_mode "$SECRETS_DIR" 700
    if [ -f "$HUB_CONFIG" ]; then
        ensure_mode "$HUB_CONFIG" 600
        log_ok "config.yaml kept as it is"
        if ! key_in_config && [ -z "$ROTATE" ]; then
            log_warn "$(tilde "$ACCESS_KEY") is missing or not in config.yaml"
            note "- Clients need a key the hub accepts: run cliproxy-hub-server.sh --rotate-key to make one"
        fi
    else
        for f in "$ACCESS_KEY" "$MGMT_KEY"; do
            if [ -e "$f" ]; then
                key_ok "$f" || die "$(tilde "$f") is not one line of URL-safe characters; move it away and run again"
            else
                new_key "$f"
                log_ok "generated $(tilde "$f")"
            fi
        done
        write_config
        log_ok "wrote config.yaml"
        RESTART=1
    fi
    for f in "$ACCESS_KEY" "$MGMT_KEY"; do
        [ -f "$f" ] && ensure_mode "$f" 600
    done
    [ -z "$ROTATE" ] || rotate_key

    log_step "cliproxy-hub server: service"
    install_service
    if [ -n "$RESTART" ] && [ -z "$LOADED_NOW" ]; then restart_hub; fi
    check_health 15
    case "$HEALTH" in
        ok) log_ok "$HEALTH_DETAIL" ;;
        nokey) log_warn "$HEALTH_DETAIL" ;;
        *)
            log_warn "$HEALTH_DETAIL"
            note "- The hub isn't healthy: $HEALTH_DETAIL. Its log: $(log_hint)"
            ;;
    esac
    [ "$(mgmt_state)" != plaintext ] || [ "$HEALTH" != ok ] ||
        log_warn "the management key in config.yaml is not hashed yet; check $(log_hint)"

    log_step "cliproxy-hub server: tailscale serve"
    ensure_serve
}

module_interactive() {
    local p var want
    for p in codex claude; do
        var="$(login_var "$p")"
        eval "want=\${$var:-}"
        [ "$want" = yes ] || continue
        [ "$(login_count "$p")" -eq 0 ] || continue
        if ! _have_tty; then
            note "- Log the hub into $(provider_label "$p") from a terminal: $(tilde "$HUB_BIN") -config $(tilde "$HUB_CONFIG") $(login_flags "$p")"
            continue
        fi
        run_login "$p"
    done
}

module_summary() {
    local url
    url="$(have tailscale && serving "$(serve_json || true)" && ts_url || true)"
    if [ -n "$url" ]; then
        note "- The hub: $url (Anthropic API at the base URL, OpenAI Responses at /v1)"
    else
        note "- The hub: http://127.0.0.1:$(hub_port) on this machine only, until tailscale serve is set up"
    fi
    note "- Clients: run workstation/shared/cliproxy-hub/cliproxy-hub.sh on each machine with that URL and a copy of the access key."
    note "  Send the key over Taildrop: tailscale file cp $(tilde "$ACCESS_KEY") <machine>:"
    note "  There: tailscale file get ~/.config/cliproxy-hub/ (Linux) or take it from Downloads (macOS), then chmod 600 it."
    note "  On this machine, give cliproxy-hub.sh the key file $(tilde "$ACCESS_KEY") itself."
    note "- Hub log: $(log_hint). See $(tilde "$SERVER_HOME")/README.md for restarts and uninstalling."
}

args=()
for arg in "$@"; do
    case "$arg" in
        --rotate-key) ROTATE=1 ;;
        *) args+=("$arg") ;;
    esac
done

module_main ${args[@]+"${args[@]}"}
