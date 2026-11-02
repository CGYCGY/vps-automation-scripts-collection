#!/bin/bash
# Points the agent CLIs that are installed (claude, codex, pi, prime-agent) at
# a cliproxy-hub: a CLIProxyAPI server that holds the Claude and Codex logins
# and serves them to every machine (see server/README.md to run one).
#
# The hub is a URL plus a key file. The key file is referenced in place and
# never copied; only a pasted key is written, to ~/.config/cliproxy-hub/
# access-key. No tool config holds the key itself: each one runs `cat` on the
# file. ~/.config/cliproxy-hub/config.json keeps {url, keyFile} for re-runs
# and for cliproxy-hub-sync, which the upd hook 90-cliproxy-hub runs to keep
# the pi and prime-agent model lists in step with the model gist.
#
# Each tool keeps everything but the keys and blocks this module owns. Every
# file gets one *.pre-cliproxy-hub backup before its first change; a file
# that isn't valid JSON or TOML is reported and left alone.
#
# Must stay bash 3.2 compatible: macOS runs it with /bin/bash.

set -e

HUB_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HUB_HOME/../../.." && pwd)"
if [ "$(uname -s)" = Darwin ]; then
    # shellcheck source=../../macos/macos-lib.sh
    . "$REPO_ROOT/workstation/macos/macos-lib.sh"
else
    # shellcheck source=../../../shared/lib/setup-lib.sh
    . "$REPO_ROOT/shared/lib/setup-lib.sh"
fi

LOCAL_JSON="$HUB_HOME/cliproxy-hub.json"
HUB_DIR="$HOME/.config/cliproxy-hub"
HUB_CONFIG="$HUB_DIR/config.json"
DEFAULT_KEY="$HUB_DIR/access-key"
SYNC_SRC="$HUB_HOME/cliproxy-hub-sync"
SYNC_BIN="$HOME/.local/bin/cliproxy-hub-sync"
HOOK_SRC="$HUB_HOME/upd-hook.sh"
HOOK_FILE="$HOME/.config/upd.d/90-cliproxy-hub"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
CODEX_CONFIG="$HOME/.codex/config.toml"
PI_DEFAULT="$HOME/.pi/agent"
PRIME_DIR="$HOME/.prime/agent"
BACKUP_SUFFIX=".pre-cliproxy-hub"
TEST_TIMEOUT=120

module_help() {
    cat <<EOF
Usage: $0 [-y] [--status] [--undo] [--no-test] [--phase ...]

Points whichever of claude, codex, pi and prime-agent are installed at a
cliproxy-hub, installs cliproxy-hub-sync and its upd hook, then sends one
short prompt through each tool to prove it works.

  --status    per tool: hub default and key file; also the config, the sync,
              the upd hook and the model count. Changes nothing
  --undo      remove what this module set; keeps the key file and backups
  --no-test   skip the real prompts at the end
  -y, --yes   take the defaults; the hub URL and key file must then be known

The hub comes from, first match wins:
  1. CLIPROXY_HUB_URL / CLIPROXY_HUB_KEY_FILE
  2. cliproxy-hub.json beside this script (gitignored; copy the .example.json)
  3. ~/.config/cliproxy-hub/config.json, written by an earlier run
  4. asking

Environment:
  CLIPROXY_HUB_SETUP     yes | no   asked only from workstation/setup.sh
  CLIPROXY_HUB_URL       the hub, e.g. https://hub.example.ts.net:8317
  CLIPROXY_HUB_KEY_FILE  the file holding the hub's access key
  CLIPROXY_HUB_TEST      no: same as --no-test
  PI_CODING_AGENT_DIR    pi's config dir (default: the piDir an earlier run
                         stored, else ~/.pi/agent)
EOF
}

