#!/usr/bin/env bash
# AI development toolchain setup for macOS, bundled as a single self-extracting file.
#
# GENERATED FILE — do not edit. Change the sources in the repository's
# workstation/shared/ai-dev/ directory, then run ./build-standalone.sh to
# regenerate this.
#
# Unpacks to a temporary directory and runs the setup from there. Every flag is
# forwarded, so -y, --status, --upgrade, --force and --reset behave as usual.

set -euo pipefail

AI_DEV_TMP="$(mktemp -d)"
trap 'rm -rf "$AI_DEV_TMP"' EXIT
mkdir -p "$AI_DEV_TMP/workstation/shared/ai-dev/macos" "$AI_DEV_TMP/shared/lib" "$AI_DEV_TMP/workstation/shared/ai-dev/agent-instructions" "$AI_DEV_TMP/workstation/shared/ai-dev/claude" "$AI_DEV_TMP/workstation/shared/ai-dev/agent-settings" "$AI_DEV_TMP/workstation/shared/ai-dev/upd" "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks"

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/macos/ai-dev-setup-macos.sh" <<'AI_DEV_PAYLOAD_EOF'
#!/usr/bin/env bash
# Bootstraps a Mac with the AI coding-agent toolchain — the macOS counterpart of
# ../ai-dev-setup.sh. Homebrew instead of apt, zsh (~/.zshrc) instead of bash.
#
# Detection-driven: a preflight pass surveys the machine, prints what is already
# present and what it will install, and only then acts. Re-running on a finished
# machine does nothing. A crash mid-run is resumable — progress is recorded, and
# the record is deleted once everything succeeds.
#
# This script only ever INSTALLS what is missing; it never updates what is
# already there. Updating is `upd`'s job, which a LaunchAgent runs daily at
# 09:00. After a successful run it offers to set up the agent skills (workstation/shared/skills/skills.sh).
#
#   ./ai-dev-setup-macos.sh                     survey, show the plan, ask, then install
#   ./ai-dev-setup-macos.sh -y                  same, without the confirmation prompt
#   ./ai-dev-setup-macos.sh --upgrade           also run brew update && brew upgrade
#   ./ai-dev-setup-macos.sh --status            survey only, change nothing
#   ./ai-dev-setup-macos.sh --force             reinstall everything, ignoring detection
#   ./ai-dev-setup-macos.sh --reset             discard a crashed run's saved progress
#   ./ai-dev-setup-macos.sh --no-skills         don't offer the agent skills at the end
#
# Versions float to latest by default. Pin by editing the two lines below, or
# per-run:  NODE_VERSION=25.2.1 NVM_VERSION=v0.40.7 ./ai-dev-setup-macos.sh
#
# Written for the bash 3.2 that macOS ships: no associative arrays, and no
# `set -u`, because 3.2 treats "${empty_array[@]}" as an unbound variable.

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
INSTRUCTIONS_DIR="${SCRIPT_DIR}/../agent-instructions"

NODE_VERSION="${NODE_VERSION:-node}"   # "node" = latest release; or "24", "25.2.1", "--lts"
NVM_VERSION="${NVM_VERSION:-}"         # empty = resolve nvm's latest tag; or "v0.40.7"

ZSHRC="$HOME/.zshrc"
ZPROFILE="$HOME/.zprofile"

# "name|full definition line". Merged in one at a time: an alias already defined
# in ~/.zshrc is left exactly as the device has it, never rewritten.
ALIAS_DEFS=(
    'cc|alias cc="claude --dangerously-skip-permissions"'
    'aa|alias aa="agy --dangerously-skip-permissions"'
    'pa|alias pa="prime-agent"'
    'dc|alias dc="docker compose"'
    'jj|alias jj="just"'
)
# upd used to be one of the aliases above, inside the aliases marker block; it
# is now a command, and any alias of that name would shadow it. So every upd
# alias line goes, hand-edited ones too; the markers stay.
UPD_ALIAS_RE='^[[:space:]]*alias[[:space:]]+upd='

# Project navigation (cdp): install and fallback copy live in the shared helper,
# which the projects module uses too. A lone copy of this script has no helper;
# detect_project_navigator reports that below.
PN_LIB="${SCRIPT_DIR}/../../../../shared/lib/project-navigator-lib.sh"
if [ -f "$PN_LIB" ]; then
    # shellcheck source=../../../../shared/lib/project-navigator-lib.sh
    . "$PN_LIB"
    pn_init zsh
fi

# Shared with the Linux script.
INSTRUCTION_FILES=(
    "CLAUDE.md|$HOME/.claude/CLAUDE.md"
    "AGENTS.md|$HOME/.codex/AGENTS.md"
    "GEMINI.md|$HOME/.gemini/GEMINI.md"
)

# Shared with the Linux script. The script is overwritten whenever it differs
# from the tracked copy; the settings entry is only added when settings.json has
# no statusLine at all, so a device's own status line is never replaced.
STATUSLINE_SRC="${SCRIPT_DIR}/../claude/statusline-command.sh"
STATUSLINE_FILE="$HOME/.claude/statusline-command.sh"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"

# Defaults merged into each agent's own settings. Only settings chosen on
# purpose; model and effort stay out because they change too often.
CLAUDE_DEFAULTS="${SCRIPT_DIR}/../agent-settings/claude-settings.json"
CODEX_DEFAULTS="${SCRIPT_DIR}/../agent-settings/codex-config.toml"
CODEX_CONFIG="$HOME/.codex/config.toml"
PI_DEFAULTS="${SCRIPT_DIR}/../agent-settings/pi-settings.json"
PI_SETTINGS="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/settings.json"

# The updater, shared with the Linux setup: a runner plus one hook per agent
# CLI. A command, not an alias, so the LaunchAgent can run it: launchd reads no
# ~/.zshrc. Hardcoded to 09:00 daily; launchd runs a missed slot on wake.
UPD_SRC="${SCRIPT_DIR}/../upd/upd.sh"
UPD_HOOKS_SRC="${SCRIPT_DIR}/../upd/hooks"
UPD_FILE="$HOME/.local/bin/upd"
UPD_D="$HOME/.config/upd.d"
UPD_LABEL="local.ai-dev.upd"
UPD_PLIST="$HOME/Library/LaunchAgents/${UPD_LABEL}.plist"
UPD_LOG="$HOME/Library/Logs/upd.log"

# All of the above, and the project navigator, read files that sit beside this
# script in a checkout or in the standalone bundle. A lone copy of this script
# has none of them, and the survey says so rather than reporting the step as done.
NO_SOURCES="source files missing — run ai-dev-setup-macos-standalone.sh or a checkout"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/new-device-setup"
STATE_FILE="${STATE_DIR}/in-progress"
LOG_FILE="${STATE_DIR}/setup.log"

# Guards the blocks appended to ~/.zshrc, so the script cannot duplicate them
# even if its saved progress is lost.
MARKER_BEGIN="# >>> new-device-setup >>>"
MARKER_END="# <<< new-device-setup <<<"

# "marketplace repo|plugin id" for the lsp step. The claude-lsp-plugins ones run
# each project's own TypeScript 7 and .venv; their servers come from bun.
LSP_PLUGINS=(
    'CGYCGY/claude-lsp-plugins|tsgo-lsp@claude-lsp-plugins'
    'CGYCGY/claude-lsp-plugins|pyright-venv-lsp@claude-lsp-plugins'
    # sourcekit-lsp ships with the Command Line Tools, which the homebrew step installs.
    'anthropics/claude-plugins-official|swift-lsp@claude-plugins-official'
)

STEPS=(homebrew nvm node bun shell-path claude codex pi prime-agent herdr agy npm-allow-scripts agent-browser lsp agent-instructions claude-statusline agent-settings aliases upd upd-hooks upd-alias upd-schedule project-navigator)

OPT_YES=0; OPT_UPGRADE=0; OPT_FORCE=0; OPT_STATUS=0; OPT_SKILLS=1

#############################################
# OUTPUT
#############################################

if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_RED=$'\033[0;31m'; C_GREEN=$'\033[0;32m'
    C_YELLOW=$'\033[0;33m'; C_CYAN=$'\033[0;36m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'
else
    C_RESET=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_CYAN=""; C_DIM=""; C_BOLD=""
fi

log_info()  { echo "${C_CYAN}[ .. ]${C_RESET} $*"; }
log_ok()    { echo "${C_GREEN}[ ok ]${C_RESET} $*"; }
log_warn()  { echo "${C_YELLOW}[warn]${C_RESET} $*"; }
log_error() { echo "${C_RED}[fail]${C_RESET} $*" >&2; }

have() { command -v "$1" >/dev/null 2>&1; }

# One timestamped copy per run, before this script changes an existing user file.
backup_once() {
    local f="$1"
    [ -f "$f" ] || return 0
    local b="${f}.backup.$(date +%Y%m%d_%H%M%S)"
    [ -f "$b" ] || cp "$f" "$b"
    log_warn "backed up $(basename "$f") -> $(basename "$b")"
}

# Vendor installers are saved to a file before running, never piped: macOS
# curl (LibreSSL) drops connections now and then, and a pipe would hand the
# shell a truncated script instead of failing.
fetch() {
    curl -fsSL --retry 3 --retry-delay 2 "$1" -o "$2"
}

run_installer() {
    local url="$1" shell="$2" tmp rc=0
    tmp="$(mktemp)"
    fetch "$url" "$tmp" || { rm -f "$tmp"; return 1; }
    "$shell" "$tmp" || rc=$?
    rm -f "$tmp"
    return "$rc"
}

load_brew() {
    local b
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -x "$b" ]; then eval "$("$b" shellenv)"; return 0; fi
    done
    return 1
}

