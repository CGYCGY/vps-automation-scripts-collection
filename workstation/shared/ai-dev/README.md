# AI Development Toolchain Setup

Bootstraps a VPS or local box with the author's AI coding-agent toolchain so it can be used for remote AI-assisted development.

**On a Mac?** Use [`macos/ai-dev-setup-macos.sh`](macos/README.md) instead. It installs the same toolchain through Homebrew and zsh.

## Quick Start

On a new server or device, download the standalone file and run it. It carries
everything — the setup script, the agent instructions and settings, the Claude
status line and the `cdp` fallback — so nothing else has to be fetched:

```bash
curl -fsSLO https://raw.githubusercontent.com/CGYCGY/vps-automation-scripts-collection/master/workstation/shared/ai-dev/ai-dev-standalone.sh
chmod +x ai-dev-standalone.sh
./ai-dev-standalone.sh
```

Or without touching disk, which works because the prompt reads the terminal
rather than standard input:

```bash
curl -fsSL https://raw.githubusercontent.com/CGYCGY/vps-automation-scripts-collection/master/workstation/shared/ai-dev/ai-dev-standalone.sh | bash
```

Run the setup as your normal user, not with `sudo`. It installs into `$HOME` and
invokes `sudo` itself only when apt packages are needed. Every flag documented
below is forwarded, so `./ai-dev-standalone.sh --status` surveys the machine.

The standalone unpacks into a temporary directory, runs from there and removes
it afterwards. It installs the same files as a checkout and is regenerated from
the same sources, so the two are interchangeable.

### From a Checkout

Working on the scripts themselves, or already have the repository on the box:

```bash
git clone https://github.com/CGYCGY/vps-automation-scripts-collection.git
cd vps-automation-scripts-collection
./workstation/setup.sh
```

That runs this setup as one module of the
[Linux workstation setup](../../linux/README.md), after its questions and
alongside git and the GitHub key, your projects and the agent skills.
`workstation/shared/ai-dev/ai-dev-setup.sh` can be run directly too. It is tracked as executable,
so a clone needs no `chmod` — unlike a raw download, which carries no file mode.

## What It Does

The script installs nvm and Node.js, Bun, Claude Code, Codex, Pi, Prime Agent, Herdr, Antigravity (`agy`), agent-browser, the author's shell aliases, the [`upd`](#updating-with-upd) updater, and the `cdp` project navigator from [CGYCGY/shell-utils](https://github.com/CGYCGY/shell-utils). It also configures the user shell paths required by those tools and deploys the tracked agent instructions to:

- `~/.claude/CLAUDE.md`
- `~/.codex/AGENTS.md`
- `~/.gemini/GEMINI.md`

agent-browser also downloads Chrome for Testing into `~/.agent-browser` and
installs the system libraries headless Chrome needs, so the agents can drive a
browser on a server with no desktop.

