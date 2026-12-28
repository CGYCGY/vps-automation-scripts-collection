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
