# Workbench tools

Tracked in #43–#49. These tools are available from **Tools**; the command palette
also exposes the menu's commands and live panes across windows.

| Tool | Use |
| --- | --- |
| Command Palette | `⌘⇧P`, search by action, tab title or cwd, arrow keys and Return; Escape (or the close button) returns to the original window. Title matches rank above menu-path/cwd matches. Each command shows its current shortcut (remaps included; arrows as `⌥⌘←`). Commands unavailable in the original window are shown greyed and do nothing on Return. The shortcut is remappable in Settings → Keys. |
| File actions | Right-click a path or file URI for Finder, Quick Look, editor, path/URI copy, or a new terminal in the containing folder. Relative paths resolve against the pane's cwd; a `:line[:col]` suffix (also after a `file://` URI) is passed on. **Open in Editor** uses the file's default app when it is a known editor, else the first installed of VS Code, Cursor, Zed, Sublime Text, Windsurf, VSCodium, VS Code Insiders, a JetBrains IDE; Xcode only as the default app; TextEdit (no line) last. It is enabled only for text-like files. Plain (non-URI) paths stop at whitespace, so names with spaces need a `file://` URI or OSC 8 link. |
| Command notifications | Enable **Notify When Long Commands Finish** (Tools menu, or Settings → Terminal → Command Notifications, which also sets the minimum duration, default 10 s). A command notifies unless its pane is focused in the frontmost app. Clicking a notification reveals its originating pane by pane id; if the pane has closed it only brings Damson forward. Requires macOS notification permission. |
| Workspace presets | Save a named layout and reopen it in a new window. Saves folders, tab names/groups, splits and zoom; starts fresh shells. Existing sessions are preserved. Saving under an existing name (case-insensitive) asks before replacing it. Delete removes only the preset. In Standard mode the window's native tabs are saved together. |
| Agent Activity | Search explicit provider reports and Claude observations. Each row shows state, source (explicit report with receipt time, or Claude observation) and cwd. Waiting panes sort first, then failed reports, then the rest by title; Return reveals the exact pane. Refreshes every three seconds. Unreported supported launchers show unknown. |
| Project Summary | On-demand cwd, Git branch (or detached commit)/changed-file count and TCP listeners owned by the pane's foreground job. Refresh checks the same folder and re-reads the pane's current foreground job. Local browser links are candidates; HTTP is not inferred from a port alone. |
| Quick Terminal | **Show/Hide Quick Terminal** reuses a dedicated terminal window. Enable the global shortcut in Settings → Window → Quick Terminal (or Tools); it defaults to `⌃⌘` + grave accent and can be re-recorded there. Hiding orders out only that window and returns focus to the app it was summoned from. The window survives a restart as the quick terminal (hidden if it was hidden), and a hidden quick terminal keeps the app running when the last visible window closes. |

## Shell command lifecycle

Damson's shell integration emits OSC 133 `C` before a command runs and `D;status`
after it, then OSC 7 (the working directory) and `A` for the prompt. The terminal
records monotonic elapsed time, output boundaries and optional exit status. A new
prompt without an end marker cancels the incomplete record, never inventing success.
Duplicate end markers do not produce duplicate completion events. Any shell can
provide the same protocol itself.

It is injected automatically when a pane spawns zsh, bash or fish, without touching
the user's dotfiles; each shell runs its own startup files in its usual order first:

| Shell | How it is loaded |
| --- | --- |
| zsh | `ZDOTDIR` points at wrappers that forward to `~/.zshenv`, `~/.zprofile`, `~/.zshrc`, `~/.zlogin`. |
| bash 4+ | Started with `--posix`, so it reads `$ENV` instead of its startup files (login shells included). The script leaves POSIX mode, restores the user's `ENV`, and runs the login or interactive files itself. |
| bash 3.2 (`/bin/bash`) | Ignores `$ENV` in POSIX mode, so it is started with `--rcfile … -i`; the script runs `/etc/profile` and the first of `~/.bash_profile`, `~/.bash_login`, `~/.profile` when a login shell was asked for. The shell is not itself a login shell: `shopt login_shell` reads off and `~/.bash_logout` does not run. |
| fish | Our directory is prepended to `XDG_DATA_DIRS`; its `vendor_conf.d` script restores the variable. fish 4 emits these sequences natively, so the hooks only install on fish 3. |