On Linux ARM64 (`aarch64`) agent-browser is skipped, with a note in the summary
and `skipped` in `--status`: Chrome for Testing has no Linux ARM64 build. Bring
your own browser there if you need one (see
[vercel-labs/agent-browser](https://github.com/vercel-labs/agent-browser)). An
agent-browser already installed with its browser is reported present.

It also installs the Claude Code status line from `claude/statusline-command.sh`
to `~/.claude/statusline-command.sh` (model, effort, context use, token counts
and cost) and points `statusLine` in `~/.claude/settings.json` at it. The rest of
`settings.json` is kept, and a `statusLine` the machine already has is never
replaced.

It merges the author's agent settings from `agent-settings/` into
`~/.claude/settings.json`, `~/.codex/config.toml` and `~/.pi/agent/settings.json`:
permission mode, theme, plugins, Claude's auto-compact window per model, no Claude co-author or session lines in
commits and PRs, the Codex status line, pi's compaction and
telemetry, and similar. The tracked keys win; every other
key the machine has is kept, including Codex's own `[projects."…"]` tables.
Model, effort and pi's provider are deliberately left out, because they change too often.

Claude Code gets language servers (LSP) for TypeScript and Python: go-to-definition,
find-references and type errors after each edit. The `lsp` step runs
`bun add -g typescript@latest pyright` and installs the `tsgo-lsp` and
`pyright-venv-lsp` plugins from
[CGYCGY/claude-lsp-plugins](https://github.com/CGYCGY/claude-lsp-plugins), which
use each project's own TypeScript 7 and `.venv`. On macOS it also installs the
official `swift-lsp`. Edit `LSP_PLUGINS` near the top of the script to change the list.

Before agent-browser installs, `agent-browser` is added to npm's
`allow-scripts` list in `~/.npmrc`. npm 11 skips the install scripts of global
packages that aren't on that list. Where agent-browser is skipped, so is this.

The source files live under `agent-instructions/`. Existing destination files are backed up with a timestamp before they are replaced, and reruns skip files that already match.

This is the author's toolchain. Edit the `APT_PACKAGES` and `ALIAS_DEFS` arrays near the top of `ai-dev-setup.sh` to customize the packages and aliases.

The three instruction files intentionally remain separate so each tool can use its own model identifiers and tool-specific guidance. Update the tracked copies before running the setup on another machine.

## Updating with `upd`

The setup only installs; `upd` updates. It is a command at `~/.local/bin/upd`
(source: `upd/upd.sh`) that runs the hooks in `~/.config/upd.d/`. Both this
setup and the [macOS one](macos/README.md) install the same runner and hooks,
and so does the [Windows installer](windows/README.md), which runs them under
Git Bash. On macOS a LaunchAgent also runs it daily at 09:00 and on Windows a
Scheduled Task does; on Linux you run it yourself.

| Hook | Runs |
|------|------|
| `10-claude` | `claude update` |
| `20-codex` | `codex update`, unless the npm registry's latest `@openai/codex` is the installed version |
| `30-pi` | `pi update` |
| `40-prime-agent` | `prime-agent update` |
| `50-herdr` | `herdr update`; skipped inside a Herdr session, where herdr refuses to update |
| `60-agy` | `agy update` |
| `70-agent-browser` | `agent-browser upgrade` |
| `80-lsp` | `bun add -g typescript@latest pyright@latest`, then updates the claude-lsp-plugins plugins |

A hook whose tool isn't installed is skipped. Other modules add their own:
the [cliproxy-hub client](../cliproxy-hub/README.md) adds `90-cliproxy-hub`.

| Command | Does |
|---------|------|
| `upd` | Run every hook |
| `upd codex pi` | Run only these hooks, by name without the `NN-`; still in file order |
| `upd --list` | List the hooks in run order, and the files it ignores and why |
| `upd -h` | Help |

An unknown name is an error that lists the valid names.

Hooks run one after another, each in its own process. A failing hook never
stops the rest. The output looks like this (colour only in a terminal):

```text
=== upd 2026-11-02 09:00:00 ===

[claude] ───────────────────────────────────────────────────
...claude's own output...
✓ claude  (12s)

[codex] ────────────────────────────────────────────────────
...
✗ codex  (exit 1, 3s)

[herdr] ────────────────────────────────────────────────────
herdr is not installed
– herdr  skipped

=== done in 1m12s: 5 ok, 1 failed, 1 skipped ===
  ✗ codex  (exit 1)
```

`upd` exits 1 when any hook failed. Skips don't count as failures.

### Adding Your Own Hook

A hook is an executable file in `~/.config/upd.d/` named `NN-name`: two digits,
a dash, then lowercase letters, digits and dashes. The number sets the order.
`upd` sets `PATH` (`~/.local/bin`, `~/.bun/bin`, Homebrew, then the system
directories) and nvm's default Node before the hooks run, because launchd
starts it without a login shell.

| Exit code | Means |
|-----------|-------|
| `0` | ok |
| `3` | skipped; print the reason yourself |
| anything else | failed |

```sh
#!/bin/sh
command -v mytool >/dev/null 2>&1 || { echo "mytool is not installed"; exit 3; }
mytool self-update || exit 1
```

Save it as, say, `~/.config/upd.d/50-mytool` and `chmod +x` it. End with
`|| exit 1` rather than `exec`ing the tool, so a tool that happens to exit 3
is not reported as skipped.

Files with any other name are ignored, so `*.bak`, `*~` and a `README` are
safe there. So is a file without the execute bit.

The setups own the hooks they install and overwrite them when they change.
To turn one off, rename it to `NN-name.disabled`: a re-run leaves it alone. To
change one, disable it and add your own under a new name.

### The Old `upd` Alias

`upd` used to be an alias in `~/.bash_aliases`, and an alias would hide the
new command. The `upd-alias` step removes every `alias upd=` line there,
including ones you edited, and prints the lines it removed. `~/.bash_aliases`
is backed up first. Open a new shell (or run `unalias upd`) before running
`upd`.

## Regenerating the Standalone File

`ai-dev-standalone.sh` and `macos/ai-dev-setup-macos-standalone.sh` are
generated. The sources stay the truth: `ai-dev-setup.sh`, `project-navigator.sh`,
`macos/ai-dev-setup-macos.sh`, `macos/project-navigator.zsh`,
`claude/statusline-command.sh`, `upd/upd.sh` and the hooks in `upd/hooks/`, the
three files under `agent-instructions/`, the three under `agent-settings/`, and
the repository's
`shared/lib/project-navigator-lib.sh`. A bundle unpacks them in the repository's
layout.
After editing any of them, rebuild both. A new hook must also be added to both
payload lists in `build-standalone.sh`; the build stops if one is missing.

```bash
./build-standalone.sh          # regenerate
./build-standalone.sh --check  # fail if the committed copy is stale
```

Commit the regenerated files with the change that caused them, or the published
one-liners keep installing the previous version of the instructions.

The build is deterministic — identical sources produce a byte-identical file,
and nothing timestamped goes into it — so rebuilding without a source change
leaves no diff, and `--check` is a reliable staleness test.

## Project Navigator

`project-navigator.sh` is fetched from shell-utils at install time so a new machine gets the current version; the copy tracked here is the offline fallback. It lands at `~/.project-navigator.sh` with an empty registry — the upstream entries are example paths — and `~/.bashrc` is made to source it. Register projects on the new machine with `cdp add <name>`, or all at once with the [projects module](../projects/README.md). The install code is shared with that module in `shared/lib/project-navigator-lib.sh`. An existing `~/.project-navigator.sh` is never overwritten, since it holds that machine's own registry.

Refresh the bundled fallback when upstream changes:

```bash
curl -fsSL https://raw.githubusercontent.com/CGYCGY/shell-utils/master/bash/profile-scripts/project-navigator.sh -o workstation/shared/ai-dev/project-navigator.sh
```

## Options

| Flag | Behavior |
|------|----------|
| `-y`, `--yes` | Install without the confirmation prompt |
| `--upgrade` | Also run a full apt dist-upgrade |
| `--status` | Survey the machine without changing anything |
| `--force` | Reinstall everything, ignoring detection |
| `--reset` | Discard saved progress from an interrupted run |
| `--no-skills` | Don't offer the agent skills at the end |

After a successful run, the script asks "Set up the agent skills too?" and, on
yes, runs [`../skills/skills.sh`](../skills/README.md); with `-y` it says yes
and passes `-y` on. The standalone file has no `skills.sh`, so it prints where
the skills come from instead. The workstation setups run it with `--no-skills`,
since the skills are their own module there.

## Environment Overrides

Versions float to the latest releases by default. Override them for one run:

```bash
NODE_VERSION=25.2.1 NVM_VERSION=v0.40.7 ./ai-dev-setup.sh
```

- `NODE_VERSION` accepts values supported by nvm, such as `24`, `25.2.1`, or `--lts`; its default is `node`.
- `NVM_VERSION` accepts an nvm tag such as `v0.40.7`; when unset, the latest release tag is detected.

## Detection and Resume Behavior

Before installing, the script surveys every component and shows what is present or missing. Re-running it skips detected components. If a run fails, completed steps are recorded under `${XDG_STATE_HOME:-$HOME/.local/state}/new-device-setup`; fix the cause and rerun to resume. The progress record is removed after a successful run.

Existing `new-device-setup` shell markers remain recognized for compatibility with machines bootstrapped under the script's former name.

## Post-install Authentication

Each coding agent authenticates separately. After installation:

```bash
claude          # browser OAuth
codex login     # browser OAuth
agy             # browser OAuth with Google
pi              # configure an API key
prime-agent     # configure an API key
herdr --help    # follow the tool's authentication guidance
exec bash -l    # reload shell configuration
upd             # verify the installed tools update successfully (upd --list shows the hooks)
cdp add <name>  # register this machine's projects
```
