<p align="center"><a href="README.ko.md"><b>한국어 소개 및 설치 방법</b></a> · <a href="https://damson.app/en">Website</a></p>

<p align="center">
  <a href="assets/damson-promo-en.mp4">
    <img src="assets/damson-promo-en.gif" alt="Damson: a 4.8-second tour of the native macOS terminal and split-pane workspace" width="960">
  </a>
  <br>
  <b>One terminal. Your whole crew.</b><br>
  <a href="assets/damson-promo-en.mp4">Watch the 4.8-second film</a> ·
  <a href="assets/damson-promo-ko.mp4">Korean version</a> ·
  <a href="assets/screenshots/split-workspace.png">Actual app screenshot</a> ·
  <a href="https://damson.app/en/features/screen-effects">Explore 14 screen effects</a>
</p>

# Damson

**The terminal built only for macOS.**

No cross-platform compromises. Damson is written in Swift with Metal and CoreText, targeting exactly one platform — so scrolling glides the way it does in Safari, Korean input never drops a syllable, and every frame is drawn on the GPU. Things that should be a given in a Mac app, finally a given in a terminal.

<p align="center">
  <a href="https://github.com/hulryung/damson/releases/latest"><b>Download the latest release (.dmg)</b></a><br>
  macOS 13 Ventura or later · Notarized by Apple · Optional automatic updates
</p>

## Why Damson exists

There are plenty of good terminals, but most of them are cross-platform apps. Built on the lowest common denominator of Linux, Windows, and macOS, they always feel slightly off on a Mac: trackpad momentum scrolling stutters, the first letter vanishes when you start typing Korean, and system shortcuts and menus don't behave like the rest of your apps.

Damson starts from the opposite end: **it will never support any platform other than macOS.** In exchange, it uses ProMotion 120 Hz displays, the Korean IME, trackpad gestures, and native menus directly — no abstraction layer in between. The goal isn't "surprisingly smooth for a terminal." It's **a well-made Mac app that happens to be a terminal.**

## What makes it different

- **Scrolling feels like a Mac.** ProMotion 120 Hz, per-pixel scrolling, momentum and rubber-banding — the same feel as scrolling a web page in Safari.
- **Korean input just works.** Type as fast as you like; the first jamo never disappears and compositions never tangle. We tracked down the subtle timing races in the macOS Korean IME and fixed them, and in-progress compositions render right where they belong.
- **The GPU draws everything.** The Metal renderer handles truecolor, bold/underline/strikethrough/hyperlinks, double-width CJK, and color emoji (including ZWJ sequences and flags). Symbols your font lacks — like ④ — still show up through font fallback.
- **Proportional text, if you want it.** Turn on *View ▸ Proportional Text* (⌃⌘T) and prose is drawn in a proportional font of your choice, while box borders, rules, icons, and column starts stay on the fixed-width grid. *Settings ▸ Appearance ▸ Compare Fonts…* shows every combination side by side. Programs still see an ordinary terminal; only the drawing changes.
- **The fundamentals of an all-day tool.** Tabs and split panes (split, rearrange, switch), a settings UI, session restore that brings everything back when you relaunch, optional automatic updates, and a `damson-cli` for scripted control.

Right-click inside a terminal for copy/paste, select all, copy last command output
(requires shell integration), find, return to the prompt, working-folder actions,
and pane splits.

Drop files or folders on a pane to type their paths there, escaped for the shell.
Agents such as Claude Code take a dropped image the same way.

Hold **⌘** over a web link or an existing local path to highlight it, then click
to open it in the default app. You can click any highlighted row of a wrapped
link, even when a terminal program handles mouse input.
Links to other apps (`vscode:`, `ssh:`…) ask first, and files that would run, such as apps
and scripts, are shown in Finder instead of being opened.
Right-click a link to open or copy its address. On an existing
file path or local `file://` URI, choose **Reveal in Finder** to open its containing
folder with the file selected, or open the file and copy its path/URI. Relative
paths resolve against the terminal's working directory. Remote and missing file
URIs can be copied, but cannot be opened through these file actions.

Text copied in vim, tmux or another program, over SSH too, reaches the Mac clipboard when the
program uses OSC 52. Programs cannot read the clipboard this way, and **Settings → Terminal →
Selection** turns it off. To have the theme follow Light and Dark Mode, turn on **Settings →
Appearance → Match macOS appearance** and pick a theme for each.

The **Tools** menu adds a searchable command palette (`⌘⇧P`), named workspace
presets, agent activity, project context, opt-in command-completion notifications,
and a reusable quick terminal. File context menus include Quick Look and editor
navigation. See [Workbench tools](docs/WORKBENCH.md) for usage, reporting hooks,
and validation limits.

## Who it's for