load_nvm() {
    export NVM_DIR="$HOME/.nvm"
    # shellcheck disable=SC1091
    [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
    return 0
}

# macOS has no timeout(1); perl ships with the OS and alarm() does the job.
with_timeout() {
    local secs="$1"; shift
    perl -e 'alarm shift; exec @ARGV or exit 127' "$secs" "$@"
}

# macOS has no setsid(1) either. Forks, detaches the child into a new session —
# so it has no controlling terminal and /dev/tty cannot be opened — and waits.
without_tty() {
    perl -MPOSIX -e '
        my $pid = fork; die "fork: $!" unless defined $pid;
        if ($pid) { waitpid($pid, 0); exit($? >> 8) }
        POSIX::setsid(); exec @ARGV or die "exec: $!"' "$@"
}

tool_version() { with_timeout 10 "$1" --version 2>/dev/null | head -1 | tr -d '\r'; }

#############################################
# DETECTION
#   Each detect_* sets DETAIL and returns 0 when the component is already set up.
#   No network, no side effects — safe to run on any machine at any time.
#############################################

DETAIL=""
MISSING_ALIASES=()

# Homebrew's installer also installs the Xcode Command Line Tools (git, make,
# compilers) when they are missing, so the two are one step.
detect_homebrew() {
    if load_brew; then
        DETAIL="$(brew --version 2>/dev/null | head -1)"
        xcode-select -p >/dev/null 2>&1 || { DETAIL="${DETAIL}, no Command Line Tools"; return 1; }
        return 0
    fi
    DETAIL="will install Homebrew (+ Command Line Tools)"
    return 1
}

detect_nvm() {
    if [ -s "$HOME/.nvm/nvm.sh" ]; then
        DETAIL="$HOME/.nvm"
        return 0
    fi
    DETAIL="will install $( [ -n "$NVM_VERSION" ] && echo "$NVM_VERSION" || echo "latest tag" )"
    return 1
}

detect_node() {
    load_nvm
    if have node; then
        DETAIL="$(node --version 2>/dev/null)"
        return 0
    fi
    DETAIL="will install ${NODE_VERSION} via nvm"
    return 1
}

detect_bun() {
    if have bun; then
        DETAIL="$(bun --version 2>/dev/null)"
        return 0
    fi
    DETAIL="will brew install bun"
    return 1
}

# Also accepts a hand-configured ~/.zshrc: what matters is that the three paths
# are exported, not that this script was the one to write them.
detect_shell_path() {
    if grep -qF "$MARKER_BEGIN" "$ZSHRC" 2>/dev/null; then
        DETAIL="block present in ~/.zshrc"
        return 0
    fi
    if grep -q 'NVM_DIR' "$ZSHRC" 2>/dev/null \
       && grep -q 'BUN_INSTALL' "$ZSHRC" 2>/dev/null \
       && grep -q '\.local/bin' "$ZSHRC" 2>/dev/null; then
        DETAIL="already configured by hand in ~/.zshrc"
        return 0
    fi
    DETAIL="will append PATH block to ~/.zshrc"
    return 1
}

detect_aliases() {
    MISSING_ALIASES=()
    local entry name
    for entry in "${ALIAS_DEFS[@]}"; do
        name="${entry%%|*}"
        grep -qE "^[[:space:]]*alias[[:space:]]+${name}=" "$ZSHRC" 2>/dev/null \
            || MISSING_ALIASES+=("$entry")
    done
    if [ ${#MISSING_ALIASES[@]} -eq 0 ]; then
        DETAIL="all ${#ALIAS_DEFS[@]} present"
        return 0
    fi
    local names=""
    for entry in "${MISSING_ALIASES[@]}"; do names+="${entry%%|*} "; done
    DETAIL="will add: ${names% }"
    return 1
}

detect_upd_alias() {
    if grep -qE "$UPD_ALIAS_RE" "$ZSHRC" 2>/dev/null; then
        DETAIL="will remove the upd alias from ~/.zshrc (it shadows ~/.local/bin/upd)"
        return 1
    fi
    DETAIL="no upd alias in ~/.zshrc"
    return 0
}

# The six tools all detect the same way: on PATH or not.
detect_tool() {
    if have "$1"; then
        DETAIL="$(tool_version "$1")"
        [ -n "$DETAIL" ] || DETAIL="installed"
        return 0
    fi
    DETAIL="not on PATH"
    return 1
}

detect_claude()      { detect_tool claude; }
detect_codex()       { detect_tool codex; }
detect_pi()          { detect_tool pi; }
detect_prime_agent() { detect_tool prime-agent; }
detect_herdr()       { detect_tool herdr; }
detect_agy()         { detect_tool agy; }

# The CLI drives nothing on its own: Chrome for Testing is a separate per-user
# download under ~/.agent-browser/browsers, so a CLI without it counts as absent.
detect_agent_browser() {
    if ! have agent-browser; then
        DETAIL="not on PATH"
        return 1
    fi
    DETAIL="$(tool_version agent-browser)"
    [ -n "$DETAIL" ] || DETAIL="installed"
    if ! compgen -G "$HOME/.agent-browser/browsers/*" >/dev/null; then
        DETAIL="${DETAIL}, no browser binaries"
        return 1
    fi
}

# Language servers for Claude Code: the plugins only point it at server commands,
# so both halves are needed. typescript must be 7+ (it carries the server), which
# a fresh install always is; upd's 80-lsp keeps it there.
lsp_servers_present() {
    local bin
    have bun && bin="$(bun pm bin -g 2>/dev/null)" \
        && [ -x "$bin/tsc" ] && [ -x "$bin/pyright-langserver" ]
}

# Prints the LSP_PLUGINS ids not installed, one per line. Without claude or jq
# nothing can be checked, so all count as missing; installing is idempotent.
missing_lsp_plugins() {
    local installed="" entry
    have claude && have jq \
        && installed="$(claude plugin list --json 2>/dev/null | jq -r '.[].id' 2>/dev/null)"
    for entry in "${LSP_PLUGINS[@]}"; do
        grep -qxF "${entry#*|}" <<< "$installed" || echo "${entry#*|}"
    done
}

detect_lsp() {
    local missing=""
    lsp_servers_present || missing="typescript, pyright, "
    missing+="$(missing_lsp_plugins | tr '\n' ' ' | sed 's/ $//; s/ /, /g')"
    if [ -z "$missing" ]; then
        DETAIL="servers and plugins installed"
        return 0
    fi
    DETAIL="will install ${missing%, }"
    return 1
}

detect_agent_instructions() {
    if [ ! -d "$INSTRUCTIONS_DIR" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    local entry filename target pending=""
    for entry in "${INSTRUCTION_FILES[@]}"; do
        filename="${entry%%|*}"
        target="${entry#*|}"
        cmp -s "$INSTRUCTIONS_DIR/$filename" "$target" 2>/dev/null || pending+="$filename "
    done
    if [ -z "$pending" ]; then
        DETAIL="all ${#INSTRUCTION_FILES[@]} files match"
        return 0
    fi
    DETAIL="will install/update: ${pending% }"
    return 1
}

detect_upd() {
    if [ ! -f "$UPD_SRC" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    if cmp -s "$UPD_SRC" "$UPD_FILE" 2>/dev/null; then
        DETAIL="matches the tracked runner"
        return 0
    fi
    DETAIL="will install/update the runner in ~/.local/bin"
    return 1
}

# Prints the tracked hooks that are missing, outdated or not executable in
# ~/.config/upd.d, one file name per line. A hook with an NN-name.disabled copy
# beside it was turned off by the user and is never put back.
pending_upd_hooks() {
    local src h
    for src in "$UPD_HOOKS_SRC"/[0-9][0-9]-*; do
        [ -f "$src" ] || continue
        h="${src##*/}"
        [ -e "$UPD_D/$h.disabled" ] && continue
        if ! cmp -s "$src" "$UPD_D/$h" 2>/dev/null || [ ! -x "$UPD_D/$h" ]; then
            echo "$h"
        fi
    done
}

detect_upd_hooks() {
    if [ ! -d "$UPD_HOOKS_SRC" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    local pending disabled="" src
    pending="$(pending_upd_hooks | tr '\n' ' ')"
    for src in "$UPD_HOOKS_SRC"/[0-9][0-9]-*; do
        [ -e "$UPD_D/${src##*/}.disabled" ] && disabled="${disabled} ${src##*/}"
    done
    if [ -z "$pending" ]; then
        DETAIL="all hooks in ~/.config/upd.d match"
        [ -n "$disabled" ] && DETAIL="${DETAIL}; disabled by you:${disabled}"
        return 0
    fi
    DETAIL="will install/update: ${pending% }"
    return 1
}

upd_plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${UPD_LABEL}</string>
  <key>ProgramArguments</key>
  <array><string>${UPD_FILE}</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>${UPD_LOG}</string>
  <key>StandardErrorPath</key><string>${UPD_LOG}</string>
</dict>
</plist>
EOF
}

detect_upd_schedule() {
    if [ ! -f "$UPD_SRC" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    if upd_plist | cmp -s - "$UPD_PLIST" 2>/dev/null \
       && launchctl print "gui/$(id -u)/${UPD_LABEL}" >/dev/null 2>&1; then
        DETAIL="daily 09:00, loaded"
        return 0
    fi
    DETAIL="will install and load the 09:00 LaunchAgent"
    return 1
}

# Grep, not jq: jq may not be installed until this step runs.
SL_NEED_FILE=0
SL_NEED_SETTING=0

detect_claude_statusline() {
    if [ ! -f "$STATUSLINE_SRC" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    SL_NEED_FILE=0; SL_NEED_SETTING=0
    cmp -s "$STATUSLINE_SRC" "$STATUSLINE_FILE" 2>/dev/null || SL_NEED_FILE=1
    grep -q '"statusLine"' "$CLAUDE_SETTINGS" 2>/dev/null || SL_NEED_SETTING=1

    if [ "$SL_NEED_FILE" -eq 0 ] && [ "$SL_NEED_SETTING" -eq 0 ]; then
        DETAIL="script matches, statusLine set"
        return 0
    fi
    local what=""
    [ "$SL_NEED_FILE" -eq 1 ]    && what+="install/update the script, "
    [ "$SL_NEED_SETTING" -eq 1 ] && what+="add statusLine to settings.json"
    DETAIL="will ${what%, }"
    return 1
}

# npm 11 skips install scripts of global packages not on this list, and
# agent-browser's sets up its native binary. Comma-separated.
detect_npm_allow_scripts() {
    load_nvm
    if ! have npm; then
        DETAIL="will allow agent-browser's install script"
        return 1
    fi
    if ! npm config ls -l 2>/dev/null | grep -q '^allow-scripts '; then
        # Older npm 11 (e.g. 11.6) has no such option and runs every install
        # script anyway; `npm config set` would fail on it.
        DETAIL="npm $(npm --version 2>/dev/null) runs install scripts without it"
        return 0
    fi
    case ",$(npm config get allow-scripts 2>/dev/null | tr -d ' ')," in
        *,agent-browser,*) DETAIL="agent-browser allowed"; return 0 ;;
    esac
    DETAIL="will add agent-browser to npm allow-scripts"
    return 1
}

# Line-based merge of the tracked Codex defaults into ~/.codex/config.toml,
# printed to stdout: no TOML writer can be assumed on a fresh device. Our keys
# replace the device's (a multi-line array value is replaced whole), missing
# keys go at the end of their table, missing tables at the end of the file,
# and every other line — tables Codex adds itself included — is left as is.
merge_codex_config() {
    local target="$2"
    [ -f "$target" ] || target=/dev/null
    awk '
        function key_of(s) {
            if (s !~ /^[ \t]*[A-Za-z0-9_-]+[ \t]*=/) return ""
            sub(/^[ \t]*/, "", s); sub(/[ \t]*=.*/, "", s); return s
        }
        function table_of(s) {
            sub(/^[ \t]*\[+[ \t]*/, "", s); sub(/[ \t]*\]+[ \t]*(#.*)?$/, "", s); return s
        }
        function is_header(s) { return s ~ /^[ \t]*\[/ }
        NR == FNR {
            if (is_header($0)) { tbl = table_of($0); if (!(tbl in seen)) { seen[tbl] = 1; tbls[++ntbl] = tbl }; next }
            k = key_of($0); if (k == "") next
            if (!(tbl in seen)) { seen[tbl] = 1; tbls[++ntbl] = tbl }
            def[tbl, k] = $0; order[tbl, ++nk[tbl]] = k
            next
        }
        FNR == 1 { tbl = "" }
        {
            line[++n] = $0
            if (skipping) { drop[n] = 1; if ($0 ~ /\]/) skipping = 0; next }
            if (is_header($0)) { tbl = table_of($0); has[tbl] = 1; anchor[tbl] = n; next }
            k = key_of($0); if (k == "") next
            anchor[tbl] = n
            if ((tbl, k) in def) {
                line[n] = def[tbl, k]; done[tbl, k] = 1
                v = $0; sub(/^[^=]*=[ \t]*/, "", v)
                if (v ~ /^\[/ && v !~ /\]/) skipping = 1
            }
        }
        END {
            for (i = 1; i <= ntbl; i++) {
                t = tbls[i]; pend[t] = ""
                for (j = 1; j <= nk[t]; j++) { k = order[t, j]; if (!((t, k) in done)) pend[t] = pend[t] def[t, k] "\n" }
            }
            if (pend[""] != "" && !("" in anchor)) { printf "%s", pend[""]; if (n > 0) print "" }
            for (i = 1; i <= n; i++) {
                if (!(i in drop)) print line[i]
                for (t in anchor) if (anchor[t] == i && pend[t] != "") printf "%s", pend[t]
            }
            for (i = 1; i <= ntbl; i++) {
                t = tbls[i]
                if (t != "" && !(t in has) && pend[t] != "") printf "\n[%s]\n%s", t, pend[t]
            }
        }
    ' "$1" "$target"
}

AS_NEED_CLAUDE=0
AS_NEED_CODEX=0
AS_NEED_PI=0

# True when merging the JSON defaults $1 into $2 would change nothing. Without
# jq this can't be checked, so it counts as pending; the merge is a no-op then.
json_defaults_set() {
    have jq && [ -s "$2" ] && jq -e --slurpfile d "$1" '. == (. * $d[0])' "$2" >/dev/null 2>&1
}

# Present when merging the defaults in would change nothing.
detect_agent_settings() {
    if [ ! -f "$CLAUDE_DEFAULTS" ] || [ ! -f "$CODEX_DEFAULTS" ] || [ ! -f "$PI_DEFAULTS" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    AS_NEED_CLAUDE=0; AS_NEED_CODEX=0; AS_NEED_PI=0
    json_defaults_set "$CLAUDE_DEFAULTS" "$CLAUDE_SETTINGS" || AS_NEED_CLAUDE=1
    json_defaults_set "$PI_DEFAULTS" "$PI_SETTINGS" || AS_NEED_PI=1
    merge_codex_config "$CODEX_DEFAULTS" "$CODEX_CONFIG" | cmp -s - "$CODEX_CONFIG" 2>/dev/null || AS_NEED_CODEX=1

    if [ "$AS_NEED_CLAUDE" -eq 0 ] && [ "$AS_NEED_CODEX" -eq 0 ] && [ "$AS_NEED_PI" -eq 0 ]; then
        DETAIL="Claude, Codex and pi defaults set"
        return 0
    fi
    local what=""
    [ "$AS_NEED_CLAUDE" -eq 1 ] && what+="Claude settings.json, "
    [ "$AS_NEED_CODEX" -eq 1 ]  && what+="Codex config.toml, "
    [ "$AS_NEED_PI" -eq 1 ]     && what+="pi settings.json"
    DETAIL="will merge defaults into ${what%, }"
    return 1
}

detect_project_navigator() {
    if [ ! -f "$PN_LIB" ]; then
        DETAIL="$NO_SOURCES"
        return 2
    fi
    if pn_detect; then
        DETAIL="cdp ready, $(pn_count) project(s) registered"
        return 0
    fi
    local what=""
    [ "$PN_NEED_FILE" -eq 1 ]   && what+="install $PN_SHOW "
    [ "$PN_NEED_SOURCE" -eq 1 ] && what+="source it from $PN_RC_SHOW"
    DETAIL="will ${what% }"
    return 1
}

#############################################
# INSTALLERS
#############################################

# NONINTERACTIVE skips Homebrew's "press RETURN" pause (the survey confirmation
# already covered that) but also makes it use `sudo -n`, which fails rather than
# asking for a password, so the password is asked for and cached up front.
install_homebrew() {
    if ! load_brew; then
        sudo -v
        NONINTERACTIVE=1 run_installer https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh bash
        load_brew
    fi
    if ! xcode-select -p >/dev/null 2>&1; then
        log_warn "Command Line Tools missing — run 'xcode-select --install', finish the dialog, then re-run"
        return 1
    fi
    # Login shells get brew on PATH. Apple Silicon needs this; Intel's
    # /usr/local/bin is already on the default PATH, where it is harmless.
    if ! grep -q 'brew shellenv' "$ZPROFILE" 2>/dev/null; then
        backup_once "$ZPROFILE"
        printf '\neval "$(%s shellenv zsh)"\n' "$(command -v brew)" >> "$ZPROFILE"
        log_ok "added brew shellenv to ~/.zprofile"
    fi
}

# Falls back to master when the GitHub API is unreachable or rate-limited,
# so an anonymous API hiccup cannot fail the whole run.
resolve_nvm_ref() {
    if [ -n "$NVM_VERSION" ]; then echo "$NVM_VERSION"; return; fi
    local tag
    tag=$(curl -fsS --max-time 10 https://api.github.com/repos/nvm-sh/nvm/releases/latest 2>/dev/null \
          | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1) || true
    if [ -n "${tag:-}" ]; then echo "$tag"; else echo "master"; fi
}

# PROFILE=/dev/null stops nvm's installer editing ~/.zshrc; shell-path owns that.
install_nvm() {
    local ref
    ref="$(resolve_nvm_ref)"
    log_info "installing nvm ${ref}"
    PROFILE=/dev/null run_installer "https://raw.githubusercontent.com/nvm-sh/nvm/${ref}/install.sh" bash
}

install_node() {
    load_nvm
    nvm install "$NODE_VERSION"
    nvm alias default "$NODE_VERSION"
    nvm use default
}

# The runtime comes from Homebrew so `brew upgrade` keeps it current; global
# packages (pi) still land in ~/.bun/bin, which shell-path puts on PATH.
install_bun() {
    load_brew
    brew install bun
}

install_shell_path() {
    mkdir -p "$HOME/.local/bin"
    backup_once "$ZSHRC"
    cat >> "$ZSHRC" <<EOF

${MARKER_BEGIN}
export PATH="\$HOME/.local/bin:\$PATH"

export NVM_DIR="\$HOME/.nvm"
[ -s "\$NVM_DIR/nvm.sh" ] && \\. "\$NVM_DIR/nvm.sh"
[ -s "\$NVM_DIR/bash_completion" ] && \\. "\$NVM_DIR/bash_completion"

export BUN_INSTALL="\$HOME/.bun"
export PATH="\$BUN_INSTALL/bin:\$PATH"
${MARKER_END}
EOF
}

install_claude()      { run_installer https://claude.ai/install.sh bash; }
install_codex()       { load_nvm; npm i -g @openai/codex; }
install_pi()          { bun add -g @earendil-works/pi-coding-agent; }

# Prime Intellect's installer asks up to three times (install, prepare the Python
# runtime, and native-binary install) and reads its answers from /dev/tty, so
# neither a pipe nor `yes |` can answer them. Every prompt defaults to yes, and
# when no terminal can be opened each one proceeds as if yes was pressed. So the
# installer runs detached from the terminal (without_tty), which is the same as
# answering yes to everything. The env vars answer the two prompts that have
# overrides. The survey confirmation above is this script's consent point.
# Node must already be on PATH: with none, the installer would offer to install
# its own, and that prompt has no unattended default.
install_prime_agent() {
    load_nvm
    local installer rc=0
    installer="$(mktemp)"
    fetch https://app.primeintellect.ai/prime-agent/install.sh "$installer"
    PRIME_AGENT_INSTALLER_NONINTERACTIVE=1 PRIME_AGENT_BOOTSTRAP_KERNEL_ON_INSTALL=1 \
        without_tty sh "$installer" < /dev/null || rc=$?
    rm -f "$installer"
    return "$rc"
}

install_herdr()       { run_installer https://herdr.dev/install.sh sh; }

# `agy install` is skipped on purpose: the curl installer already puts agy in
# ~/.local/bin, and `agy install` would add a second PATH line to ~/.zprofile.
install_agy()         { run_installer https://antigravity.google/cli/install.sh bash; }

# No --with-deps on macOS: Chrome for Testing needs no extra system libraries.
install_agent_browser() {
    load_nvm
    npm i -g agent-browser
    hash -r
    agent-browser install
}

install_lsp() {
    bun add -g typescript@latest pyright
    local entry
    for entry in "${LSP_PLUGINS[@]}"; do
        claude plugin marketplace add "${entry%%|*}"
        claude plugin install "${entry#*|}"
    done
}

install_agent_instructions() {
    local entry filename target
    for entry in "${INSTRUCTION_FILES[@]}"; do
        filename="${entry%%|*}"
        target="${entry#*|}"
        if ! cmp -s "$INSTRUCTIONS_DIR/$filename" "$target" 2>/dev/null; then
            backup_once "$target"
            mkdir -p "$(dirname "$target")"
            install -m 0644 "$INSTRUCTIONS_DIR/$filename" "$target"
            log_ok "installed $filename -> $target"
        fi
    done
}

# macOS 15 ships /usr/bin/jq; older releases do not, and the status line runs
# jq on every render, so brew fills the gap.
install_claude_statusline() {
    if ! have jq; then
        load_brew && brew install jq
    fi
    mkdir -p "$(dirname "$STATUSLINE_FILE")"
    if [ "$SL_NEED_FILE" -eq 1 ]; then
        backup_once "$STATUSLINE_FILE"
        install -m 0755 "$STATUSLINE_SRC" "$STATUSLINE_FILE"
        log_ok "installed statusline-command.sh -> $STATUSLINE_FILE"
    fi
    if [ "$SL_NEED_SETTING" -eq 1 ]; then
        local cmd="bash $STATUSLINE_FILE" tmp
        tmp="$(mktemp)"
        if [ -s "$CLAUDE_SETTINGS" ]; then
            backup_once "$CLAUDE_SETTINGS"
            jq --arg cmd "$cmd" '.statusLine = {type: "command", command: $cmd, padding: 0}' \
                "$CLAUDE_SETTINGS" > "$tmp" \
                || { rm -f "$tmp"; log_error "$CLAUDE_SETTINGS is not valid JSON — left untouched"; return 1; }
        else
            jq -n --arg cmd "$cmd" '{statusLine: {type: "command", command: $cmd, padding: 0}}' > "$tmp"
        fi
        mv "$tmp" "$CLAUDE_SETTINGS"
        log_ok "statusLine added to $CLAUDE_SETTINGS"
    fi
}

install_npm_allow_scripts() {
    load_nvm
    local cur
    cur="$(npm config get allow-scripts --location=user 2>/dev/null | tr -d ' ')"
    case ",$cur," in *,agent-browser,*) return 0 ;; esac
    backup_once "$HOME/.npmrc"
    npm config set "allow-scripts=${cur:+$cur,}agent-browser" --location=user
    log_ok "npm allow-scripts: ${cur:+$cur,}agent-browser"
}

# Our keys win; every other key the device has stays. Written with cat, not
# mv, so the file keeps its permissions. $1 defaults, $2 target, $3 agent name.
merge_json_defaults() {
    local tmp
    tmp="$(mktemp)"
    if [ -s "$2" ]; then
        jq --slurpfile d "$1" '. * $d[0]' "$2" > "$tmp" \
            || { rm -f "$tmp"; log_error "$2 is not valid JSON — left untouched"; return 1; }
    else
        jq . "$1" > "$tmp"
    fi
    if ! cmp -s "$tmp" "$2"; then
        backup_once "$2"
        mkdir -p "$(dirname "$2")"
        cat "$tmp" > "$2"
        log_ok "merged $3 defaults into $2"
    fi
    rm -f "$tmp"
}

install_agent_settings() {
    have jq || { load_brew && brew install jq; }
    merge_json_defaults "$CLAUDE_DEFAULTS" "$CLAUDE_SETTINGS" Claude || return 1
    merge_json_defaults "$PI_DEFAULTS" "$PI_SETTINGS" pi || return 1

    local tmp
    tmp="$(mktemp)"
    merge_codex_config "$CODEX_DEFAULTS" "$CODEX_CONFIG" > "$tmp"
    if ! cmp -s "$tmp" "$CODEX_CONFIG"; then
        backup_once "$CODEX_CONFIG"
        mkdir -p "$(dirname "$CODEX_CONFIG")"
        cat "$tmp" > "$CODEX_CONFIG"
        log_ok "merged Codex defaults into $CODEX_CONFIG"
    fi
    rm -f "$tmp"
}

# Populate the registry with `cdp add <name>` or the projects module.
install_project_navigator() { pn_install; }

install_upd() {
    mkdir -p "$(dirname "$UPD_FILE")"
    install -m 0755 "$UPD_SRC" "$UPD_FILE"
    log_ok "installed upd -> $UPD_FILE"
}

# The bundle unpacks its files without the x bit, so the mode is set here.
install_upd_hooks() {
    local h
    mkdir -p "$UPD_D"
    for h in $(pending_upd_hooks); do
        install -m 0755 "$UPD_HOOKS_SRC/$h" "$UPD_D/$h"
        log_ok "installed upd hook $h -> $UPD_D"
    done
}

# bootstrap refuses a label that is already loaded, so unload any old copy first.
install_upd_schedule() {
    local domain="gui/$(id -u)"
    mkdir -p "$(dirname "$UPD_PLIST")" "$(dirname "$UPD_LOG")"
    upd_plist > "$UPD_PLIST"
    launchctl bootout "${domain}/${UPD_LABEL}" 2>/dev/null || true
    launchctl bootstrap "$domain" "$UPD_PLIST"
    log_ok "upd scheduled daily at 09:00 ($UPD_PLIST), log at $UPD_LOG"
}

# Self-contained rather than reading detect_upd_alias's result: --force skips detection.
install_upd_alias() {
    local tmp
    grep -qE "$UPD_ALIAS_RE" "$ZSHRC" 2>/dev/null || return 0
    backup_once "$ZSHRC"
    log_ok "removing from ~/.zshrc:"
    grep -E "$UPD_ALIAS_RE" "$ZSHRC" | sed 's/^/         /'
    tmp="$(mktemp)"
    # grep -v exits 1 when the alias was the file's only line.
    grep -vE "$UPD_ALIAS_RE" "$ZSHRC" > "$tmp" || true
    cat "$tmp" > "$ZSHRC"
    rm -f "$tmp"
    log_ok "removed; open a new shell (or run: unalias upd) to use ~/.local/bin/upd"
}

install_aliases() {
    backup_once "$ZSHRC"
    local entry
    {
        echo
        echo "# >>> new-device-setup: aliases >>>"
        for entry in "${MISSING_ALIASES[@]}"; do
            echo "${entry#*|}"
        done
        echo "# <<< new-device-setup: aliases <<<"
    } >> "$ZSHRC"
    log_ok "merged ${#MISSING_ALIASES[@]} alias(es); existing ones left untouched"
}

#############################################
# PLAN
#############################################

survey() {
    PLAN=()
    echo
    echo "${C_BOLD}Survey${C_RESET} ($(sw_vers -productName 2>/dev/null) $(sw_vers -productVersion 2>/dev/null), $(uname -m))"
    printf '  %-18s %-9s %s\n' "COMPONENT" "STATUS" "DETAIL"
    local s fn rc
    for s in "${STEPS[@]}"; do
        fn="detect_${s//-/_}"
        DETAIL=""
        # Always run the detector, even under --force: aliases and
        # project-navigator read what it finds (MISSING_ALIASES, PN_NEED_*) to
        # know what to write. Exit 2 means the step cannot run from here.
        rc=0; "$fn" || rc=$?
        if [ "$rc" -eq 2 ]; then
            printf '  %-18s %b%-9s%b %s\n' "$s" "$C_YELLOW" "skipped" "$C_RESET" "$DETAIL"
        elif [ "$OPT_FORCE" -eq 1 ]; then
            PLAN+=("$s")
            printf '  %-18s %b%-9s%b %s\n' "$s" "$C_YELLOW" "forced" "$C_RESET" "reinstall requested"
        elif [ "$rc" -eq 0 ]; then
            printf '  %-18s %b%-9s%b %s%s%s\n' "$s" "$C_GREEN" "present" "$C_RESET" "$C_DIM" "$DETAIL" "$C_RESET"
        else
            PLAN+=("$s")
            printf '  %-18s %b%-9s%b %s\n' "$s" "$C_YELLOW" "install" "$C_RESET" "$DETAIL"
        fi
    done
    echo
}

confirm() {
    [ "$OPT_YES" -eq 1 ] && return 0
    local ans prompt="Install the ${#PLAN[@]} component(s) above? [y/N] "
    # Piped into bash (curl ... | bash) stdin carries the script itself, so the
    # answer has to come from the terminal directly.
    if [ -t 0 ]; then
        read -r -p "$prompt" ans
    elif ( : < /dev/tty ) 2>/dev/null; then
        read -r -p "$prompt" ans < /dev/tty
    else
        log_error "no terminal to prompt on — re-run with -y to proceed unattended"
        exit 1
    fi
    case "$ans" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) echo "Nothing done."; exit 0 ;;
    esac
}

#############################################
# EXECUTION
#############################################

on_error() {
    local code=$?
    log_error "step failed (exit ${code}). Nothing was rolled back."
    log_error "Progress is saved — fix the cause and re-run; finished work is detected and skipped."
    log_error "Log: ${LOG_FILE}"
    exit "$code"
}

run_plan() {
    trap on_error ERR
    local s
    for s in "${PLAN[@]}"; do
        # Saved progress only short-circuits steps within a crashed run; on a fresh
        # run detection has already decided, so this is a cheap second guard.
        if grep -qxF "$s" "$STATE_FILE" 2>/dev/null; then
            log_warn "$s — already done in the interrupted run, skipping"
            continue
        fi
        log_info "$s"
        "install_${s//-/_}"
        printf '%s\n' "$s" >> "$STATE_FILE"
        hash -r
        log_ok "$s"
    done
    trap - ERR
}

report() {
    echo
    echo "${C_BOLD}Installed:${C_RESET}"
    local t v
    for t in claude codex pi prime-agent herdr agy agent-browser; do
        if have "$t"; then
            v="$(tool_version "$t")"
            printf '  %b %-14s %s\n' "${C_GREEN}✓${C_RESET}" "$t" "${v:-ok}"
        else
            printf '  %b %-14s %s\n' "${C_RED}✗${C_RESET}" "$t" "not on PATH — open a new shell and re-check"
        fi
    done
    cat <<EOF

${C_BOLD}Still to do by hand — each tool authenticates separately:${C_RESET}
  claude          browser OAuth
  codex login     browser OAuth
  agy             browser OAuth (Google)
  pi              API key
  prime-agent     API key
  herdr           see: herdr --help

${C_BOLD}Then:${C_RESET}
  exec zsh -l     reload the shell
  upd             confirm every tool updates (also runs daily at 09:00,
                  log at ~/Library/Logs/upd.log; upd --list shows the hooks)
  cdp add <name>  register this Mac's projects (the registry starts empty)

${C_BOLD}Optional extras (not covered by upd):${C_RESET}
  brew install just gh uv              jj alias needs just
  brew install --cask docker           dc alias needs Docker Desktop
  npm i -g agent-device @cometix/ccline wrangler
  bun add -g dispatch

${C_BOLD}Project navigator:${C_RESET} installed from https://github.com/CGYCGY/shell-utils
EOF
}

# Not in the standalone bundle: skills.sh needs the rest of the repository.
SKILLS_SCRIPT="${SCRIPT_DIR}/../../skills/skills.sh"

offer_skills() {
    [ "$OPT_SKILLS" -eq 1 ] || return 0
    if [ ! -f "$SKILLS_SCRIPT" ]; then
        log_info "agent skills are set up by workstation/shared/skills/skills.sh, from a checkout of the repository"
        return 0
    fi
    local ans=y
    if [ "$OPT_YES" -ne 1 ]; then
        if [ -t 0 ]; then
            read -r -p "Set up the agent skills too? [Y/n] " ans || ans=n
        elif ( : < /dev/tty ) 2>/dev/null; then
            read -r -p "Set up the agent skills too? [Y/n] " ans < /dev/tty || ans=n
        else
            log_info "no terminal to ask about the agent skills; run workstation/shared/skills/skills.sh later"
            return 0
        fi
    fi
    case "$ans" in [nN]|[nN][oO]) return 0 ;; esac
    set --
    [ "$OPT_YES" -eq 1 ] && set -- -y
    # SETUP_GO answers skills.sh's own "Start the setup?": the user just said yes.
    SETUP_GO=yes bash "$SKILLS_SCRIPT" "$@" ||
        log_warn "the agent skills setup failed; run workstation/shared/skills/skills.sh again"
}

#############################################
# MAIN
#############################################

while [ $# -gt 0 ]; do
    case "$1" in
        -y|--yes)            OPT_YES=1 ;;
        --upgrade)           OPT_UPGRADE=1 ;;
        --force)             OPT_FORCE=1 ;;
        --status)            OPT_STATUS=1 ;;
        --no-skills)         OPT_SKILLS=0 ;;
        --with-instructions) ;;  # once opt-in, now the default; still accepted so old commands run
        --reset)             rm -f "$STATE_FILE"; log_ok "saved progress discarded"; exit 0 ;;
        -h|--help)           awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
        *)                   log_error "unknown option: $1"; exit 1 ;;
    esac
    shift
done

if [ "$(uname -s)" != "Darwin" ]; then
    log_error "this is the macOS script — on Linux use ../ai-dev-setup.sh"
    exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
    log_error "run as your normal user, not root — Homebrew refuses to run as root"
    exit 1
fi

mkdir -p "$STATE_DIR"

# The tools install into these; put them on PATH so detection sees them
# on a resumed run, before ~/.zshrc has been reloaded.
export PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"
load_brew || true

if [ -s "$STATE_FILE" ]; then
    log_warn "a previous run was interrupted after: $(tr '\n' ' ' < "$STATE_FILE")"
fi

survey

if [ "$OPT_STATUS" -eq 1 ]; then
    echo "${C_DIM}--status: nothing was changed.${C_RESET}"
    exit 0
fi

if [ ${#PLAN[@]} -eq 0 ] && [ "$OPT_UPGRADE" -eq 0 ]; then
    log_ok "everything is already set up — nothing to do"
    rm -f "$STATE_FILE"
    offer_skills
    exit 0
fi

[ ${#PLAN[@]} -gt 0 ] && confirm

exec > >(tee -a "$LOG_FILE") 2>&1
echo "=== $(date '+%Y-%m-%d %H:%M:%S') — installing: ${PLAN[*]:-none} ==="

if [ "$OPT_UPGRADE" -eq 1 ]; then
    log_info "brew update && brew upgrade"
    load_brew && brew update && brew upgrade
fi

run_plan

# Everything succeeded, so the crash-recovery record has no further purpose.
rm -f "$STATE_FILE"

report
echo
log_ok "done — log at ${LOG_FILE}"
offer_skills
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/macos/project-navigator.zsh" <<'AI_DEV_PAYLOAD_EOF'
# ============================================
# Project Navigation with Tab Completion
# ============================================
# A Zsh utility to quickly navigate between your development projects
# with tab completion and description support.
#
# Author: Community Contribution
# License: MIT
#
# Installation:
#   Add to your ~/.zshrc:
#   source /path/to/project-navigator.zsh
#
# If using oh-my-zsh, you can also place this in:
#   ~/.oh-my-zsh/custom/project-navigator.zsh
#
# Usage:
#   cdp                    list projects
#   cdp <name>             jump to project
#   cdp add <name> [path]  add/update project (default: cwd), saved to this file
#   cdp rm <name>          remove project, saved to this file
# ============================================

# Absolute path of this file; `cdp add`/`cdp rm` rewrite the PROJECTS block in it
_PN_FILE="${${(%):-%x}:A}"

# Define your projects here (or use `cdp add`)
# Format: ['shortname']='/full/path/to/project'
typeset -gA PROJECTS=(
    ['myapp']="$HOME/Projects/my-app"
    ['website']="$HOME/Projects/my-website"
    ['backend']="$HOME/Projects/backend-api"
    ['frontend']="$HOME/Projects/frontend-app"
)

# Rewrite the PROJECTS block in this file (add or remove one entry), then re-source.
# NB: never name a local "path" in zsh, it is tied to $PATH.
# Keeps a single rolling backup at <file>.bak.
_pn_persist() {
    local op="$1" name="$2" dir="$3"
    awk -v op="$op" -v name="$name" -v dir="$dir" '
        /^typeset -gA PROJECTS=\(/ { inblock=1; print; next }
        inblock && /^\)/ {
            if (op == "add") printf "    [\047%s\047]=\"%s\"\n", name, dir
            inblock=0; print; next
        }
        inblock && index($0, "[\047" name "\047]") { next }
        { print }
    ' "$_PN_FILE" > "$_PN_FILE.tmp" || { rm -f "$_PN_FILE.tmp"; return 1; }
    cp "$_PN_FILE" "$_PN_FILE.bak" && mv "$_PN_FILE.tmp" "$_PN_FILE" && source "$_PN_FILE"
}

_pn_list() {
    echo ""
    print -P "%F{cyan}Available Projects:%f"
    for key in ${(ko)PROJECTS}; do
        printf "  %s%-10s -> %s%s\n" $'\e[33m' "$key" "${PROJECTS[$key]}" $'\e[0m'
    done
}

cdp() {
    local cmd="$1"

    case "$cmd" in
        "")
            _pn_list; return 0 ;;
        add)
            local name="$2" dir="${3:-$PWD}"
            if [[ -z "$name" || "$name" == add || "$name" == rm ]]; then
                print -P "%F{red}Usage: cdp add <name> [path]%f"; return 1
            fi
            dir="$(cd "$dir" 2>/dev/null && pwd)" || { print -P "%F{red}✗ Not a directory: ${3:-$PWD}%f"; return 1; }
            local verb="Added"; (( ${+PROJECTS[$name]} )) && verb="Updated"
            _pn_persist add "$name" "$dir" || return 1
            print -P "%F{green}✓ $verb '$name' -> $dir%f"; return 0 ;;
        rm)
            local name="$2"
            if [[ -z "$name" ]] || (( ! ${+PROJECTS[$name]} )); then
                print -P "%F{red}✗ Project '$name' not found%f"; return 1
            fi
            _pn_persist rm "$name" || return 1
            print -P "%F{green}✓ Removed '$name'%f"; return 0 ;;
    esac

    if (( ${+PROJECTS[$cmd]} )); then
        cd "${PROJECTS[$cmd]}" || return 1
        print -P "%F{green}✓ Switched to: $cmd%f"
    else
        print -P "%F{red}✗ Project '$cmd' not found%f"
        print -P "%F{242}Run 'cdp' to see available projects, 'cdp add <name>' to add one%f"
        return 1
    fi
}

# Tab completion for cdp with descriptions
_cdp() {
    local -a project_list
    for key in ${(k)PROJECTS}; do
        project_list+=("$key:${PROJECTS[$key]}")
    done

    if (( CURRENT == 2 )); then
        local -a subcmds=('add:add or update a project' 'rm:remove a project')
        _describe -t commands 'command' subcmds
        _describe -t projects 'project' project_list
    elif [[ "${words[2]}" == rm && CURRENT == 3 ]]; then
        _describe 'project' project_list
    elif [[ "${words[2]}" == add && CURRENT == 4 ]]; then
        _files -/
    fi
}

compdef _cdp cdp
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/shared/lib/project-navigator-lib.sh" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/bash
# The cdp project navigator from CGYCGY/shell-utils: installing it, and
# registering projects in its PROJECTS block. Sourced by the ai-dev setups and
# the projects module; the caller provides log_info, log_ok, log_warn and
# log_error.
#
# Must stay bash 3.2 compatible and safe under `set -euo pipefail`.

PN_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# pn_init zsh|bash. macOS gets the zsh edition, Linux the bash one. Upstream is
# fetched first so a new machine gets the current version; the copies in
# workstation/shared/ai-dev/ are the offline fallback, and the standalone
# bundles carry them at the same relative path. Refresh them now and then:
#   curl -fsSL $PN_URL -o $PN_FALLBACK
pn_init() {
    local ai_dev="$PN_LIB_DIR/../../workstation/shared/ai-dev"
    case "$1" in
        zsh)
            PN_URL="https://raw.githubusercontent.com/CGYCGY/shell-utils/master/zsh/profile-scripts/project-navigator.zsh"
            PN_FALLBACK="$ai_dev/macos/project-navigator.zsh"
            PN_FILE="$HOME/.zsh/project-navigator.zsh"
            PN_SHOW="~/.zsh/project-navigator.zsh"
            PN_RC="$HOME/.zshrc"
            PN_RC_SHOW="~/.zshrc"
            PN_DECL="typeset -gA PROJECTS=("
            ;;
        bash)
            PN_URL="https://raw.githubusercontent.com/CGYCGY/shell-utils/master/bash/profile-scripts/project-navigator.sh"
            PN_FALLBACK="$ai_dev/project-navigator.sh"
            PN_FILE="$HOME/.project-navigator.sh"
            PN_SHOW="~/.project-navigator.sh"
            PN_RC="$HOME/.bashrc"
            PN_RC_SHOW="~/.bashrc"
            PN_DECL="declare -gA PROJECTS=("
            ;;
        *) log_error "pn_init: unknown flavour '$1'"; return 1 ;;
    esac
    PN_FLAVOUR="$1"
    PN_NEED_FILE=0
    PN_NEED_SOURCE=0
}

