# upd on Windows

[`upd`](../README.md#updating-with-upd) for native Windows. There is no Windows
version of the AI dev setup itself: you install the agent CLIs by hand, and
`upd` keeps the ones it finds up to date.

It is the same runner and the same hooks as on macOS and Linux
(`../upd/upd.sh`, `../upd/hooks/`), run by the bash that
[Git for Windows](https://git-scm.com/download/win) ships. Git for Windows must
be installed.

## Install

From a checkout, in PowerShell or cmd:

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File workstation\shared\ai-dev\windows\upd-setup.ps1
```

| Flag | Behavior |
|------|----------|
| (none) | Install, or update what changed since the last run |
| `-Status` | Survey the machine without changing anything |
| `-Uninstall` | Remove what the script installed |

No administrator rights are needed.

| Installed | What it is |
|-----------|------------|
| `%USERPROFILE%\.local\bin\upd` | `upd.sh`, unchanged. Git Bash runs it by name |
| `%USERPROFILE%\.local\bin\upd.cmd` | Launcher for cmd and PowerShell; hands `upd` to Git Bash |
| `%USERPROFILE%\.config\upd.d\NN-name` | The hooks, unchanged |
| `%LOCALAPPDATA%\upd\upd-scheduled.cmd` | What the Scheduled Task runs: `upd`, with its output appended to the log |
| Scheduled Task `ai-dev-upd` | Runs `upd` daily at 09:00 while you are signed in; a slot missed while the PC was off or asleep runs once it is back |
| `%USERPROFILE%\.local\bin` on the user `PATH` | Added only when missing |

The scheduled run logs to `%LOCALAPPDATA%\upd\upd.log`. To run it right away:

```powershell
Start-ScheduledTask -TaskName ai-dev-upd
```

## Usage

`upd`, `upd codex pi`, `upd --list` and `upd -h` work as on the other systems,
from cmd, PowerShell and Git Bash. See
[Updating with `upd`](../README.md#updating-with-upd) for the output, the exit
codes and how to add a hook. Your own hooks are `sh` scripts and run under Git
Bash, so a hook written on macOS or Linux works here when the tool it calls
does.

To turn a hook off, rename it to `NN-name.disabled`. Re-running the installer
leaves it alone.

## Differences from macOS and Linux

- `bash` on the Windows `PATH` is the WSL launcher, not Git Bash. The launcher
  therefore names Git's `bash.exe` by its full path, found when the installer
  runs. Re-run the installer if Git for Windows moves.
- There is no execute bit. Git Bash treats a file that starts with `#!` as
  executable, so keep the shebang line in a hook.
- The repository is checked out with LF line endings (`.gitattributes`). A hook
  saved with CRLF line endings fails to start.
- The [cliproxy-hub](../../cliproxy-hub/README.md) hook is not installed; that
  module has no Windows version.

## Troubleshooting

`codex update` fails with *The property 'OSArchitecture' cannot be found*,
with or without `upd`. Seen on Windows 11 with Windows PowerShell 5.1: the
PSReadLine 2.0.0 that ships with Windows defines its own
`System.Runtime.InteropServices.RuntimeInformation` type with only
`OSDescription`, and it shadows the real one that the Codex installer reads.
Updating PSReadLine fixes it:

```powershell
Install-Module PSReadLine -Force -SkipPublisherCheck -Scope CurrentUser
```

## Uninstall

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File workstation\shared\ai-dev\windows\upd-setup.ps1 -Uninstall
```

It removes the Scheduled Task, the launcher, the runner, the scheduled wrapper
and the hooks it installed. Hooks you added, `.disabled` files, the log and the
`PATH` entry stay.
