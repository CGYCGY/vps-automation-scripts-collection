# Updating the Hub Model List

A runbook for an agent. Follow it to add or remove models in the list that pi
and prime-agent get from the hub.
Claude Code's own picker is handled differently: see
[Claude Models](#claude-models).

The list is one public gist file:

- page: https://gist.github.com/CGYCGY/9a7b2f38828b8491a4aa6a886abb2b8f
- raw: `https://gist.githubusercontent.com/CGYCGY/9a7b2f38828b8491a4aa6a886abb2b8f/raw/cliproxy-hub-models.json`

Every machine reads it through `cliproxy-hub-sync` (see [README.md](README.md#model-sync)).

## Rules

- **The gist is public.** Never put a hub address, hostname, IP, key, token
  or email in it, nor in any command output you paste anywhere. Only model
  data goes in.
- **Never print the key.** Read it from the key file inside the command that
  uses it, as below. Don't `cat` it, `echo` it, or pass it as an argument.
- **Never guess a number.** Every `contextWindow`, `maxTokens`, `input` and
  thinking level comes from a source named in step 3.
- Model order is preference order. The first model is the default for any
  machine whose default model is gone.

## Steps

### 1. Get the hub's model ids

On a machine set up by `cliproxy-hub.sh`:

```bash
cfg=~/.config/cliproxy-hub/config.json
url="$(jq -r .url "$cfg")"; url="${url%/}"
key="$(jq -r .keyFile "$cfg")"
{ printf 'Authorization: Bearer '; tr -d '\r\n' < "$key"; printf '\n'; } |
    curl -fsS --max-time 15 -H @- "$url/v1/models" | jq -r '.data[].id' | sort
```

`key` holds the key file's path, not the key. curl reads the header from
stdin, so the key is never in a process list.

Also get the current list, and what this machine has now:

```bash
curl -fsSL https://gist.githubusercontent.com/CGYCGY/9a7b2f38828b8491a4aa6a886abb2b8f/raw/cliproxy-hub-models.json > /tmp/models-current.json
cliproxy-hub-sync --json | jq -r '.models[].id'
```

### 2. Decide what changes

- Add only models the hub lists in step 1. The sync drops any others anyway.
- The user's current policy: **GPT-6 and newer only**. Leave out older GPT
  models and Claude models (Claude Code reaches those directly; see
  [Claude Models](#claude-models)).
- Remove a model the hub no longer lists, or one the user asks to drop.
- Ask the user when the order of a new model isn't obvious.

### 3. Look up each new model's details

Use one of these, and say which one you used:

- `pi --list-models <search>`. Read the rows of pi's built-in `openai` or
  `openai-codex` providers, not `hub`: they come from pi's own catalog.
  Columns: `context` is `contextWindow`, `max-out` is `maxTokens`, `images:
  yes` means `input: ["text", "image"]`, `thinking: yes` means
  `reasoning: true`. `272K` is `272000`.
- OpenAI's model docs (developers.openai.com / platform.openai.com) for the
  same facts, and for which reasoning efforts the model accepts.

`thinkingLevelMap` maps a pi thinking level to the effort sent to the model.
The current entries use `{"xhigh": "xhigh"}` so pi offers `xhigh`. Add it only
when the source says the model accepts `xhigh`. If a fact can't be found, stop
and ask the user; don't fill it in.

### 4. Test each new model through the hub

One line per new model, on a machine where Codex uses the hub:

```bash
codex exec --skip-git-repo-check -m <id> "reply with just: ok"
```

Drop any model that doesn't answer, and tell the user.

### 5. Write and check the candidate

Write the whole new file (start from `/tmp/models-current.json`), then:

```bash
cliproxy-hub-sync --check /tmp/models-new.json
```

It prints `ok: N models: ...` or the first problem. Fix it and run it again
until it says ok. Show the user the diff:

```bash
diff <(jq . /tmp/models-current.json) <(jq . /tmp/models-new.json)
```

### 6. Publish and confirm

```bash
gh gist edit 9a7b2f38828b8491a4aa6a886abb2b8f -f cliproxy-hub-models.json /tmp/models-new.json
cliproxy-hub-sync
```

The sync prints the change, like `pi: +gpt-6.2-sol −gpt-6-astra`. The raw URL
can lag a minute or two behind the edit; if it still says `up to date`, wait
and run it again. Then try one new model for real:

```bash
pi --model hub/<id> -p "reply with just: ok"
```

Other machines pick the change up on their next `upd`, through the hook
`90-cliproxy-hub`.

## Schema

Version 1. Every field not listed here is an error, at any level.

```json
{
  "version": 1,
  "compat": {
    "pi": { "supportsStrictMode": true },
    "prime-agent": { "supportsStrictMode": true }
  },
  "models": [
    { "id": "gpt-6.1-sol", "reasoning": true, "thinkingLevelMap": {"xhigh": "xhigh"},
      "input": ["text", "image"], "contextWindow": 272000, "maxTokens": 128000 }
  ]
}
```

| Field | Rule |
|-------|------|
| `version` | `1` |
| `compat` | Optional object. Keys: `pi`, `prime-agent` |
| `compat.<tool>` | Object of flags, each `true` or `false`. Only the six flags below |
| `models` | Non-empty array, at most 200 |
| `models[].id` | Required. Letters, digits, `.` `_` `-`; at most 100. Unique |
| `models[].name` | Optional. A display name of 1-100 characters, no control characters |
| `models[].reasoning` | Optional. `true` or `false` |
| `models[].thinkingLevelMap` | Optional object. Keys and values from `off`, `minimal`, `low`, `medium`, `high`, `xhigh` |
| `models[].input` | Optional. Non-empty list of `"text"` and `"image"`, no repeats |
| `models[].contextWindow` | Optional. Whole number, 1 to 10000000 |
| `models[].maxTokens` | Optional. Whole number, 1 to 10000000, not above `contextWindow` |

Compat flags: `supportsMidConvoEffort`, `supportsStrictMode`,
`supportsToolSearch`, `supportsAdditionalTools`,
`supportsMidConvoSystemMessages`, `supportsOpenAIGrammarTools`.

The sync builds its output from these fields only, so nothing else in the
gist ever reaches a machine.

## Turning a Compat Flag On or Off

Compat flags tell pi or prime-agent what the hub's Responses API supports.
They are set per tool.

1. Change the flag under `compat.pi` or `compat["prime-agent"]`. Set it to
   `false`, or remove it, to turn it off. A flag not in the list above is
   rejected; adding a new one needs a change to `cliproxy-hub-sync` first.
2. Check and publish as in steps 5 and 6. The sync reports `compat changed`.
3. Verify: `jq '.providers.hub.compat' ~/.pi/agent/models.json` (or
   `~/.prime/agent/models.json`) shows the new value. Then run a prompt that
   uses the feature, such as a tool call, with
   `pi -p "list the files here"`, and check it works.
4. If it breaks, put the old value back the same way.

## Claude Models

Normally there is nothing to maintain. No machine turns on Claude Code's
gateway discovery, and the hub doesn't filter Claude models, so `/model` shows
the list that ships with Claude Code. A Claude Code update brings new models
into it.

When Anthropic ships a new Claude model:

1. On a client, update Claude Code (`claude update`), start a new session
   and open `/model`. If the model is there, you're done.
2. If it isn't there yet, `claude --model <id>` still reaches it, once the
   hub knows it (see step 3). Usually wait a day or two for the update. Do the
   rest only if the user wants it in the picker before then.
3. Update the hub, so it knows the model: on macOS `brew upgrade cliproxyapi`
   and restart it, on Linux run `cliproxy-hub-server.sh` again (see
   [server/README.md](server/README.md#restart-and-logs)). Check that the
   hub lists it, with the step 1 command above.
4. On the hub machine, add this to `~/.cli-proxy-api/config.yaml`. The hub
   reloads the file by itself.

   ```yaml
   oauth:
     excluded-models:
       claude:
         - "claude-3-*"
         - "claude-*-4-*"
         - "claude-opus-5"
         # ...every Claude id the hub lists except the newest of each family
   upstream:
     claude:
       disable-cloaking-model-list: true
   ```

   Put `excluded-models` under the existing `oauth:` key, not in a second
   one. Discovery shows every Claude id the hub lists. Without these keys the
   picker would show every old version, plus GPT models under fake
   `claude-fable-5-dd-…` names. Excluded models are also refused, so a
   Claude Code row that still points at an old version stops working until
   step 6.
5. On each client that should show it, add
   `"CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY": "1"` to `env` in
   `~/.claude/settings.json` and start a new session. The model shows as
   "`<name>` · From gateway". Fable is a special case: while the hub lists any
   Fable model, Claude Code shows only the gateway's Fable rows and hides its
   own.
6. Once Claude Code updates and lists the model, undo steps 4 and 5: remove
   the env var on each client, delete `~/.claude/cache/gateway-models.json`,
   remove the two hub keys, then start a new session and check `/model`.

A running session, and any `claude` it starts, keeps the env var it started
with. Check in a new terminal.

A model can be refused even though the hub lists it. The hub tells Anthropic
that requests come from a fixed Claude Code version, unless the caller is
Claude Code itself. A new model that needs a newer version then fails for pi
or scripts, but not for Claude Code. Updating the hub usually fixes this.