# Two independent halves: the file, and the shell rc sourcing it. Either can
# already be in place on its own, so both are checked and pn_install only does
# the missing half. True when both are in place.
pn_detect() {
    PN_NEED_FILE=0; PN_NEED_SOURCE=0
    [ -f "$PN_FILE" ] || PN_NEED_FILE=1
    grep -qF "$(basename "$PN_FILE")" "$PN_RC" 2>/dev/null || PN_NEED_SOURCE=1
    [ "$PN_NEED_FILE" -eq 0 ] && [ "$PN_NEED_SOURCE" -eq 0 ]
}

pn_count() {
    local n
    n="$(grep -c "^[[:space:]]*\['" "$PN_FILE" 2>/dev/null || true)"
    echo "${n:-0}"
}

# The upstream registry is example paths, so it is emptied on the way in. An
# existing file is never replaced: it holds that machine's own registry.
pn_install() {
    if [ "$PN_NEED_FILE" -eq 1 ]; then
        local src tmp
        tmp="$(mktemp)"
        if curl -fsSL --retry 3 --max-time 30 "$PN_URL" -o "$tmp" 2>/dev/null; then
            src="$tmp"; log_info "fetched $(basename "$PN_FILE") from shell-utils"
        elif [ -f "$PN_FALLBACK" ]; then
            src="$PN_FALLBACK"; log_warn "upstream unreachable — using the bundled copy"
        else
            rm -f "$tmp"; log_error "could not fetch $PN_URL and no bundled copy at $PN_FALLBACK"; return 1
        fi
        grep -qF "$PN_DECL" "$src" \
            || { rm -f "$tmp"; log_error "no PROJECTS block in $(basename "$PN_FILE") — upstream changed shape"; return 1; }
        mkdir -p "$(dirname "$PN_FILE")"
        awk -v decl="$PN_DECL" '
            index($0, decl) == 1 { print; inblock=1; next }
            inblock && /^\)/      { print; inblock=0; next }
            inblock               { next }
                                  { print }' "$src" > "$PN_FILE"
        rm -f "$tmp"
        log_ok "installed $PN_SHOW with an empty registry — add projects with 'cdp add <name>'"
    else
        log_warn "$PN_SHOW already exists — left untouched"
    fi

    if [ "$PN_NEED_SOURCE" -eq 1 ]; then
        _pn_backup "$PN_RC"
        if [ "$PN_FLAVOUR" = zsh ]; then
            # cdp registers its tab completion with compdef, which needs compinit.
            # Left out when ~/.zshrc (or a framework like oh-my-zsh) already runs it.
            local compinit_line='autoload -Uz compinit && compinit -C'
            grep -qE 'compinit|oh-my-zsh\.sh' "$PN_RC" 2>/dev/null && compinit_line=""
            {
                echo
                echo "# >>> new-device-setup: cdp >>>"
                [ -n "$compinit_line" ] && echo "$compinit_line"
                echo '[ -f "$HOME/.zsh/project-navigator.zsh" ] && source "$HOME/.zsh/project-navigator.zsh"'
                echo "# <<< new-device-setup: cdp <<<"
            } >> "$PN_RC"
        else
            cat >> "$PN_RC" <<'EOF'

# >>> new-device-setup: cdp >>>
[ -f "$HOME/.project-navigator.sh" ] && . "$HOME/.project-navigator.sh"
# <<< new-device-setup: cdp <<<
EOF
        fi
        log_ok "$PN_RC_SHOW now sources the project navigator"
    fi
}

