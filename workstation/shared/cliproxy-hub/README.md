# cliproxy-hub Client

Points the agent CLIs on this machine at a cliproxy-hub: one
[CLIProxyAPI](server/README.md) server on your tailnet that holds the Claude
and Codex logins and serves them to every machine. It configures whichever of
`claude`, `codex`, `pi` and `prime-agent` are installed, then keeps the pi and
prime-agent model lists up to date on every `upd`.

To run a hub, see [server/README.md](server/README.md).

```bash
./workstation/shared/cliproxy-hub/cliproxy-hub.sh            # run it alone
./workstation/shared/cliproxy-hub/cliproxy-hub.sh --status   # survey, change nothing
./workstation/shared/cliproxy-hub/cliproxy-hub.sh --undo     # take it all out again
```

It also runs last in the [Mac setup](../../macos/README.md) and the
[Linux setup](../../linux/README.md). There it is optional: one question,
"Point the agent CLIs at a cliproxy-hub?", default no, so `-y` skips it. Run
alone, it doesn't ask.

## Options

| Option | Meaning |
|--------|---------|
| `--status` | Per tool: is the hub its default, and is its key file readable. Also the config, the sync, the upd hook and the model count |
| `--undo` | Remove what the module set (see [Undo](#undo)) |
| `--no-test` | Skip the real prompts at the end |
| `-y` | Take the defaults. The hub URL and key file must then come from below |
| `-h` | Help |

## The Hub

Two things: the hub's URL and a file holding its access key. The first source
that names each one wins:

1. `CLIPROXY_HUB_URL` and `CLIPROXY_HUB_KEY_FILE`
2. `cliproxy-hub.json` beside the script. It is gitignored: copy
   `cliproxy-hub.example.json` to start one
3. `~/.config/cliproxy-hub/config.json`, written by an earlier run
4. Asking

```json
{ "url": "https://hub.example.ts.net:8317", "keyFile": "~/.config/cliproxy-hub/access-key" }
```

- **URL:** `http://` or `https://`, a host and an optional port. No path, but a
  trailing `/` is fine.
- **Key file:** must exist, be readable and not be empty. A warning shows when
  group or others can read it. The file is used where it is, never copied. `~`
  is expanded, and the path is stored in full.
- **No key file?** Leave the question empty. The setup then asks you to paste
  the key, with the input hidden, and saves it to
  `~/.config/cliproxy-hub/access-key` (mode 600). A hub's key comes from its
  server; `tailscale file cp` is an easy way to send it over.

The URL and key file path go to `~/.config/cliproxy-hub/config.json`. The key
itself is never in it. Every tool reads the key by running `cat` on the file.

## What It Writes

`<URL>` is the hub URL without the trailing `/`, and `<KEY>` is the key file's
full path. Every other setting in these files stays as it is.

| Tool | File | Set |
|------|------|-----|
| Claude Code | `~/.claude/settings.json` | `env.ANTHROPIC_BASE_URL = <URL>`, `env.ENABLE_CLAUDEAI_MCP_SERVERS = "false"`, `apiKeyHelper = "cat '<KEY>'"`, `promptCacheTtl = "1h"`, and `"Artifact"` once in `permissions.deny`. `env.ANTHROPIC_AUTH_TOKEN` and `env.ANTHROPIC_API_KEY` are removed with a warning, because they override the helper |
| Codex | `~/.codex/config.toml` | `model_provider = "hub"` at the top level (an existing one is replaced), and the `[model_providers.hub]` and `[model_providers.hub.auth]` tables below. `model` is left alone |
| pi | `~/.pi/agent/models.json` | `providers.hub`, whole: `baseUrl = <URL>/v1`, `api = "openai-responses"`, `apiKey = "!cat '<KEY>'"`, the gist's pi compat flags and the synced models |
| pi | `~/.pi/agent/settings.json` | `defaultProvider = "hub"`. `defaultModel` stays if the hub list has it, else becomes the first model |
| prime-agent | `~/.prime/agent/models.json`, `settings.json` | The same as pi, with prime-agent's compat flags. Other providers stay |

`PI_CODING_AGENT_DIR` moves pi's files, as it does for pi. A custom pi folder
is stored as `piDir` in `~/.config/cliproxy-hub/config.json`, because `upd`
runs the sync without your shell's variables. Later runs use the variable when
it is set, else `piDir`.

The Codex tables:

```toml
[model_providers.hub]
name = "hub"
base_url = "<URL>/v1"
wire_api = "responses"

[model_providers.hub.auth]
command = "sh"
args = ["-c", "cat '<KEY>'"]
```

Also installed: `~/.local/bin/cliproxy-hub-sync` and the upd hook
`~/.config/upd.d/90-cliproxy-hub`. If you turned the hook off by renaming it
to `90-cliproxy-hub.disabled`, it stays off.

Running again picks up tools installed since the last run and puts the owned
settings back. When nothing differs, no file is touched. Before the first
change to a file, a copy is kept beside it as `<file>.pre-cliproxy-hub`.
Writes go through a temp file in the same folder, so a file is never half
written, and keep an existing file's mode. A file that isn't valid JSON or TOML is
named and left alone; the other tools are still set up.

## Claude's Model Picker

Claude Code's `/model` list comes from Claude Code itself: the list each
release ships. Through the hub it stops downloading the newest list from
Anthropic. A new model shows once Claude Code updates, usually within a day
or two. Until then, `claude --model <id>` reaches it.

Claude Code can build the picker from the hub instead
(`CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY`), but the script doesn't turn
that on. It adds "From gateway" rows next to the normal ones, and replaces the
normal Fable row. Use it only for a model Claude Code is late with, and turn it
off again; see [UPDATING-MODELS.md](UPDATING-MODELS.md#claude-models).

## The Real Test

At the end it checks the hub with `GET <URL>/v1/models`. It tells "no answer"
(hub down, or not on the tailnet) apart from "key refused" (HTTP 401). Then it
sends one short prompt through each tool that now uses the hub and shows ✓ or
✗:

```
claude -p "reply with just: ok"
codex exec --skip-git-repo-check "reply with just: ok"
pi -p "reply with just: ok"
prime-agent -p "reply with just: ok"
```

Each has 120 seconds. Skip all of it with `--no-test` or `CLIPROXY_HUB_TEST=no`.

## Model Sync

pi and prime-agent need a list of the hub's models. The list lives in a public
gist, so one edit updates every machine:
[cliproxy-hub-models.json](https://gist.github.com/CGYCGY/9a7b2f38828b8491a4aa6a886abb2b8f).
To change it, follow [UPDATING-MODELS.md](UPDATING-MODELS.md).

`cliproxy-hub-sync`:

1. reads the hub from `~/.config/cliproxy-hub/config.json`. If neither pi nor
   prime-agent has a hub provider, it says so and stops there with exit 0,
   without going online
2. fetches the gist and checks it strictly (see the schema in
   [UPDATING-MODELS.md](UPDATING-MODELS.md#schema)). Anything unknown is an
   error, so a changed gist can't slip in a command, a header or another URL
3. asks the hub for its models (`/v1/models`) and keeps the gist models the
   hub serves, in gist order. It stops if none are left
4. rewrites `models` and `compat` of `providers.hub` in each tool's
   `models.json`, only where that provider is already there. When the tool's
   default is a hub model that is gone, the first one becomes the default

It prints one line per tool, like `pi: +gpt-6.2-sol −gpt-6-astra` or
`pi: up to date`. If anything fails (network, a bad gist, the hub down), every
file stays as it was and it exits 1.

| Command | Does |
|---------|------|
| `cliproxy-hub-sync` | Update the lists |
| `cliproxy-hub-sync --dry-run` | Show the changes, write nothing |
| `cliproxy-hub-sync --hook` | As the upd hook runs it: exit 3 instead of 0 when there is nothing to sync |
| `cliproxy-hub-sync --check FILE` | Check a candidate gist file offline and name its first problem |
| `cliproxy-hub-sync --json` | Print the checked, hub-filtered list, write nothing |

`CLIPROXY_HUB_MODELS_URL` points it at another list, for testing (a `file://`
URL works). pi's folder is `PI_CODING_AGENT_DIR`, else `piDir` from
`config.json`, else `~/.pi/agent`.

The setup runs the sync itself. If it fails then, Claude and Codex are still
set up. pi and prime-agent keep the list they had, or are left off the hub if
they had none; the summary says to run the module again.

### The upd Hook

`~/.config/upd.d/90-cliproxy-hub` runs `cliproxy-hub-sync` as part of `upd`.
It reports "skipped" on a machine without `~/.config/cliproxy-hub/config.json`,
and on one where only Claude and Codex use the hub, so `upd` doesn't fail
there while the machine is off the tailnet. `upd` itself comes from the
[AI dev setup](../ai-dev/README.md).

To turn the hook off, rename it to `90-cliproxy-hub.disabled`. A later run of
the setup leaves it off, and `--status` shows it as disabled by you.

## Status

`--status` shows:

| Row | Present when |
|-----|--------------|
| `hub-config` | `~/.config/cliproxy-hub/config.json` has a URL and key file. `partial` when `PI_CODING_AGENT_DIR` differs from the pi folder the sync uses |
| `hub-key` | The key file is readable and not empty (`partial` when others can read it) |
| `hub-sync` | `~/.local/bin/cliproxy-hub-sync` matches this checkout's |
| `hub-upd-hook` | The hook matches this checkout's and `upd` is installed. `skipped` when you disabled it |
| `hub-models` | pi or prime-agent has a hub model list; shows the counts |
| `hub-<tool>` | The tool uses the hub by default and its key file is readable. `skipped` when the tool isn't installed |

A single `cliproxy-hub missing` row shows instead on a machine that never used
a hub.

## Undo

`--undo` removes:

- **Claude:** the keys above, but only those that still hold a value the
  module set. It checks against the URL and key file in
  `~/.config/cliproxy-hub/config.json` and those from the environment and
  `cliproxy-hub.json`, so changing those since the setup doesn't leave Claude
  on the hub. `"Artifact"` stays in `permissions.deny`.
- **Codex:** the `model_provider = "hub"` line and the hub tables.
- **pi and prime-agent:** `providers.hub`, and `defaultProvider` and
  `defaultModel` when they point at the hub. pi's folder is the `piDir` the
  setup stored, if any.
- `cliproxy-hub-sync`, the upd hook and `~/.config/cliproxy-hub/config.json`.

A file the module created, and that is empty without its settings, is
deleted. It keeps the key file and the `*.pre-cliproxy-hub` backups, and says
so, and a `90-cliproxy-hub.disabled` you made. Values the module replaced, such as an earlier `model_provider` or
`defaultModel`, are in those backups.

## Answers Up Front

| Variable | Values |
|----------|--------|
| `CLIPROXY_HUB_SETUP` | `yes` / `no`: set up the hub client. Asked only by `workstation/setup.sh` |
| `CLIPROXY_HUB_URL` | the hub, e.g. `https://hub.example.ts.net:8317` |
| `CLIPROXY_HUB_KEY_FILE` | the file holding the hub's access key |
| `CLIPROXY_HUB_TEST` | `no`: skip the real prompts, like `--no-test` |
| `CLIPROXY_HUB_MODELS_URL` | the model list the sync reads (default: the gist) |
| `PI_CODING_AGENT_DIR` | pi's config folder (default: `piDir` from an earlier run, else `~/.pi/agent`) |