# shellcheck disable=SC2088
tilde() {
    case "$1" in
        "$HOME") echo "~" ;;
        "$HOME"/*) echo "~/${1#"$HOME"/}" ;;
        *) echo "$1" ;;
    esac
}

# shellcheck disable=SC2088
expand_path() {
    local p="$1"
    case "$p" in
        "~") p="$HOME" ;;
        "~/"*) p="$HOME/${p#"~/"}" ;;
    esac
    case "$p" in
        /*) ;;
        *) p="$PWD/${p#./}" ;;
    esac
    printf '%s' "$p"
}

valid_url() {
    local re='^https?://([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?/?$'
    [[ $1 =~ $re ]]
}

# ls, not stat: stat's flags differ between BSD and GNU.
loose_mode() {
    local m
    m="$(ls -lnL "$1" 2>/dev/null | cut -c5-10)"
    case "$m" in *r*) return 0 ;; esac
    return 1
}

# Sets KEY_ERR when FILE can't serve as the key file, KEY_WARN when it can but
# others may read it. The path lands inside '...' in every tool's config,
# hence the banned characters.
key_ok() {
    KEY_ERR=""; KEY_WARN=""
    case "$1" in
        *\'*|*\"*|*\\*|*[[:cntrl:]]*) KEY_ERR="the key file path may not hold quotes, backslashes or control characters" ;;
        *)
            if [ ! -e "$1" ]; then KEY_ERR="$(tilde "$1") does not exist"
            elif [ ! -f "$1" ]; then KEY_ERR="$(tilde "$1") is not a file"
            elif [ ! -r "$1" ]; then KEY_ERR="$(tilde "$1") is not readable"
            elif ! grep -q '[^[:space:]]' "$1" 2>/dev/null; then KEY_ERR="$(tilde "$1") is empty"
            fi
            ;;
    esac
    [ -z "$KEY_ERR" ] || return 1
    loose_mode "$1" && KEY_WARN="$(tilde "$1") is readable by group or others; chmod 600 it"
    return 0
}

# json_field FILE KEY: a top-level string, or nothing. sed when jq is missing:
# the plan phase can run before deps has installed it.
json_field() {
    [ -f "$1" ] || return 0
    if have jq; then
        jq -r --arg k "$2" 'if type == "object" then (.[$k] // "" | strings) else "" end' "$1" 2>/dev/null || true
    else
        sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$1" | head -1
    fi
}

# Sets HUB_URL/URL_SRC and KEY_FILE/KEY_SRC from the first source naming each.
resolve_inputs() {
    HUB_URL=""; URL_SRC=""; KEY_FILE=""; KEY_SRC=""
    if [ -n "${CLIPROXY_HUB_URL:-}" ]; then HUB_URL="$CLIPROXY_HUB_URL"; URL_SRC=CLIPROXY_HUB_URL; fi
    if [ -n "${CLIPROXY_HUB_KEY_FILE:-}" ]; then KEY_FILE="$CLIPROXY_HUB_KEY_FILE"; KEY_SRC=CLIPROXY_HUB_KEY_FILE; fi
    local f v
    for f in "$LOCAL_JSON" "$HUB_CONFIG"; do
        if [ -z "$HUB_URL" ]; then
            v="$(json_field "$f" url)"
            [ -z "$v" ] || { HUB_URL="$v"; URL_SRC="$(tilde "$f")"; }
        fi
        if [ -z "$KEY_FILE" ]; then
            v="$(json_field "$f" keyFile)"
            [ -z "$v" ] || { KEY_FILE="$v"; KEY_SRC="$(tilde "$f")"; }
        fi
    done
    [ -z "$KEY_FILE" ] || KEY_FILE="$(expand_path "$KEY_FILE")"
}

# Sets PI_DIR. upd runs the sync from launchd, without the shell's
# PI_CODING_AGENT_DIR, so config.json records a custom pi dir as piDir.
# Setup and --status follow the variable first (pi itself does); --undo, with
# "undo", follows piDir first: that is the dir the setup wrote.
resolve_pi_dir() {
    local env="${PI_CODING_AGENT_DIR:-}" stored
    stored="$(json_field "$HUB_CONFIG" piDir)"
    [ -z "$env" ] || env="$(expand_path "$env")"
    if [ "${1:-}" = undo ]; then
        PI_DIR="${stored:-${env:-$PI_DEFAULT}}"
    else
        PI_DIR="${env:-${stored:-$PI_DEFAULT}}"
    fi
    [ "$PI_DIR" = / ] || PI_DIR="${PI_DIR%/}"
}
resolve_pi_dir

paste_pending() { [ "$KEY_FILE" = "$DEFAULT_KEY" ] && ! grep -q '[^[:space:]]' "$DEFAULT_KEY" 2>/dev/null; }

need_paste_tty() {
    if [ -n "${ASSUME_YES:-}" ] || ! _have_tty; then
        die "no hub key file: set CLIPROXY_HUB_KEY_FILE, or put the key in $(tilde "$DEFAULT_KEY")"
    fi
}

plan_inputs() {
    resolve_inputs
    if [ -z "$HUB_URL" ]; then
        while :; do
            ask CLIPROXY_HUB_URL "Hub URL (like https://hub.example.ts.net:8317)"
            HUB_URL="$CLIPROXY_HUB_URL"; URL_SRC="your answer"
            valid_url "$HUB_URL" && break
            [ -z "${ASSUME_YES:-}" ] || die "no hub URL: set CLIPROXY_HUB_URL, or copy cliproxy-hub.example.json to cliproxy-hub.json"
            log_warn "\"$HUB_URL\" is not a hub URL: http(s)://host[:port], no path"
            unset CLIPROXY_HUB_URL
        done
    elif ! valid_url "$HUB_URL"; then
        die "$URL_SRC: \"$HUB_URL\" is not a hub URL: http(s)://host[:port], no path"
    fi

    if [ -z "$KEY_FILE" ]; then
        local default=""
        grep -q '[^[:space:]]' "$DEFAULT_KEY" 2>/dev/null && default="$(tilde "$DEFAULT_KEY")"
        while :; do
            ask CLIPROXY_HUB_KEY_FILE "Path to the hub's access-key file (empty: paste the key instead)" "$default"
            if [ -z "$CLIPROXY_HUB_KEY_FILE" ]; then
                need_paste_tty
                KEY_FILE="$DEFAULT_KEY"
                break
            fi
            KEY_FILE="$(expand_path "$CLIPROXY_HUB_KEY_FILE")"
            key_ok "$KEY_FILE" && break
            [ -z "${ASSUME_YES:-}" ] || die "$KEY_ERR"
            log_warn "$KEY_ERR"
            unset CLIPROXY_HUB_KEY_FILE
        done
        CLIPROXY_HUB_KEY_FILE="$KEY_FILE"
        remember CLIPROXY_HUB_KEY_FILE
        KEY_SRC="your answer"
    elif paste_pending; then
        need_paste_tty
    elif ! key_ok "$KEY_FILE"; then
        die "$KEY_SRC: $KEY_ERR"
    fi
    [ -z "$KEY_WARN" ] || log_warn "$KEY_WARN"
}

# The one input outside the plan phase: a secret must never pass through
# SETUP_STATE, and every later step needs the file. head writes it straight
# from the terminal, so it is never in a variable either.
paste_key() {
    log_info "Paste the hub's access key and press Enter (it is not shown):"
    mkdir -p "$HUB_DIR" && chmod 700 "$HUB_DIR"
    trap 'stty echo < /dev/tty 2>/dev/null; exit 130' INT TERM
    stty -echo < /dev/tty
    ( umask 077; { head -n 1 < /dev/tty | tr -d '[:space:]'; echo; } > "$DEFAULT_KEY" )
    stty echo < /dev/tty
    trap - INT TERM
    echo > /dev/tty
    chmod 600 "$DEFAULT_KEY"
    grep -q '[^[:space:]]' "$DEFAULT_KEY" || { rm -f "$DEFAULT_KEY"; die "no key was pasted"; }
    log_ok "key saved to $(tilde "$DEFAULT_KEY") (600)"
}

# --- writing files ---------------------------------------------------------------

backup_once() {
    [ -f "$1" ] && [ ! -e "$1$BACKUP_SUFFIX" ] || return 0
    cp -p "$1" "$1$BACKUP_SUFFIX"
    log_info "backed up $(tilde "$1") -> $(basename "$1")$BACKUP_SUFFIX"
}

# put_file TARGET NEW [nobackup]: replaces TARGET with NEW (consumed) when they
# differ. Atomic and mode-keeping through a temp file in TARGET's folder;
# through a symlink (dotfiles) it writes the link's target in place. Sets
# CHANGED=1 when it wrote.
put_file() {
    local target="$1" new="$2" tmp
    CHANGED=""
    if [ -f "$target" ] && cmp -s "$new" "$target"; then rm -f "$new"; return 0; fi
    [ "${3:-}" = nobackup ] || backup_once "$target"
    mkdir -p "$(dirname "$target")"
    if [ -L "$target" ]; then
        cat "$new" > "$target"
    else
        tmp="$(mktemp "$(dirname "$target")/.cliproxy-hub.XXXXXX")"
        [ -f "$target" ] && cp -p "$target" "$tmp"
        cat "$new" > "$tmp"
        mv -f "$tmp" "$target"
    fi
    rm -f "$new"
    CHANGED=1
}

# jq_on FILE ARGS...: jq ARGS on FILE, or on {} when FILE doesn't exist yet.
jq_on() {
    local f="$1"
    shift
    if [ -f "$f" ]; then jq "$@" "$f"; else echo '{}' | jq "$@"; fi
}

json_object() { [ ! -f "$1" ] || jq -e 'type == "object"' "$1" >/dev/null 2>&1; }

# A file the module created holds nothing once its keys are gone, and has no
# backup since there was nothing to back up: undo deletes it.
created_by_us() { [ ! -e "$1$BACKUP_SUFFIX" ]; }

install_copy() {
    local tmp
    tmp="$(mktemp)"
    cat "$1" > "$tmp"
    put_file "$2" "$tmp" nobackup
    chmod 755 "$2"
    if [ -n "$CHANGED" ]; then log_ok "installed $3 -> $(tilde "$2")"; else log_ok "$3 is up to date"; fi
}

write_hub_config() {
    local tmp
    mkdir -p "$HUB_DIR" && chmod 700 "$HUB_DIR"
    tmp="$(mktemp)"
    jq -n --arg url "$HUB_URL" --arg key "$KEY_FILE" --arg pi "$PI_DIR" --arg def "$PI_DEFAULT" \
        '{url: $url, keyFile: $key} + (if $pi != $def then {piDir: $pi} else {} end)' > "$tmp"
    put_file "$HUB_CONFIG" "$tmp" nobackup
    [ -z "$CHANGED" ] || log_ok "wrote $(tilde "$HUB_CONFIG")"
}

# --- claude ----------------------------------------------------------------------

claude_helper() { printf "cat '%s'" "$1"; }

configure_claude() {
    local f="$CLAUDE_SETTINGS" tmp v
    if ! jq_on "$f" -e 'type == "object" and (.env // {} | type) == "object" and (.permissions // {} | type) == "object" and (.permissions.deny // [] | type) == "array"' >/dev/null 2>&1; then
        log_warn "claude: $(tilde "$f") is not valid JSON or has an odd shape; left alone"
        return 0
    fi
    for v in ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY; do
        if jq_on "$f" -e --arg v "$v" '.env // {} | has($v)' >/dev/null; then
            log_warn "claude: removing env.$v from $(tilde "$f"): it overrides apiKeyHelper"
        fi
        if eval "[ -n \"\${$v+set}\" ]"; then
            log_warn "claude: your shell exports $v, which overrides apiKeyHelper; unset it to use the hub"
        fi
    done
    tmp="$(mktemp)"
    jq_on "$f" --arg url "$HUB_URL" --arg helper "$(claude_helper "$KEY_FILE")" '
        .env = (.env // {} | . + {ANTHROPIC_BASE_URL: $url, ENABLE_CLAUDEAI_MCP_SERVERS: "false"}
            | del(.ANTHROPIC_AUTH_TOKEN, .ANTHROPIC_API_KEY))
        | .apiKeyHelper = $helper
        | .promptCacheTtl = "1h"
        | .permissions = (.permissions // {} | .deny = (.deny // [] | if any(. == "Artifact") then . else . + ["Artifact"] end))
    ' > "$tmp"
    put_file "$f" "$tmp"
    if [ -n "$CHANGED" ]; then log_ok "claude: pointed at the hub ($(tilde "$f"))"; else log_ok "claude: already pointed at the hub"; fi
}

undo_claude() {
    local f="$CLAUDE_SETTINGS" tmp
    [ -f "$f" ] || return 0
    json_object "$f" || { log_warn "claude: $(tilde "$f") is not valid JSON; left alone"; return 0; }
    tmp="$(mktemp)"
    jq --arg urls "$UNDO_URLS" --arg helpers "$UNDO_HELPERS" '
        def lines: split("\n") | map(select(. != ""));
        def drop_if($p; $vals): if (try getpath($p) catch null) as $v | $vals | index([$v]) then delpaths([$p]) else . end;
        drop_if(["env", "ANTHROPIC_BASE_URL"]; $urls | lines)
        | drop_if(["env", "ENABLE_CLAUDEAI_MCP_SERVERS"]; ["false"])
        | drop_if(["apiKeyHelper"]; $helpers | lines)
        | drop_if(["promptCacheTtl"]; ["1h"])
        | if .env == {} then del(.env) else . end
    ' "$f" > "$tmp"
    undo_put claude "$f" "$tmp"
}

# --- codex -----------------------------------------------------------------------

# Line-based TOML editing: a line is blank, a comment, a [table] header or the
# start of a key = value; a value may run on (arrays, inline tables, """
# strings) and scan() follows it. Anything else counts as invalid TOML and the
# file is left alone. Owned: the top-level model_provider line, the
# [model_providers.hub*] tables, and a `hub = ...` under [model_providers],
# which would clash with them. Comments and blank lines inside an owned table
# are held back: dropped if more owned lines follow, kept if one of the user's
# tables or the end of the file comes next, since a comment usually belongs to
# what follows it.
# mode=apply|undo prints the new file; mode=status prints
# provider <TAB> base_url <TAB> auth args.
read -r -d '' CODEX_AWK <<'AWK' || true
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function scan(s,    i, n, c, t) {
    n = length(s); i = 1
    while (i <= n) {
        if (ml != "") {
            if (substr(s, i, 3) == ml) { ml = ""; i += 3; continue }
            if (ml == DQ3 && substr(s, i, 1) == "\\") { i += 2; continue }
            i++; continue
        }
        c = substr(s, i, 1); t = substr(s, i, 3)
        if (c == "#") return
        if (t == DQ3 || t == SQ3) { ml = t; i += 3; continue }
        if (c == "\"") {
            i++
            while (i <= n && substr(s, i, 1) != "\"") { if (substr(s, i, 1) == "\\") i++; i++ }
            i++; continue
        }
        if (c == "'") { i++; while (i <= n && substr(s, i, 1) != "'") i++; i++; continue }
        if (c == "[" || c == "{") depth++
        else if (c == "]" || c == "}") depth--
        i++
    }
}
function header_name(s) {
    sub(/^[ \t]*\[+/, "", s); sub(/[ \t]*\]+[ \t]*(#.*)?$/, "", s); gsub(/[ \t]/, "", s)
    return s
}
function value_of(s) { s = substr(s, index(s, "=") + 1); sub(/#.*/, "", s); return trim(s) }
function unquote(s) { if (s ~ /^".*"$/) s = substr(s, 2, length(s) - 2); return s }
function emit(s) { out[++n] = s }
function blank(s) { return s ~ /^[ \t]*$/ }
function flush(    i) {
    for (i = 1; i <= np; i++) if (!blank(pend[i]) || (n > 0 && !blank(out[n]))) emit(pend[i])
    np = 0
}
BEGIN { DQ3 = "\"\"\""; SQ3 = "'''"; cur = ""; owned = 0; cont = 0; dropc = 0; n = 0; np = 0; lasttop = 0 }
{
    line = $0
    if (cont) {
        scan(line)
        if (ml == "" && depth <= 0) cont = 0
        if (!dropc) { emit(line); if (cur == "") lasttop = n }
        next
    }
    if (skipblank) { skipblank = 0; if (line ~ /^[ \t]*$/) next }
    if (line ~ /^[ \t]*(#.*)?$/) { if (owned) pend[++np] = line; else emit(line); next }
    if (line ~ /^[ \t]*\[/) {
        if (line !~ /^[ \t]*\[.*\][ \t]*(#.*)?$/) { bad = FNR; exit }
        cur = header_name(line)
        owned = (cur == "model_providers.hub" || index(cur, "model_providers.hub.") == 1)
        if (owned) np = 0
        else { flush(); emit(line) }
        next
    }
    if (line ~ /^[ \t]*[A-Za-z0-9_"'.-][^=]*=/) {
        k = trim(substr(line, 1, index(line, "=") - 1))
        depth = 0; scan(substr(line, index(line, "=") + 1)); cont = (ml != "" || depth > 0)
        if (cur == "model_providers.hub" && k == "base_url") base = unquote(value_of(line))
        if (cur == "model_providers.hub.auth" && k == "args") args = substr(line, index(line, "=") + 1)
        dropc = 1
        if (owned) { np = 0; next }
        if (cur == "model_providers" && k == "hub") next
        if (cur == "" && k == "model_provider") {
            provider = unquote(value_of(line))
            if (mode == "undo") {
                if (value_of(line) == "\"hub\"") { if (n == 0) skipblank = 1; next }
            } else if (mode == "apply") {
                if (!found) { emit("model_provider = \"hub\""); lasttop = n; found = 1 }
                next
            }
        }
        dropc = 0
        emit(line)
        if (cur == "") lasttop = n
        next
    }
    bad = FNR; exit
}
END {
    if (bad) { printf "line %d is not a TOML key, table or comment\n", bad > "/dev/stderr"; exit 2 }
    if (cont) { print "a value is never closed" > "/dev/stderr"; exit 2 }
    if (mode == "status") { printf "%s\t%s\t%s\n", provider, base, args; exit 0 }
    flush()
    m = 0
    if (mode == "apply" && !found && lasttop == 0) {
        res[++m] = "model_provider = \"hub\""
        if (n > 0 && out[1] !~ /^[ \t]*$/) res[++m] = ""
    }
    for (i = 1; i <= n; i++) {
        res[++m] = out[i]
        if (mode == "apply" && !found && i == lasttop) res[++m] = "model_provider = \"hub\""
    }
    while (m > 0 && res[m] ~ /^[ \t]*$/) m--
    for (i = 1; i <= m; i++) print res[i]
    if (mode != "apply") exit 0
    if (m > 0) print ""
    print "[model_providers.hub]"
    print "name = \"hub\""
    print "base_url = \"" url "/v1\""
    print "wire_api = \"responses\""
    print ""
    print "[model_providers.hub.auth]"
    print "command = \"sh\""
    print "args = [\"-c\", \"cat '" key "'\"]"
}
AWK

# codex_awk MODE FILE: the new file on stdout; the problem on stderr, exit 2,
# when FILE isn't TOML this can read.
codex_awk() {
    local f="$2"
    [ -f "$f" ] || f=/dev/null
    awk -v mode="$1" -v url="$HUB_URL" -v key="$KEY_FILE" "$CODEX_AWK" "$f"
}

configure_codex() {
    local f="$CODEX_CONFIG" tmp errf
    tmp="$(mktemp)"; errf="$(mktemp)"
    if ! codex_awk apply "$f" > "$tmp" 2> "$errf"; then
        log_warn "codex: $(tilde "$f"): $(cat "$errf"); left alone"
        rm -f "$tmp" "$errf"
        return 0
    fi
    rm -f "$errf"
    put_file "$f" "$tmp"
    if [ -n "$CHANGED" ]; then log_ok "codex: pointed at the hub ($(tilde "$f"))"; else log_ok "codex: already pointed at the hub"; fi
}

undo_codex() {
    local f="$CODEX_CONFIG" tmp errf
    [ -f "$f" ] || return 0
    tmp="$(mktemp)"; errf="$(mktemp)"
    if ! codex_awk undo "$f" > "$tmp" 2> "$errf"; then
        log_warn "codex: $(tilde "$f"): $(cat "$errf"); left alone"
        rm -f "$tmp" "$errf"
        return 0
    fi
    rm -f "$errf"
    if [ ! -s "$tmp" ] && created_by_us "$f"; then
        rm -f "$tmp" "$f"
        log_ok "codex: removed $(tilde "$f"), which held only the hub settings"
        return 0
    fi
    put_file "$f" "$tmp" nobackup
    if [ -n "$CHANGED" ]; then
        log_ok "codex: hub settings removed from $(tilde "$f") (an earlier model_provider is in its $BACKUP_SUFFIX backup)"
    fi
}

# --- pi and prime-agent ------------------------------------------------------------

agent_dir() { if [ "$1" = pi ]; then echo "$PI_DIR"; else echo "$PRIME_DIR"; fi; }

# Sets LIST, the synced {compat, models}, or leaves it empty and says why.
fetch_list() {
    local errf
    LIST=""
    errf="$(mktemp)"
    if LIST="$(bash "$SYNC_SRC" --json 2> "$errf")"; then
        log_ok "model list: $(printf '%s' "$LIST" | jq -r '[.models[].id] | join(", ")')"
    else
        LIST=""
        log_warn "the model sync failed: $(grep -v 'left as they were' "$errf" | sed 's/^cliproxy-hub-sync: //' | head -2 | tr '\n' ' ')"
    fi
    rm -f "$errf"
}

configure_agent() {
    local name="$1" dir models settings tmp list
    dir="$(agent_dir "$name")"
    models="$dir/models.json"; settings="$dir/settings.json"
    json_object "$models" && jq_on "$models" -e '.providers // {} | type == "object"' >/dev/null 2>&1 || {
        log_warn "$name: $(tilde "$models") is not valid JSON or its providers is not an object; left alone"
        return 0
    }
    json_object "$settings" || { log_warn "$name: $(tilde "$settings") is not a valid JSON object; left alone"; return 0; }

    if [ -n "$LIST" ]; then
        list="$(printf '%s' "$LIST" | jq -c --arg t "$name" '{compat: .compat[$t], models}')"
    else
        list="$(jq_on "$models" -c '.providers.hub | objects | select((.models | type) == "array" and (.models | length) > 0) | {compat: (.compat // {} | objects), models}' 2>/dev/null || true)"
        if [ -z "$list" ]; then
            log_warn "$name: no model list, so its hub provider was not written"
            note "- cliproxy-hub: $name is not on the hub yet: the model list could not be fetched. Once the hub and the gist are reachable, run $(tilde "$HUB_HOME")/cliproxy-hub.sh again"
            return 0
        fi
        log_warn "$name: kept its current hub model list"
        [ -n "$SYNC_NOTED" ] || note "- cliproxy-hub: the model sync failed; run cliproxy-hub-sync once the hub and the gist are reachable"
        SYNC_NOTED=1
    fi

    tmp="$(mktemp)"
    jq_on "$models" --arg url "$HUB_URL/v1" --arg key "!cat '$KEY_FILE'" --argjson list "$list" '
        .providers = (.providers // {})
        | .providers.hub = {name: "hub", baseUrl: $url, api: "openai-responses", apiKey: $key,
            compat: $list.compat, models: $list.models}
    ' > "$tmp"
    put_file "$models" "$tmp"
    local changed="$CHANGED"

    tmp="$(mktemp)"
    jq_on "$settings" --argjson ids "$(printf '%s' "$list" | jq -c '[.models[].id]')" '
        .defaultProvider = "hub"
        | .defaultModel = (if (.defaultModel as $m | $ids | index([$m])) then .defaultModel else $ids[0] end)
    ' > "$tmp"
    put_file "$settings" "$tmp"
    [ -z "$CHANGED" ] || changed=1

    if [ -n "$changed" ]; then
        log_ok "$name: hub provider and default set, $(jq -r '.defaultModel' "$settings") ($(tilde "$dir"))"
    else
        log_ok "$name: already pointed at the hub"
    fi
}

undo_agent() {
    local name="$1" dir models settings tmp
    dir="$(agent_dir "$name")"
    models="$dir/models.json"; settings="$dir/settings.json"
    if [ -f "$models" ]; then
        if json_object "$models"; then
            tmp="$(mktemp)"
            jq 'if (.providers | type) == "object" then del(.providers.hub) else . end
                | if .providers == {} then del(.providers) else . end' "$models" > "$tmp"
            undo_put "$name" "$models" "$tmp"
        else
            log_warn "$name: $(tilde "$models") is not valid JSON; left alone"
        fi
    fi
    if [ -f "$settings" ]; then
        if json_object "$settings"; then
            tmp="$(mktemp)"
            jq 'if .defaultProvider == "hub" then del(.defaultProvider, .defaultModel) else . end' "$settings" > "$tmp"
            undo_put "$name" "$settings" "$tmp"
        else
            log_warn "$name: $(tilde "$settings") is not valid JSON; left alone"
        fi
    fi
}

# undo_put NAME FILE NEW: a JSON file left as {} that the module created goes.
undo_put() {
    if [ "$(jq -c . "$3")" = "{}" ] && created_by_us "$2"; then
        rm -f "$3" "$2"
        log_ok "$1: removed $(tilde "$2"), which held only the hub settings"
        return 0
    fi
    put_file "$2" "$3" nobackup
    [ -z "$CHANGED" ] || log_ok "$1: hub settings removed from $(tilde "$2")"
}

# --- detection -----------------------------------------------------------------------

# The file a key command reads: this module's `cat '<file>'`, or a hand-made
# `cat <file>`; pi's "!" prefix allowed. Nothing for any other command.
cat_target() {
    local c="${1#!}"
    case "$c" in
        "cat "*) c="${c#cat }" ;;
        /*) ;;
        *) return 0 ;;
    esac
    case "$c" in "'"*"'") c="${c#\'}"; c="${c%\'}" ;; esac
    printf '%s' "$c"
}

# tool_state TOOL: sets ST (yes | other | no), KEYF (the key file it reads)
# and DET.
tool_state() {
    local f v base
    ST=no; KEYF=""; DET=""
    case "$1" in
        claude)
            f="$CLAUDE_SETTINGS"
            json_object "$f" && [ -f "$f" ] || { DET="no $(tilde "$f")"; [ -f "$f" ] && DET="$(tilde "$f") is not valid JSON"; return 0; }
            base="$(jq -r '.env.ANTHROPIC_BASE_URL // "" | strings' "$f")"
            KEYF="$(cat_target "$(jq -r '.apiKeyHelper // "" | strings' "$f")")"
            ;;
        codex)
            f="$CODEX_CONFIG"
            [ -f "$f" ] || { DET="no $(tilde "$f")"; return 0; }
            v="$(codex_awk status "$f" 2>/dev/null)" || { DET="$(tilde "$f") is not TOML this can read"; return 0; }
            [ "$(printf '%s' "$v" | cut -f1)" = hub ] || { DET="model_provider is not hub"; return 0; }
            base="$(printf '%s' "$v" | cut -f2)"
            base="${base%/v1}"
            KEYF="$(cat_target "$(printf '%s' "$v" | cut -f3 | sed -n 's/.*"\([^"]*\)"[^"]*$/\1/p')")"
            ;;
        pi|prime-agent)
            f="$(agent_dir "$1")"
            json_object "$f/models.json" && json_object "$f/settings.json" || { DET="$(tilde "$f") holds invalid JSON"; return 0; }
            [ "$(jq_on "$f/settings.json" -r '.defaultProvider // ""')" = hub ] || { DET="defaultProvider is not hub"; return 0; }
            base="$(jq_on "$f/models.json" -r '.providers.hub.baseUrl // "" | strings')"
            base="${base%/v1}"
            KEYF="$(cat_target "$(jq_on "$f/models.json" -r '.providers.hub.apiKey // "" | strings')")"
            ;;
    esac
    if [ -z "$base" ]; then DET="not pointed at a hub"; return 0; fi
    if [ -n "$HUB_URL" ] && [ "$base" != "${HUB_URL%/}" ]; then
        ST=other; DET="points at $base, not $HUB_URL"; return 0
    fi
    ST=yes
}

TOOLS="claude codex pi prime-agent"

# Where ai-dev puts the agents. codex is an npm package under nvm's node,
# which a setup session started before ai-dev ran doesn't have on PATH.
# nvm.sh is sourced without -e: it returns non-zero in normal use.
agent_path() {
    PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"
    if ! have node && [ -s "$HOME/.nvm/nvm.sh" ]; then
        set +e
        # shellcheck disable=SC1091
        . "$HOME/.nvm/nvm.sh" >/dev/null 2>&1
        set -e
    fi
}
agent_path

module_status() {
    local t
    resolve_inputs
    if ! have jq; then
        status_row cliproxy-hub unknown "jq is not installed"
        return 0
    fi
    if [ ! -f "$HUB_CONFIG" ] && [ ! -f "$SYNC_BIN" ]; then
        local any=""
        for t in $TOOLS; do
            have "$t" || continue
            tool_state "$t"
            [ "$ST" = no ] || any=1
        done
        if [ -z "$any" ]; then
            status_row cliproxy-hub missing "not set up (optional): $(tilde "$HUB_HOME")/cliproxy-hub.sh"
            return 0
        fi
    fi

    if [ ! -f "$HUB_CONFIG" ]; then
        status_row hub-config missing "no $(tilde "$HUB_CONFIG")"
    elif ! jq -e '(.url | type) == "string" and (.keyFile | type) == "string"' "$HUB_CONFIG" >/dev/null 2>&1; then
        status_row hub-config partial "$(tilde "$HUB_CONFIG") needs {url, keyFile}"
    else
        local stored_pi
        stored_pi="$(json_field "$HUB_CONFIG" piDir)"
        if [ "${stored_pi:-$PI_DEFAULT}" != "$PI_DIR" ]; then
            status_row hub-config partial "the scheduled sync uses pi dir $(tilde "${stored_pi:-$PI_DEFAULT}"), but PI_CODING_AGENT_DIR is $(tilde "$PI_DIR"); run cliproxy-hub.sh again"
        else
            status_row hub-config present "$(jq -r .url "$HUB_CONFIG")${stored_pi:+, pi dir $(tilde "$stored_pi")} ($(tilde "$HUB_CONFIG"))"
        fi
    fi
    if [ -z "$KEY_FILE" ]; then
        status_row hub-key missing "no key file known"
    elif key_ok "$KEY_FILE"; then
        if [ -n "$KEY_WARN" ]; then status_row hub-key partial "$KEY_WARN"; else status_row hub-key present "$(tilde "$KEY_FILE")"; fi
    else
        status_row hub-key missing "$KEY_ERR"
    fi
    if [ ! -f "$SYNC_BIN" ]; then status_row hub-sync missing "no $(tilde "$SYNC_BIN")"
    elif cmp -s "$SYNC_SRC" "$SYNC_BIN"; then status_row hub-sync present "$(tilde "$SYNC_BIN")"
    else status_row hub-sync outdated "$(tilde "$SYNC_BIN") differs from this checkout's"
    fi
    if [ -e "$HOOK_FILE.disabled" ]; then
        if [ -e "$HOOK_FILE" ]; then status_row hub-upd-hook partial "disabled by you, but $(tilde "$HOOK_FILE") is there too and upd runs it"
        else status_row hub-upd-hook skipped "disabled by you ($(tilde "$HOOK_FILE").disabled)"
        fi
    elif [ ! -f "$HOOK_FILE" ]; then status_row hub-upd-hook missing "no $(tilde "$HOOK_FILE")"
    elif ! cmp -s "$HOOK_SRC" "$HOOK_FILE"; then status_row hub-upd-hook outdated "$(tilde "$HOOK_FILE") differs from this checkout's"
    elif [ ! -x "$HOME/.local/bin/upd" ]; then status_row hub-upd-hook partial "$(tilde "$HOOK_FILE"), but no ~/.local/bin/upd to run it (ai-dev installs it)"
    else status_row hub-upd-hook present "$(tilde "$HOOK_FILE")"
    fi

    local counts="" n
    for t in pi prime-agent; do
        n="$(jq_on "$(agent_dir "$t")/models.json" -r '.providers.hub.models // [] | if type == "array" then length else 0 end' 2>/dev/null || echo 0)"
        [ "$n" = 0 ] || counts="${counts:+$counts, }$t $n"
    done
    if [ -n "$counts" ]; then status_row hub-models present "$counts"; else status_row hub-models missing "no hub model list in pi or prime-agent"; fi

    for t in $TOOLS; do
        if ! have "$t"; then status_row "hub-$t" skipped "not installed"; continue; fi
        tool_state "$t"
        case "$ST" in
            no) status_row "hub-$t" missing "hub: no, $DET" ;;
            other) status_row "hub-$t" partial "hub: $DET" ;;
            yes)
                if [ -z "$KEYF" ]; then
                    status_row "hub-$t" partial "hub: yes, but its key command is not cat <file>"
                elif key_ok "$KEYF"; then
                    status_row "hub-$t" present "hub: yes, key file ok ($(tilde "$KEYF"))"
                else
                    status_row "hub-$t" partial "hub: yes, key file not ok: $KEY_ERR"
                fi
                ;;
        esac
    done
}

# --- the real test -------------------------------------------------------------------

# Prints the HTTP status of GET /v1/models ("000": no answer). The key goes to
# curl as a header file on stdin, so it is never in argv or a variable.
hub_models_code() {
    {
        printf 'Authorization: Bearer '
        tr -d '\r\n' < "$KEY_FILE"
        printf '\n'
    } | curl -sS --max-time 15 -H @- -o "$1" -w '%{http_code}' "${HUB_URL%/}/v1/models" 2>/dev/null || true
}

check_hub() {
    local out code
    out="$(mktemp)"
    code="$(hub_models_code "$out")"
    case "$code" in
        200) log_ok "hub reachable and the key accepted: $(jq -r '.data | length' "$out" 2>/dev/null || echo "?") models" ;;
        401|403) log_error "the hub refused the key in $(tilde "$KEY_FILE") (HTTP $code): it must match the hub's access key" ;;
        000|"") log_error "no answer from $HUB_URL: check the hub is running and this machine is on its tailnet" ;;
        *) log_error "the hub answered HTTP $code to /v1/models" ;;
    esac
    rm -f "$out"
    [ "$code" = 200 ]
}

# perl's alarm stands in for timeout(1), which macOS lacks; the subshell
# swallows bash's "Alarm clock" notice when it fires (exit 142).
run_prompt() {
    local name="$1" out rc=0 last
    shift
    out="$(mktemp)"
    (
        cd "$TEST_DIR" &&
            perl -e 'alarm shift; exec @ARGV or exit 127' "$TEST_TIMEOUT" "$@" < /dev/null > "$out" 2>&1
        exit $?
    ) 2> /dev/null || rc=$?
    last="$(grep -v '^[[:space:]]*$' "$out" | tail -1 | cut -c1-160)"
    rm -f "$out"
    if [ "$rc" -eq 0 ]; then
        printf '  %s✓%s %-12s %s\n' "$C_GREEN" "$C_RESET" "$name" "$last"
        return 0
    fi
    [ "$rc" -eq 142 ] && last="no answer in ${TEST_TIMEOUT}s"
    printf '  %s✗%s %-12s exit %s: %s\n' "$C_RED" "$C_RESET" "$name" "$rc" "$last"
    return 1
}

module_interactive() {
    enabled || return 0
    [ "${CLIPROXY_HUB_TEST:-yes}" != no ] || return 0
    resolve_inputs
    [ -n "$HUB_URL" ] && [ -n "$KEY_FILE" ] && [ -f "$KEY_FILE" ] || return 0
    log_step "cliproxy-hub: test"
    if ! check_hub; then
        note "- cliproxy-hub: the hub check failed, so the agents were not tested; fix it and run $(tilde "$HUB_HOME")/cliproxy-hub.sh again"
        return 0
    fi
    local prompt="reply with just: ok" t failed="" tested=""
    TEST_DIR="$(mktemp -d)"
    log_info "one short prompt per agent CLI through the hub (up to ${TEST_TIMEOUT}s each):"
    for t in $TOOLS; do
        have "$t" || continue
        tool_state "$t"
        [ "$ST" = yes ] || continue
        tested=1
        case "$t" in
            claude) run_prompt claude claude -p "$prompt" || failed="$failed claude" ;;
            codex) run_prompt codex codex exec --skip-git-repo-check "$prompt" || failed="$failed codex" ;;
            pi) run_prompt pi pi -p "$prompt" || failed="$failed pi" ;;
            prime-agent) run_prompt prime-agent prime-agent -p "$prompt" || failed="$failed prime-agent" ;;
        esac
    done
    rm -rf "$TEST_DIR"
    [ -n "$tested" ] || log_info "no agent CLI is pointed at the hub, nothing to test"
    [ -z "$failed" ] || note "- cliproxy-hub: the test prompt failed for:$failed. Run it by hand to see why, e.g. claude -p \"reply with just: ok\""
}

# --- phases -----------------------------------------------------------------------------

enabled() { [ "${CLIPROXY_HUB_SETUP:-yes}" != no ]; }

module_plan() {
    require_user
    if [ -n "$HUB_CHAINED" ]; then
        ask_yn CLIPROXY_HUB_SETUP "Point the agent CLIs at a cliproxy-hub?" n
    fi
    enabled || return 0
    log_step "cliproxy-hub: the hub"
    plan_inputs
    local t found=""
    for t in $TOOLS; do have "$t" && found="$found $t"; done
    echo "Hub:      ${HUB_URL%/} (from $URL_SRC)"
    if paste_pending; then
        echo "Key file: $(tilde "$DEFAULT_KEY"), from the key you paste during the setup"
    else
        echo "Key file: $(tilde "$KEY_FILE") (from $KEY_SRC), used in place"
    fi
    found="${found# }"
    echo "Agents:   ${found:-none installed yet} (configured: whichever of the four are installed when the setup gets here)"
}

module_deps() {
    enabled || return 0
    if [ "$(uname -s)" = Darwin ]; then
        have jq || brew install jq
    else
        have jq || die "jq is needed: sudo apt-get install jq"
        have curl || die "curl is needed: sudo apt-get install curl"
    fi
}

module_auto() {
    enabled || return 0
    have jq || die "jq is needed"
    resolve_inputs
    valid_url "$HUB_URL" || die "no valid hub URL; run $(tilde "$HUB_HOME")/cliproxy-hub.sh again"
    HUB_URL="${HUB_URL%/}"
    log_step "cliproxy-hub: agent configs"
    if paste_pending; then paste_key; fi
    key_ok "$KEY_FILE" || die "$KEY_ERR"
    resolve_pi_dir
    write_hub_config
    install_copy "$SYNC_SRC" "$SYNC_BIN" cliproxy-hub-sync
    # upd's contract: a hook renamed to NN-name.disabled is the user turning it
    # off, and installers must not put it back.
    if [ -e "$HOOK_FILE.disabled" ]; then
        log_info "the upd hook stays off: you disabled it ($(tilde "$HOOK_FILE").disabled)"
    else
        install_copy "$HOOK_SRC" "$HOOK_FILE" "the upd hook"
    fi

    local any=""
    if have claude; then configure_claude; any=1; fi
    if have codex; then configure_codex; any=1; fi
    LIST=""; SYNC_NOTED=""
    if have pi || have prime-agent; then fetch_list; fi
    if have pi; then configure_agent pi; any=1; fi
    if have prime-agent; then configure_agent prime-agent; any=1; fi
    [ -n "$any" ] || log_warn "none of claude, codex, pi and prime-agent is installed; run cliproxy-hub.sh again after installing one"
}

module_summary() {
    enabled || return 0
    if [ -e "$HOOK_FILE.disabled" ]; then
        note "- cliproxy-hub: you disabled the upd hook, so run cliproxy-hub-sync yourself to pick up model changes. $(tilde "$HUB_HOME")/cliproxy-hub.sh --status to check, --undo to revert"
    else
        note "- cliproxy-hub: pi and prime-agent pick up model changes on every upd (hook 90-cliproxy-hub). $(tilde "$HUB_HOME")/cliproxy-hub.sh --status to check, --undo to revert"
    fi
}

# Sets UNDO_URLS and UNDO_HELPERS (one per line) and KEY_FILE. Claude's keys
# go when they hold any hub value this machine knows of, config.json's first:
# env or cliproxy-hub.json may have changed since the setup wrote them, and
# keeping only those would leave claude on the hub after the rest is gone.
undo_inputs() {
    local v nl='
'
    UNDO_URLS=""; UNDO_HELPERS=""; KEY_FILE=""
    for v in "$(json_field "$HUB_CONFIG" url)" "${CLIPROXY_HUB_URL:-}" "$(json_field "$LOCAL_JSON" url)"; do
        [ -z "$v" ] || UNDO_URLS="$UNDO_URLS${v%/}$nl"
    done
    for v in "$(json_field "$HUB_CONFIG" keyFile)" "${CLIPROXY_HUB_KEY_FILE:-}" "$(json_field "$LOCAL_JSON" keyFile)"; do
        [ -n "$v" ] || continue
        v="$(expand_path "$v")"
        [ -n "$KEY_FILE" ] || KEY_FILE="$v"
        UNDO_HELPERS="$UNDO_HELPERS$(claude_helper "$v")$nl"
    done
}

run_undo() {
    require_user
    have jq || die "jq is needed"
    undo_inputs
    resolve_pi_dir undo
    log_step "cliproxy-hub: undo"
    [ -n "$UNDO_URLS" ] || log_warn "the hub URL is unknown (no $(tilde "$HUB_CONFIG")), so claude's ANTHROPIC_BASE_URL is left"
    [ -n "$UNDO_HELPERS" ] || log_warn "the key file is unknown, so claude's apiKeyHelper is left"
    undo_claude
    undo_codex
    undo_agent pi
    undo_agent prime-agent
    local f
    for f in "$SYNC_BIN" "$HOOK_FILE" "$HUB_CONFIG"; do
        [ -e "$f" ] || continue
        rm -f "$f"
        log_ok "removed $(tilde "$f")"
    done
    rmdir "$HUB_DIR" 2>/dev/null || true
    log_info "Kept: the key file${KEY_FILE:+ $(tilde "$KEY_FILE")}, and the *$BACKUP_SUFFIX backups (each file as it was before the first change)."
    [ ! -e "$HOOK_FILE.disabled" ] || log_info "Also kept: $(tilde "$HOOK_FILE").disabled, your disabled copy of the upd hook."
}

HUB_CHAINED=""
HUB_UNDO=""
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --phase) HUB_CHAINED=1; ARGS+=("$arg") ;;
        --undo) HUB_UNDO=1 ;;
        --no-test) CLIPROXY_HUB_TEST=no; export CLIPROXY_HUB_TEST ;;
        *) ARGS+=("$arg") ;;
    esac
done

if [ -n "$HUB_UNDO" ]; then
    for arg in ${ARGS[@]+"${ARGS[@]}"}; do
        case "$arg" in
            -h|--help) module_help; exit 0 ;;
            -y|--yes) ;;
            *) die "--undo takes no other options" ;;
        esac
    done
    run_undo
    exit 0
fi

module_main ${ARGS[@]+"${ARGS[@]}"}