_pn_backup() {
    local f="$1" b
    [ -f "$f" ] || return 0
    b="${f}.backup.$(date +%Y%m%d_%H%M%S)"
    [ -f "$b" ] || cp "$f" "$b"
    log_warn "backed up $(basename "$f") -> $(basename "$b")"
}

# Prints "name<TAB>path" for each registered project, as written in the file.
pn_entries() {
    [ -f "$PN_FILE" ] || return 0
    awk -v decl="$PN_DECL" '
        index($0, decl) == 1 { inblock=1; next }
        inblock && /^\)/      { inblock=0; next }
        inblock && match($0, /^[ \t]*\[\047[^\047]*\047\]=/) {
            name = substr($0, RSTART, RLENGTH)
            sub(/^[ \t]*\[\047/, "", name); sub(/\047\]=$/, "", name)
            val = substr($0, RSTART + RLENGTH)
            if (val ~ /^".*"$/ || val ~ /^\047.*\047$/) val = substr(val, 2, length(val) - 2)
            print name "\t" val
        }' "$PN_FILE"
}

# pn_register NAME PATH [NAME PATH ...]: one rewrite of the PROJECTS block for
# the whole batch. Entries not in the batch stay as they are; a name whose path
# changed is updated in place; missing names are appended. Nothing is written
# when nothing changes. Keeps a single rolling <file>.bak, like `cdp add`.
pn_register() {
    [ $# -ge 2 ] || return 0
    [ -f "$PN_FILE" ] || { log_error "$PN_SHOW is not installed"; return 1; }
    grep -qF "$PN_DECL" "$PN_FILE" || { log_error "no PROJECTS block in $PN_SHOW"; return 1; }
    local batch counts
    batch="$(mktemp)"; counts="$(mktemp)"
    while [ $# -ge 2 ]; do
        printf '%s\t%s\n' "$1" "$2" >> "$batch"
        shift 2
    done
    awk -F'\t' -v decl="$PN_DECL" -v counts="$counts" '
        NR == FNR { want[$1] = $2; order[++n] = $1; next }
        index($0, decl) == 1 { inblock=1; print; next }
        inblock && /^\)/ {
            for (i = 1; i <= n; i++)
                if (!(order[i] in seen)) {
                    printf "    [\047%s\047]=\"%s\"\n", order[i], want[order[i]]; added++
                }
            inblock=0; print; next
        }
        inblock && match($0, /^[ \t]*\[\047[^\047]*\047\]=/) {
            name = substr($0, RSTART, RLENGTH)
            sub(/^[ \t]*\[\047/, "", name); sub(/\047\]=$/, "", name)
            if (name in want) {
                seen[name] = 1
                if (substr($0, RSTART + RLENGTH) != "\"" want[name] "\"") {
                    printf "    [\047%s\047]=\"%s\"\n", name, want[name]; updated++
                    next
                }
            }
        }
        { print }
        END { print added + 0, updated + 0 > counts }
    ' "$batch" "$PN_FILE" > "$PN_FILE.tmp" || { rm -f "$batch" "$counts" "$PN_FILE.tmp"; return 1; }
    local added updated
    read -r added updated < "$counts"
    rm -f "$batch" "$counts"
    if cmp -s "$PN_FILE.tmp" "$PN_FILE"; then
        rm -f "$PN_FILE.tmp"
        log_ok "cdp names already registered in $PN_SHOW"
        return 0
    fi
    cp "$PN_FILE" "$PN_FILE.bak" && mv "$PN_FILE.tmp" "$PN_FILE"
    log_ok "cdp names in $PN_SHOW: $added added, $updated updated (previous copy: $(basename "$PN_FILE").bak)"
}
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-instructions/CLAUDE.md" <<'AI_DEV_PAYLOAD_EOF'
## Commit Style

- Title: `<emoji> <type>(<scope optional>): <description>`, under 70 characters
- Emoji is required; use the mapping below (lobe-commit gitmoji set):
  - ✨ feat — introduce new features
  - 🐛 fix — fix a bug
  - ♻️ refactor — refactor code that neither fixes a bug nor adds a feature
  - ⚡ perf — code change that improves performance
  - 💄 style — add or update style files that do not affect the meaning of the code
  - ✅ test — add missing tests or correct existing tests
  - 📝 docs — documentation only changes
  - 👷 ci — changes to CI configuration files and scripts
  - 🔧 chore — other changes that don't modify src or test files
  - 📦 build — make architectural changes
- Body in point form, not the title
- Body: flat bullets; group under `<section>:` headers when multi-area
- Do not add Co-Authored-By, Claude-Session lines
- Author all commits as me

## Subagents

- Subagents default to model "opus". An explicit model from me or a brief wins; never substitute.

## Orchestrating

- A "teammate finished" notice is the fact; what the teammate wrote is not. On every such notice, check the result yourself. If it is missing or not valid, send the teammate its next step in the same turn.
- Every handoff names the result that marks "done", and tells the subagent not to end its turn before that result exists.

## Comments

- A comment must carry what the code can't — the non-obvious *why*, an external fact or gotcha, a constraint an edit could break. Cut the rest (narration, banners, JSDoc echoing the signature). Code is LLM-read, so this overrides match-surrounding-style.
- When delegating, put this in the subagent's spec — don't say "match the existing comment style."
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-instructions/AGENTS.md" <<'AI_DEV_PAYLOAD_EOF'
## Commit Style

- Title: `<emoji> <type>(<scope optional>): <description>`, under 70 characters
- Emoji is required; use the mapping below (lobe-commit gitmoji set):
  - ✨ feat — introduce new features
  - 🐛 fix — fix a bug
  - ♻️ refactor — refactor code that neither fixes a bug nor adds a feature
  - ⚡ perf — code change that improves performance
  - 💄 style — add or update style files that do not affect the meaning of the code
  - ✅ test — add missing tests or correct existing tests
  - 📝 docs — documentation only changes
  - 👷 ci — changes to CI configuration files and scripts
  - 🔧 chore — other changes that don't modify src or test files
  - 📦 build — make architectural changes
- Body in point form, not the title
- Body: flat bullets; group under `<section>:` headers when multi-area
- Do not add agent/session metadata lines
- Author all commits as me

## Subagents

- Use `model: "gpt-5.6-sol"` when spawning subagents, unless I override for a specific task.
- A model override requires `fork_turns: "none"` or a bounded turn count; full-history forks inherit the parent model.

## Comments

- A comment must carry what the code can't — the non-obvious *why*, an external fact or gotcha, a constraint an edit could break. Cut the rest (narration, banners, JSDoc echoing the signature). Code is LLM-read, so this overrides match-surrounding-style.
- When delegating, put this in the subagent's spec — don't say "match the existing comment style."
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-instructions/GEMINI.md" <<'AI_DEV_PAYLOAD_EOF'
## Commit Style

- Title: `<emoji> <type>(<scope optional>): <description>`, under 70 characters
- Emoji is required; use the mapping below (lobe-commit gitmoji set):
  - ✨ feat — introduce new features
  - 🐛 fix — fix a bug
  - ♻️ refactor — refactor code that neither fixes a bug nor adds a feature
  - ⚡ perf — code change that improves performance
  - 💄 style — add or update style files that do not affect the meaning of the code
  - ✅ test — add missing tests or correct existing tests
  - 📝 docs — documentation only changes
  - 👷 ci — changes to CI configuration files and scripts
  - 🔧 chore — other changes that don't modify src or test files
  - 📦 build — make architectural changes
- Body in point form, not the title
- Body: flat bullets; group under `<section>:` headers when multi-area
- Do not add agent/session metadata lines
- Author all commits as me

## Subagents

- Use `model: "gemini-3.8-flash-medium"` when spawning subagents, unless I override for a specific task.

## Comments

- A comment must carry what the code can't — the non-obvious *why*, an external fact or gotcha, a constraint an edit could break. Cut the rest (narration, banners, JSDoc echoing the signature). Code is LLM-read, so this overrides match-surrounding-style.
- When delegating, put this in the subagent's spec — don't say "match the existing comment style."
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/claude/statusline-command.sh" <<'AI_DEV_PAYLOAD_EOF'
#!/usr/bin/env bash
# Claude Code statusLine command
# Format: <model> <effort> | <used>/<total> (<pct%>) | I:<cur>(<total>) O:<cur>(<total>) IC:<cur>(<total>) IW:<cur>(<total>) | $<cost>

input=$(cat)

# --- ANSI color codes ---
RESET='\033[0m'
CYAN_BOLD='\033[1;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
MAGENTA_BOLD='\033[1;35m'
RED_BOLD='\033[1;31m'
DIM_CYAN='\033[2;36m'
DIM_YELLOW='\033[2;33m'
DIM_GREEN='\033[2;32m'
DIM_WHITE='\033[2;37m'

SEP="${DIM_WHITE} | ${RESET}"

# --- Extract fields from JSON ---
model=$(echo "$input"        | jq -r '.model.display_name // empty')
effort=$(echo "$input"       | jq -r '.effort.level // empty')
ctx_size=$(echo "$input"     | jq -r '.context_window.context_window_size // empty')
used_pct=$(echo "$input"     | jq -r '.context_window.used_percentage // empty')
cur_usage=$(echo "$input"    | jq -r '.context_window.current_usage // empty')
total_input=$(echo "$input"  | jq -r '.context_window.total_input_tokens // 0')
total_output=$(echo "$input" | jq -r '.context_window.total_output_tokens // 0')
transcript=$(echo "$input"   | jq -r '.transcript_path // empty')
cost_usd=$(echo "$input"     | jq -r '.cost.total_cost_usd // empty')

input_tokens=0
output_tokens=0
cache_read_tokens=0
cache_write_tokens=0

if [ -n "$cur_usage" ] && [ "$cur_usage" != "null" ]; then
    input_tokens=$(echo "$input"       | jq -r '.context_window.current_usage.input_tokens // 0')
    output_tokens=$(echo "$input"      | jq -r '.context_window.current_usage.output_tokens // 0')
    cache_read_tokens=$(echo "$input"  | jq -r '.context_window.current_usage.cache_read_input_tokens // 0')
    cache_write_tokens=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0')
fi

# --- Parse transcript for cumulative IC/IW totals (with delta cache) ---
# Cache file keyed by transcript path. Stores "size:ic:iw" so subsequent
# renders only parse newly-appended bytes instead of re-slurping the whole
# transcript. Self-heals on parse failure or transcript truncation.
total_ic=0
total_iw=0
if [ -n "$transcript" ] && [ -f "$transcript" ]; then
    # wc/cksum rather than stat -c/md5sum: the same file is installed on macOS,
    # whose BSD stat takes different flags and which ships no md5sum.
    current_size=$(wc -c < "$transcript" 2>/dev/null | tr -d ' ' || echo 0)
    cache_key=$(printf '%s' "$transcript" | cksum | awk '{print $1}')
    cache_file="/tmp/statusline-cache-${cache_key}"

    cached_size=0
    cached_ic=0
    cached_iw=0
    if [ -f "$cache_file" ]; then
        IFS=: read -r cached_size cached_ic cached_iw < "$cache_file" || true
        cached_size=${cached_size:-0}
        cached_ic=${cached_ic:-0}
        cached_iw=${cached_iw:-0}
    fi

    sum_jq='
        map(select(.message.usage != null) | .message.usage) |
        {
            ic: ([.[].cache_read_input_tokens // 0] | add // 0),
            iw: ([.[].cache_creation_input_tokens // 0] | add // 0)
        }
    '

    if [ "$current_size" = "$cached_size" ] && [ "$cached_size" -gt 0 ]; then
        total_ic=$cached_ic
        total_iw=$cached_iw
    else
        scan_ok=0
        # Incremental: parse only the new tail bytes
        if [ "$current_size" -gt "$cached_size" ] && [ "$cached_size" -gt 0 ]; then
            delta=$((current_size - cached_size))
            tail_totals=$(head -c "$current_size" "$transcript" 2>/dev/null | tail -c "$delta" | jq -s "$sum_jq" 2>/dev/null)
            if [ -n "$tail_totals" ]; then
                new_ic=$(echo "$tail_totals" | jq -r '.ic // 0')
                new_iw=$(echo "$tail_totals" | jq -r '.iw // 0')
                total_ic=$((cached_ic + new_ic))
                total_iw=$((cached_iw + new_iw))
                scan_ok=1
            fi
        fi
        # Fallback: full rescan (no cache, transcript shrank, or tail parse failed)
        if [ "$scan_ok" = "0" ]; then
            full_totals=$(head -c "$current_size" "$transcript" 2>/dev/null | jq -s "$sum_jq" 2>/dev/null)
            if [ -n "$full_totals" ]; then
                total_ic=$(echo "$full_totals" | jq -r '.ic // 0')
                total_iw=$(echo "$full_totals" | jq -r '.iw // 0')
                scan_ok=1
            fi
        fi
        # Atomic cache write (only on successful scan)
        if [ "$scan_ok" = "1" ]; then
            tmp_cache="${cache_file}.tmp.$$"
            if printf '%s:%s:%s\n' "$current_size" "$total_ic" "$total_iw" > "$tmp_cache" 2>/dev/null; then
                mv "$tmp_cache" "$cache_file" 2>/dev/null || rm -f "$tmp_cache"
            fi
        fi
    fi
fi

# --- Helper: abbreviate token number to K/M ---
fmt_tokens() {
    local n="$1"
    if [ -z "$n" ] || [ "$n" = "null" ]; then echo "0"; return; fi
    awk -v n="$n" 'BEGIN {
        if (n >= 1000000)   { printf "%.2fM\n", n/1000000 }
        else if (n >= 1000) { printf "%.2fK\n", n/1000 }
        else                { printf "%d\n", n }
    }'
}

# --- Build output ---

# Model name: bold cyan
if [ -n "$model" ]; then
    out="${CYAN_BOLD}${model}${RESET}"
else
    out="${CYAN_BOLD}(no model)${RESET}"
fi

# Effort: small tag after model. Ascending intensity ramp across the
# Claude Code levels: low < medium < high < xhigh < max, plus the
# session-only `ultracode` mode (xhigh reasoning + dynamic workflows).
if [ -n "$effort" ]; then
    case "$effort" in
        low)       eff_color="$DIM_WHITE" ;;
        medium)    eff_color="$GREEN" ;;
        high)      eff_color="$YELLOW" ;;
        xhigh)     eff_color="$MAGENTA" ;;
        max)       eff_color="$RED_BOLD" ;;
        ultracode) eff_color="$MAGENTA_BOLD" ;;
        *)         eff_color="$DIM_WHITE" ;;
    esac
    out="${out} ${eff_color}${effort}${RESET}"