bash's command start comes from a `DEBUG` trap (bash 3.2 has no `PS0`); an existing
`DEBUG` trap is chained, and `PROMPT_COMMAND` (string or array) is wrapped so the
user's prompt commands and `PS1` still see the command's `$?`. A bash given anything
other than `-l`, `--login` or `-i` (for example `bash -c`) is spawned unchanged.
`scripts/test-shell-integration.py` runs every supported shell on a real PTY.

## Provider-neutral agent reports

A CLI or its hook can write a report to its own terminal:

```sh
printf '\033]777;damson;agent;waiting\007'      # BEL or ST (ESC \\) terminated
```

The grammar is exactly `OSC 777 ; damson ; agent ; <state> BEL|ST`; anything else is
ignored, and an unrecognised state leaves the previous report in place. A hook whose
stdout is captured by the agent (Claude Code's hooks are) must write to `/dev/tty`
instead. Inside tmux, wrap it for passthrough
(`set -g allow-passthrough on`):

```sh
printf '\033Ptmux;\033\033]777;damson;agent;running\007\033\\' > /dev/tty
```

States: `running`, `waiting`, `idle`, `completed`, `failed`, `unknown`. `clear` removes the
report. The report is scoped to the emitting PTY and includes a receipt timestamp
in the activity panel. It takes precedence over a Claude observation for that
pane. Reports also appear in `pane-info` and `watch-agents`. Existing Claude
statuses remain unchanged when no explicit report exists.

`running`, `waiting` and `idle` map onto existing ambient/attention badges, and
`completed` and `failed` show as idle while the agent is still there. The activity panel
and protocol preserve all explicit states. A provider's
`completed` report is not proof that external validation passed, and does not
advance managed workflows. Inactivity is never interpreted as completion.

Adapters must emit new states as their tool progresses and `clear` when they no
longer own the pane. A report belongs to the process group that held the terminal's
foreground when it arrived (agent hooks run inside the agent's group). When that group
no longer exists the report is dropped, so an agent that exits or crashes without
`clear` reads as unreported rather than as running forever. Consequently a report sent
by a short-lived external command typed at the prompt expires when that command exits;
send it from the agent's own process, its hooks, or a shell builtin (`printf` in a
wrapper function belongs to the shell and lasts until `clear` or the shell exits).
Panes without a tty to ask keep reports until `clear`. Remote sessions must arrange for
reports to reach the local terminal (for example tmux passthrough).

### Program status (OSC 7501)

damson also accepts [OSC 7501](https://control-codes.page/proposals/osc-7501/), the status
protocol other terminals share, so a program that speaks it needs no hook:

```sh
printf '\033]7501;state=blocked:kind=permission:msg=%s\033\\' "$(printf 'Run tests?' | base64)"
```

| OSC 7501 | damson |
| --- | --- |
| `working` | `running` |
| `blocked` | `waiting` |
| `idle` | `idle` |
| `done` | `completed` |
| `error` | `failed` |

`msg`, or `kind` without one, is shown in Agent Activity and is the `waitingFor` of
`watch-agents` while the program is blocked. `progress`, `app` and `title` are accepted and
not shown. The query `OSC 7501 ; ? ST` is answered with the states and kinds above.

A program may report its workers under an `id`. The pane shows one state for all of them:
`blocked` if any is blocked, else `working` if any is working, else the program's own.

A pane with an OSC 7501 status ignores OSC 777 until that status is cleared. `working`,
`blocked` and `idle` end with the program or at the next shell prompt; `done` and `error`
stay until the next command starts. A terminal reset clears everything.

### Codex and Antigravity

Neither publishes a session record, so Settings → Agents → **Status hooks** installs
lifecycle hooks that send the reports above. Both buttons copy one script to
`~/Library/Application Support/Damson/agent-hooks/damson-agent-report` and merge entries
into the tool's own hooks file, leaving hooks damson did not write alone:

| Tool | File | Events → state |
| --- | --- | --- |
| Codex | `~/.codex/hooks.json` | `SessionStart`, `Stop` → `idle`; `UserPromptSubmit`, `PostToolUse` → `running`; `PermissionRequest` → `waiting`; `SessionEnd` → `clear` |
| Antigravity (`agy`) | `~/.gemini/config/hooks.json`, under `damson-status` | `SessionStart`, `Stop` → `idle`; `PreInvocation` → `running` |

Codex runs a new hook only after it is approved with `/hooks`. Codex starts hooks without
a controlling terminal (measured on codex-cli 0.179.0: `/dev/tty` fails while the parent
`codex` owns the pane's tty), so the script falls back to the terminal of its nearest
ancestor that has one. Antigravity has no event for an approval prompt, so its panes never
show `waiting`. Other launchers are not instrumented and remain unknown.

## Storage and limits

Workspace presets use a versioned JSON file at
`~/Library/Application Support/Damson/workspaces.json`, written atomically. They
exclude commands, shell history, scrollback and PTY identities, including when an
edited file supplies them. A file written by a newer format version, or one that
cannot be read, is reported and never overwritten. Missing folders follow the existing
session-restoration fallback (nearest existing parent, else home), and opening says which. Presets use current appearance/shell settings with saved per-pane zoom;
they do not snapshot a separate configuration profile.

The quick-terminal shortcut is a Carbon hotkey: only the exact chord is delivered, and
a chord without ⌘ or ⌃ is refused so it cannot swallow typing. A chord already used by
one of Damson's own shortcuts is refused in the recorder. macOS refuses a chord only when
it is already registered by the system or this app — another app's ordinary registration
of the same chord is not reported, so a silent clash is resolved by choosing a different
chord. A failed registration is reported and rolled back to the previous chord, or the
setting is turned off.

Project queries run off the main thread with a five-second process timeout
(SIGTERM, then SIGKILL; the panel does not wait for a pipe a grandchild still
holds) and a two-megabyte output cap. Timeouts, oversized status output ("more than
N"), missing folders, a missing Git (`/usr/bin/git` is used only when the developer
tools are installed, so the install dialog never appears; Homebrew git is the
fallback), a Git directory without a work tree, and other Git errors are each
reported as such, never as "not a repository". Git's stderr is read separately and
never counted as a status record. Listener discovery uses `lsof -g` on the pane's
foreground process group, so a server started by `npm run dev` (owned by a child of
the group leader) is found, while services in other process groups (background jobs,
other panes) are not listed. Each listener names its owning command and pid.
These are local tools: remote file URI actions are disabled, and remote Git/SFTP inspection
is not provided.

## Verification (2026-10-27)

- `swift build --product damson`: passed.
- Targeted terminal/agent/control regression selection: 165 tests, zero failures,
  one existing environment-dependent skip.
- `python3 scripts/test-shell-integration.py`: real interactive zsh emitted start
  markers and exit codes 1/0 without sourcing user configuration.
- `python3 scripts/test-workbench-live.py --pid PID --runtime DIR`: all six
  provider report transitions passed against an isolated current-build app, with
  exact-pane reveal and cleanup.
- Native GUI: command palette → split; save named workspace → reopen in a new
  window with the original preserved; Unicode/space filename → Quick Look with
  correct contents; explicit waiting report → activity list; project fixture →
  branch `audit`, exactly two changed files, correct owned TCP listener; dedicated
  quick-terminal window hide/show without closing it.

Remaining release checks: notification banner delivery and click routing with
macOS authorization, physical global-hotkey delivery while another app is active,
and editor-specific line navigation. Synthetic per-app keyboard input does not
establish global-hotkey delivery. No production install or release was performed.