- **Developers who keep a terminal open all day on macOS.** If it's the window you stare at the longest, it should be the best-made window you own.
- **Developers who work in Korean.** Commit messages, chat, docs — you shouldn't have to brace yourself every time you type 한글 in a terminal.
- **People running CLI AI coding agents.** If you keep agents like Claude Code running across several panes, smooth rendering under fast output streams and rock-solid splits make a difference you can feel.
- **People who won't give up the native Mac feel.** If you expect system shortcuts, menus, and gestures to work exactly like every other Mac app.

## Download

Grab the latest `.dmg` from [GitHub Releases](https://github.com/hulryung/damson/releases/latest) and drop it into Applications. Or install it with Homebrew:

```sh
brew install --cask hulryung/tap/damson
```

Automatic update checks are off until you turn them on in **Settings → Advanced → Automatic Updates**. Versions after 0.15.2 ask you at first launch. You can also choose **Check for Updates…** from the Damson menu at any time.

- Requires macOS 13 Ventura or later
- Developer ID signed and notarized by Apple

Damson is in active beta. The developer uses it as their daily-driver terminal and polishes it through daily dogfooding.

## Tab placement

In **Settings → Window**, choose **Compact** and set **Tab Bar Position** to **Top** (beside the traffic lights), **Bottom**, **Left**, or **Right**. The change applies to open Compact windows. Sidebars list tabs from top to bottom. Drag the inner edge to resize a sidebar or double-click it to restore the default width. The version stays at the bottom as you scroll through the tabs. Enable **Auto-hide Tab Sidebar** to keep just the start of each title visible. Hover to expand over the terminal without resizing its grid.

**Tab Transition** controls clicks and keyboard switches. With **Slide**, the next tab enters from the right (⌘→ or swipe left) and the previous tab enters from the left (⌘← or swipe right), even with a sidebar. **Crossfade** adds a short horizontal push, and **None** switches instantly. On the terminal, horizontal swipes follow your fingers in every layout.

## Running AI agents in Damson

Damson can open, label and observe panes running Anthropic's `claude`, and there's a Claude
Code skill that teaches Claude how to drive it. Ask for "a tab per task" and you get one
labelled tab per piece of work, grouped so the whole run folds or closes as a unit — and a
notification when one of them is blocked waiting on you.

**Settings → Agents → Setup** does the whole install: it links the command-line tools onto
your `PATH` and installs the skill for Claude Code, or the `/damson-orchestration` prompt for
Codex, which has no plugin system. Press the buttons again later to update.

By hand, for Claude Code:

```sh
claude plugin marketplace add hulryung/damson
claude plugin install damson-orchestration@damson
```

Damson is a terminal emulator, so its repository is large. If you'd rather not have all of it
checked out for one skill, take just the plugin (about 250 KB):

```sh
claude plugin marketplace add hulryung/damson --sparse .claude-plugin plugins
```

The skill drives command-line tools that ship inside the app, at
`Damson.app/Contents/Resources/`. Settings → Agents → Setup links them into `~/.local/bin`
without `sudo`; by hand, anywhere on your `PATH`:

```sh
ln -sf /Applications/Damson.app/Contents/Resources/damson-cli      ~/.local/bin/
ln -sf /Applications/Damson.app/Contents/Resources/damson-crew     ~/.local/bin/
ln -sf /Applications/Damson.app/Contents/Resources/damson-computer ~/.local/bin/
```

Symlinks rather than copies: they follow the app when it updates, so the CLI never ends up
older than the app it talks to.

`damson-cli` addresses panes one at a time; `damson-crew` runs a whole list of tasks and
waits for the one that needs you:

```sh
damson-crew run    --tasks tasks.json --group refactor
damson-crew watch  --tasks tasks.json --notify --focus
damson-crew close  --group refactor --yes
```

`tasks.json` is just a list. Each `name` becomes the tab's label, so you can tell the run
apart at a glance. Give a task a `repo` instead of a `cwd` and a git worktree is made for it:

```json
[
  {"name": "review-api", "cwd": "~/dev/api", "prompt": "review the auth changes"},
  {"name": "fix-parser", "repo": "~/dev/core", "branch": "agent/fix-parser",
   "prompt": "fix the failing parser tests", "command": ["codex"]}
]
```

Task names must be unique within a list. Different groups can reuse the same task names;
retrying a task within its group reattaches to the existing tab.

**It is not tied to Claude.** Worktree support is per-tool and inconsistent — `claude -w`,
`grok --worktree=<name>`, nothing at all in `codex` or `cursor-agent` — so damson-crew makes
the worktree itself and starts the agent in it. The prompt is appended as the last argument,
which `claude`, `codex`, `grok` and `cursor-agent` all accept; a tool that wants it behind a
flag takes `{prompt}` in its `command`.

`close --remove-worktrees` tidies them up afterwards, and **never forces**: git refuses to
remove a worktree holding uncommitted or untracked files, and that refusal is reported rather
than worked around. Teardown cannot destroy an agent's unsaved work.
Crew records ownership in git's worktree metadata. Reused user-created worktrees are
preserved; shared worktrees remain until the last owning group releases them. Cleanup also
checks for panes using the worktree in other running Damson instances. Worktrees created by
older versions without ownership records are preserved rather than adopted automatically.
Use `--worktree-root DIR` to override the location for a run.

When cleanup cannot complete, `close` reports the reason and exits nonzero. Once the cause
is resolved, repeat `close --remove-worktrees --tasks FILE --group NAME --yes`; cleanup can
continue even if the group's tabs were already closed. Missing or
invalid task files are rejected before any tabs are closed.

Agents run with `--dangerously-skip-permissions` by default, so a task runs through instead
of stopping to ask — an agent waiting on an approval is the most common way a run stalls.
That does mean agents edit files and run commands without asking; **Settings → Agents** turns
it off, along with the default agent, the notification behaviour, and where worktrees go.
It also decides where a run's tabs appear: beside yours in the window in front (the default),
or together in a window of their own — `damson-crew run --new-window` asks for that once.

`damson-cli --pane ID reveal-pane` selects the exact pane and brings its owning window
and tab forward. `watch --focus` uses this command; update the app and bundled CLIs together.

One caveat worth knowing before you plan around it: **the watching half is Claude-only.**
`watch --notify` works by joining a pane to Claude Code's own session records, so agents from
other tools open, get labelled and grouped, and run — but never raise a "blocked on you"
alert, because nothing publishes that state.

### Completing a multi-agent project

For a request such as “build a game with several agents”, the orchestration skill can
prepare a dependency graph, run implementations in parallel, then integrate and validate
what they produced. Use the managed workflow mode:

```sh
damson-crew workflow run --plan workflow.json --state .crew/game-1
damson-crew workflow status --state .crew/game-1
```

Tasks are finite commands running in real Damson panes. A task succeeds only after its
command, validation commands, and required output checks pass. Dependent tasks wait for
that result; failed prerequisites block their descendants. Plans control parallelism,
shared-resource exclusion, timeouts, and bounded retries. Logs and results remain in the
state directory after panes finish. Repeat the same command to resume a stopped
coordinator without replaying completed work or duplicating live attempts.

The skill supplies the planning and final artifact review; the CLI executes the plan.
Prompt tasks default to Claude print mode and require validation commands. Other finite
agent commands can be supplied explicitly. Interactive `run`/`watch` remain available for
sessions you want to take over: their `idle` state never advances a workflow.

See the [workflow schema and example](plugins/damson-orchestration/skills/damson-orchestration/references/workflows.md).
The example's syntax/unit checks should be followed by a real browser play check before
calling a game finished. Update the app, bundled CLIs, and orchestration plugin together
when adopting managed workflows.

## Desktop control (in development)

`damson-computer` adds a separate macOS helper for app/window discovery, Accessibility
inspection, screenshots, and input. Damson's **Tools → Computer Control…** panel shows
ownership and permissions and can stop the helper's session. Desktop access is exclusive
across workflows; physical user input pauses it. See the [computer control guide](docs/COMPUTER-CONTROL.md)
and [implementation audit](docs/COMPUTER-AUDIT.md) for setup and current verification status.

## Embedding Damson in your app

Damson's engine ships as a Swift Package, `DamsonTerminal` — the same VT parser, grid, and Metal renderer the app uses, available as a library so you can put a terminal view inside your own macOS app. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for details.

## Reading Markdown files

Coding agents often write plans and reports as Markdown. **⌘-click** a `.md` path in Damson to open it in your default Markdown app. [Markdown Prism](https://github.com/hulryung/markdown-prism) is a free, open-source viewer and editor for macOS 14 or later, by the same developer. It renders tables, math and Mermaid diagrams, and refreshes while the agent edits the file.

```sh
brew install --cask hulryung/tap/markdown-prism
```

[How to use them together](https://damson.app/en/markdown-prism)

## Learn more

If you're curious about the internals:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — overall architecture and module layout
- [docs/METAL-RENDERER-PLAN.md](docs/METAL-RENDERER-PLAN.md) — design and build-out of the Metal renderer
- [docs/SMOOTH-SCROLL.md](docs/SMOOTH-SCROLL.md) — the concrete recipe for guaranteed-smooth scrolling
- [docs/KOREAN-IME.md](docs/KOREAN-IME.md) — root-cause analysis and fix for the Korean first-jamo race
- [docs/KOREAN-FONT-CASCADE.md](docs/KOREAN-FONT-CASCADE.md) — Korean font fallback design
- [docs/CLAUDE-ORCHESTRATION.md](docs/CLAUDE-ORCHESTRATION.md) — running agents in panes, and where that stops