fi

# Context: used/total (pct%)  — green, yellow when >75%
if [ -n "$ctx_size" ] && [ "$ctx_size" != "0" ]; then
    cur_ctx=$(( input_tokens + cache_read_tokens + cache_write_tokens ))
    used_fmt=$(fmt_tokens "$cur_ctx")
    total_fmt=$(fmt_tokens "$ctx_size")
    ctx_color="$GREEN"
    if [ -n "$used_pct" ]; then
        used_int=${used_pct%.*}
        [ "$used_int" -gt 75 ] 2>/dev/null && ctx_color="$YELLOW"
        pct_str=" (${used_int}%)"
    else
        pct_str=""
    fi
    out="${out}${SEP}${ctx_color}${used_fmt}/${total_fmt}${pct_str}${RESET}"
fi

# Token detail: I O IC IW — each with current(total)
if [ -n "$cur_usage" ] && [ "$cur_usage" != "null" ]; then
    i_fmt=$(fmt_tokens  "$input_tokens")
    it_fmt=$(fmt_tokens "$total_input")
    o_fmt=$(fmt_tokens  "$output_tokens")
    ot_fmt=$(fmt_tokens "$total_output")
    ic_fmt=$(fmt_tokens "$cache_read_tokens")
    ict_fmt=$(fmt_tokens "$total_ic")
    iw_fmt=$(fmt_tokens "$cache_write_tokens")
    iwt_fmt=$(fmt_tokens "$total_iw")

    detail="${BLUE}I:${i_fmt}(${it_fmt})${RESET}"
    detail="${detail}${DIM_WHITE}, ${RESET}${MAGENTA}O:${o_fmt}(${ot_fmt})${RESET}"
    detail="${detail}${DIM_WHITE}, ${RESET}\033[0;36mIC:${ic_fmt}(${ict_fmt})${RESET}"
    detail="${detail}${DIM_WHITE}, ${RESET}${YELLOW}IW:${iw_fmt}(${iwt_fmt})${RESET}"
    out="${out}${SEP}${detail}"
fi

# Cost: $X.XX — dim green
if [ -n "$cost_usd" ] && [ "$cost_usd" != "null" ]; then
    cost_fmt=$(awk -v c="$cost_usd" 'BEGIN { printf "$%.2f\n", c }')
    out="${out}${SEP}${DIM_GREEN}${cost_fmt}${RESET}"
fi

printf '%b\n' "$out"
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-settings/claude-settings.json" <<'AI_DEV_PAYLOAD_EOF'
{
  "permissions": {
    "defaultMode": "auto"
  },
  "enableWorkflows": false,
  "workflowKeywordTriggerEnabled": false,
  "feedbackDrafts": "off",
  "promptSuggestionEnabled": false,
  "awaySummaryEnabled": false,
  "skipDangerousModePermissionPrompt": true,
  "theme": "dark",
  "autoCompactEnabled": true,
  "agentPushNotifEnabled": true,
  "attribution": {
    "commit": "",
    "pr": "",
    "sessionUrl": false
  },
  "enabledPlugins": {
    "warp@claude-code-warp": true
  },
  "extraKnownMarketplaces": {
    "claude-code-warp": {
      "source": {
        "source": "github",
        "repo": "warpdotdev/claude-code-warp"
      }
    }
  },
  "modelSettings": {
    "claude-opus-5-5": {
      "autoCompactWindow": 400000
    },
    "claude-sonnet-5-5": {
      "autoCompactWindow": 500000
    },
    "claude-fable-5-2": {
      "autoCompactWindow": 400000
    }
  }
}
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-settings/codex-config.toml" <<'AI_DEV_PAYLOAD_EOF'
personality = "pragmatic"
model_verbosity = "medium"

[features]
fast_mode = false
daemon_auto_start = false

[tui]
status_line = ["model-with-reasoning", "run-state", "context-window-size", "context-used", "total-input-tokens", "total-output-tokens", "used-tokens", "task-progress", "estimated-thread-cost"]
status_line_use_colors = true
show_tooltips = false
screen_reader_detection_done = true

# Connectors can write work content into the ChatGPT account, so new ones stay blocked unless listed here.
[apps._default]
enabled = false

[apps.connector_openai_video_tool]
enabled = true

[apps.connector_openai_audiogen]
enabled = true
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/agent-settings/pi-settings.json" <<'AI_DEV_PAYLOAD_EOF'
{
  "compaction": {
    "enabled": false
  },
  "enableInstallTelemetry": false,
  "treeFilterMode": "all",
  "theme": "dark",
  "terminal": {
    "showTerminalProgress": true
  }
}
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/upd.sh" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/bash
# upd: updates the agent CLIs by running the hooks in ~/.config/upd.d.
# The ai-dev setups install it as ~/.local/bin/upd on macOS, Linux and Windows
# (under Git Bash); a LaunchAgent on macOS and a Scheduled Task on Windows also
# run it daily at 09:00.
#
#   upd              run every hook
#   upd <name>...    run only these hooks (name without the NN- prefix)
#   upd --list       list the hooks in run order, and the files that are ignored
#   upd -h           this help
#
# A hook is an executable regular file named NN-name: two digits, a dash, then
# lowercase letters, digits and dashes. Anything else in the directory is
# ignored, so renaming a hook to NN-name.disabled turns it off. Hooks run in
# lexical order, each in its own process, and a failing hook never stops the
# rest. Exit 0 means ok, 3 means skipped (the hook prints why), anything else
# means failed. upd exits 1 when a hook failed; skips don't count.
#
# The setups own the hooks they install and overwrite them on a re-run, but
# leave one alone while an NN-name.disabled copy exists. Add your own as a new
# file, e.g. ~/.config/upd.d/50-mything.

# Must stay bash 3.2 compatible: macOS runs it with /bin/bash.

UPD_D="$HOME/.config/upd.d"
HOOK_RE='^[0-9][0-9]-[a-z0-9][a-z0-9-]*$'

# launchd starts upd with a bare PATH and no login shell, so hooks get this
# PATH and nvm's default Node (not a fixed version directory, which a Node
# upgrade would leave behind). The inherited PATH goes last so a run from a
# shell still finds everything else.
export PATH="$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ -s "$NVM_DIR/nvm.sh" ]; then
    # shellcheck source=/dev/null
    . "$NVM_DIR/nvm.sh" --no-use && nvm use default --silent >/dev/null 2>&1
fi

if [ -t 1 ]; then
    C_BOLD=$'\033[1m'; C_GREEN=$'\033[0;32m'; C_RED=$'\033[0;31m'; C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
    C_BOLD=''; C_GREEN=''; C_RED=''; C_DIM=''; C_RESET=''
fi

usage() { awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; }

# One "file<TAB>reason" line per entry, in run order; the reason is empty for a
# runnable hook. C locale so the order and the [a-z] ranges don't depend on the
# user's locale. Dotfiles (editor swap files) are left out entirely.
scan_dir() {
    local f why
    LC_ALL=C
    cd "$UPD_D" 2>/dev/null || return 0
    for f in *; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        case "$f" in *$'\t'*|*$'\n'*) continue ;; esac
        why=""
        if ! [[ $f =~ $HOOK_RE ]]; then
            case "$f" in
                *.disabled) why="disabled" ;;
                *)          why="not named NN-name" ;;
            esac
        elif [ ! -f "$f" ]; then
            why="not a regular file"
        elif [ ! -x "$f" ]; then
            why="not executable"
        fi
        printf '%s\t%s\n' "$f" "$why"
    done
}

E_FILE=(); E_WHY=()
while IFS=$'\t' read -r f why; do
    E_FILE+=("$f"); E_WHY+=("$why")
done < <(scan_dir)

hook_name() { echo "${1#??-}"; }

in_list() {
    local needle="$1" x
    shift
    for x in "$@"; do [ "$x" = "$needle" ] && return 0; done
    return 1
}

runnable_names() {
    local i out=""
    for ((i = 0; i < ${#E_FILE[@]}; i++)); do
        [ -z "${E_WHY[$i]}" ] && out="$out $(hook_name "${E_FILE[$i]}")"
    done
    echo "${out# }"
}

list_hooks() {
    local i
    if [ ${#E_FILE[@]} -eq 0 ]; then
        echo "No hooks in $UPD_D."
        return 0
    fi
    echo "Hooks in $UPD_D, in run order:"
    for ((i = 0; i < ${#E_FILE[@]}; i++)); do
        if [ -z "${E_WHY[$i]}" ]; then
            printf '  %-24s %s\n' "${E_FILE[$i]}" "$(hook_name "${E_FILE[$i]}")"
        else
            printf '  %-24s %s\n' "${E_FILE[$i]}" "${C_DIM}ignored: ${E_WHY[$i]}${C_RESET}"
        fi
    done
}

fmt_dur() {
    local s="$1"
    if [ "$s" -ge 3600 ]; then
        printf '%dh%dm%ds' $((s / 3600)) $((s % 3600 / 60)) $((s % 60))
    elif [ "$s" -ge 60 ]; then
        printf '%dm%ds' $((s / 60)) $((s % 60))
    else
        printf '%ds' "$s"
    fi
}

header() {
    local rule="" n=$((${#1} + 3))
    while [ "$n" -lt 60 ]; do rule="${rule}─"; n=$((n + 1)); done
    printf '\n%s[%s] %s%s\n' "$C_BOLD" "$1" "$rule" "$C_RESET"
}

mode=run
WANT=()
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --list)    mode=list ;;
        --)        shift; WANT+=("$@"); break ;;
        -*)        echo "upd: unknown option: $1 (see upd -h)" >&2; exit 2 ;;
        *)         WANT+=("$1") ;;
    esac
    shift
done

if [ "$mode" = list ]; then
    list_hooks
    exit 0
fi

VALID="$(runnable_names)"
# shellcheck disable=SC2086
for w in "${WANT[@]}"; do
    in_list "$w" $VALID && continue
    for ((i = 0; i < ${#E_FILE[@]}; i++)); do
        if [ "$(hook_name "${E_FILE[$i]}")" = "$w" ] && [ -n "${E_WHY[$i]}" ]; then
            echo "upd: hook $w is ignored: ${E_WHY[$i]} (${E_FILE[$i]})" >&2
            BAD=1
            continue 2
        fi
    done
    echo "upd: unknown hook: $w" >&2
    BAD=1
done
if [ -n "${BAD:-}" ]; then
    echo "valid names: ${VALID:-none (no hooks in $UPD_D)}" >&2
    exit 2
fi

echo "${C_BOLD}=== upd $(date '+%Y-%m-%d %H:%M:%S') ===${C_RESET}"
start=$SECONDS
ok=0; failed=0; skipped=0; FAILS=()
for ((i = 0; i < ${#E_FILE[@]}; i++)); do
    [ -z "${E_WHY[$i]}" ] || continue
    name="$(hook_name "${E_FILE[$i]}")"
    [ ${#WANT[@]} -eq 0 ] || in_list "$name" "${WANT[@]}" || continue
    header "$name"
    t=$SECONDS
    "$UPD_D/${E_FILE[$i]}"
    rc=$?
    took="$(fmt_dur $((SECONDS - t)))"
    case "$rc" in
        0)  ok=$((ok + 1))
            echo "${C_GREEN}✓${C_RESET} $name  ($took)" ;;
        3)  skipped=$((skipped + 1))
            echo "${C_DIM}–${C_RESET} $name  skipped" ;;
        *)  failed=$((failed + 1)); FAILS+=("$name  (exit $rc)")
            echo "${C_RED}✗${C_RESET} $name  (exit $rc, $took)" ;;
    esac
done
[ -n "$VALID" ] || echo "No hooks to run in $UPD_D (see upd --list)."

echo
echo "${C_BOLD}=== done in $(fmt_dur $((SECONDS - start))): $ok ok, $failed failed, $skipped skipped ===${C_RESET}"
for f in "${FAILS[@]}"; do echo "  ${C_RED}✗${C_RESET} $f"; done
[ "$failed" -eq 0 ]
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/10-claude" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v claude >/dev/null 2>&1 || { echo "claude is not installed"; exit 3; }
claude update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/20-codex" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v codex >/dev/null 2>&1 || { echo "codex is not installed"; exit 3; }

# `codex update` reinstalls even when nothing changed (on Windows, the whole
# installer), so it only runs when the npm registry names another version.
# Anything going wrong in the check (no curl, offline, output that is not a
# version) leaves $have or $latest unusable and falls through to the update.
# tr: codex on Windows ends its lines with CR LF.
have="$(codex --version 2>/dev/null | tr -d '\r')"
have="${have##* }"
latest="$(curl -fsSL --max-time 10 https://registry.npmjs.org/@openai/codex/latest 2>/dev/null |
    grep -o '"version":"[^"]*"' | head -n 1 | cut -d'"' -f4)"
case "$have" in
    ''|*[!0-9.]*) ;;
    "$latest") echo "codex $have is already up to date"; exit 0 ;;
esac
codex update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/30-pi" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v pi >/dev/null 2>&1 || { echo "pi is not installed"; exit 3; }
pi update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/40-prime-agent" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v prime-agent >/dev/null 2>&1 || { echo "prime-agent is not installed"; exit 3; }
prime-agent update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/50-herdr" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v herdr >/dev/null 2>&1 || { echo "herdr is not installed"; exit 3; }
# herdr refuses to update from inside one of its own sessions, which would
# fail every upd run started in a Herdr pane.
if [ "${HERDR_ENV:-}" = 1 ]; then
    echo "inside a Herdr session; run 'upd herdr' from a terminal outside Herdr"
    exit 3
fi
herdr update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/60-agy" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v agy >/dev/null 2>&1 || { echo "agy is not installed"; exit 3; }
agy update || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/70-agent-browser" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
command -v agent-browser >/dev/null 2>&1 || { echo "agent-browser is not installed"; exit 3; }
agent-browser upgrade || exit 1
AI_DEV_PAYLOAD_EOF

cat > "$AI_DEV_TMP/workstation/shared/ai-dev/upd/hooks/80-lsp" <<'AI_DEV_PAYLOAD_EOF'
#!/bin/sh
# upd hook. Exit 3 tells upd "skipped", so the tool's own exit code is never
# passed through: a 3 from the tool would read as a skip.
#
# The language servers behind the claude-lsp-plugins plugins, and the plugins
# themselves. typescript stays on latest because tsgo-lsp falls back to the
# global tsc, and only TS 7+ has the built-in server it runs.
command -v bun >/dev/null 2>&1 || { echo "bun is not installed"; exit 3; }
# 2>/dev/null: with no global packages bun prints an error here, not a path.
[ -x "$(bun pm bin -g 2>/dev/null)/pyright-langserver" ] || { echo "LSP servers are not installed"; exit 3; }
bun add -g typescript@latest pyright@latest || exit 1

command -v claude >/dev/null 2>&1 || exit 0
# Plugins the user uninstalled are left alone rather than failing the hook.
installed="$(claude plugin list 2>/dev/null)"
case "$installed" in *"@claude-lsp-plugins"*) ;; *) exit 0 ;; esac
claude plugin marketplace update claude-lsp-plugins || exit 1
for p in tsgo-lsp pyright-venv-lsp; do
    case "$installed" in *"$p@claude-lsp-plugins"*) ;; *) continue ;; esac
    claude plugin update "$p@claude-lsp-plugins" || exit 1
done
AI_DEV_PAYLOAD_EOF

chmod +x "$AI_DEV_TMP/workstation/shared/ai-dev/macos/ai-dev-setup-macos.sh"
# Run rather than exec: exec would drop the trap that cleans the unpacked copy.
"$AI_DEV_TMP/workstation/shared/ai-dev/macos/ai-dev-setup-macos.sh" "$@"
