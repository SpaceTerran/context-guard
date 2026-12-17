# Context Guard

![Context Guard asking whether to compact a session](docs/popup.png)

A small app for [Claude Code](https://code.claude.com/docs/en/overview), the
[Codex CLI](https://github.com/openai/codex), the Codex app and, on the Mac, [Cursor](https://cursor.com)
(its app is named Grok Build from 3.35), in the Mac menu bar or on the [Windows](#windows) taskbar. When a session's context gets big, it asks before
compacting. If you say yes, the session saves its work first, then it's compacted and told to carry
on.

| | Mac | Windows |
|---|---|---|
| Claude Code, in a terminal | Yes | Yes |
| Codex CLI | Yes | Yes |
| Codex app (desktop) | Yes | Yes |
| Cursor: the app (Grok Build), and the Cursor CLI in a terminal | Yes | No |

There are about a thousand ways to handle context in Claude Code: `/compact` by hand, auto-compact,
and plenty of other tools. This is just the one I like. The story behind it is on the blog:
**[Context Guard: ask before compacting](https://spaceterran.com/posts/context-guard-claude-code/)**.

## What it does

When a session reaches **300k** tokens of context, a popup asks whether to compact it. Compacting
starts by asking the session to save its work, with this message (you can change it):

> I'm about to compact this conversation. Check in, push, or save anything else you need before I
> complete compaction, and then I will let you know when to resume.

- **Compact** sends that message now. A working session gets it at its next step. An idle one is
  woken with it.
- **No answer in 60 seconds** counts as Compact. The popup counts down.
- **Wait until 500k** does nothing now. The session is asked to save, then compacted, when it
  reaches 500k.
- **Turn Off** stops all asking and compacting by itself until you turn it back on from the gauge in
  the menu bar.

Once the session has the message (from these, or **Compact Now** in its menu), Context Guard
finishes the job:

1. Every 10 seconds while no turn is running, Haiku reads what the session did after the message and
   decides whether it has finished saving. A question to you, or a session still waiting on a push
   or CI, holds it; so does a session that ignored the message.
2. Once it's ready, the session is compacted, as `/compact` does it. Text in the prompt box holds it.
3. When the compaction is done and no turn is running, **continue now** goes in as your words. If
   you typed or sent something first, it's left to you.

Agents, commands and monitors the session left running in the background don't hold any of this.
They keep running through the compaction, and what they bring back reaches the compacted session,
which carries on from what it saved. A session that can't be ready until one of them finishes says
so, and Haiku holds it until it's done.

A notice says when it needs you, when it compacts and how it went. After a session compacts, it's
asked again the next time it reaches 300k. If compacting can't bring it below that, it's asked once
it has grown by half of that (150k) past its size after compacting, and Wait moves up as much. Its
menu says where.

Haiku needs no API key: the mod asks it through the Claude Code session it runs in, with your Claude
Code sign-in.

Each session's menu has **Watch This Session**. Turned off, that tab gets no questions and isn't
compacted by itself until it closes or you turn it back on. **Compact Now** always works, even there
and with Context Guard off.

Each session shows the mark of the tool it runs in before its title, in the menu, its question and
its notices: Anthropic's for Claude Code, OpenAI's for Codex, Cursor's for Cursor. The marks belong
to their owners and are there only to tell the tools apart (`design/logos`).

Settings has a tab for each tool, between **General** (on or off, open at login, and how long a
question waits before it compacts by itself; 0 for never) and **Messages** (the save message and the
continue message). **Claude Code**, **Codex** and **Cursor** each say what's installed and who
judges, and hold that tool's thresholds. The Codex tab shows once the Codex link is installed, the
Cursor tab once Cursor's hooks are. Changes save as you type. The cards you can change say in their
header when your last change was saved, or that it wasn't and why.

| The session's menu | Settings |
|---|---|
| ![The menu, and a Codex app chat's own menu with Compact Now](docs/menu.png) | ![Settings, the messages it sends](docs/settings.png) |

It doesn't care which terminal you use (tested in Warp, Terminal and Ghostty): everything goes
through Claude Code's own hooks and plugins.

**Codex** sessions, in a terminal or the Codex app, get the same, with two differences: the
thresholds are a share of each session's context window (60% and 80%), and a small OpenAI model
reads whether the session has saved, in place of Haiku. See [Codex](#codex).

**Cursor** chats, on the Mac, get the same in the Cursor app and in the Cursor CLI: thresholds as a
share of each chat's window (60% and 80%), Cursor's Auto model as the judge, and Cursor's own
`/summarize` to compact, typed into the chat. See [Cursor](#cursor).

## Requirements

- macOS 14 or newer.
- Xcode Command Line Tools 16.4 or newer (Swift 6.1 or newer): `xcode-select --install`.
- Claude Code with plugin support (tested with 2.1.328), signed in as usual.
- For Codex sessions: the Codex CLI (tested with 0.169.0), signed in as usual. Without it, nothing
  changes.
- For Codex app chats: the Codex app (tested with 26.1111.71025), signed in as usual. They don't need
  the Codex CLI.
- For Cursor chats: the Cursor app, named Grok Build from 3.35 (tested with 3.35.4), the Cursor CLI
  `cursor-agent` (tested with 2026.12.04), or both, signed in as usual. The judge needs the Cursor CLI. Without Cursor, nothing
  changes.

## Install, update, uninstall

```
git clone https://github.com/SpaceTerran/context-guard.git
cd context-guard
./install.sh                 # install, or update after a git pull
./install.sh --no-codex      # the same, without the Codex link (removes one installed before)
./install.sh --uninstall     # remove the hooks (Claude Code's and Cursor's), the hook program, the mod,
                             # the Codex link and the app
```

It builds on your Mac (about a minute), so there's nothing to download and nothing for Gatekeeper to
block. `install.sh` does the following:

- builds everything (`build.sh`);
- puts the hook program at `~/.claude/hooks/context-guard/context-guard`;
- adds the hooks to `~/.claude/settings.json`, after backing it up next to itself. Other hooks are
  left alone, and running it again doesn't add the hooks twice;
- when Cursor is on your Mac (the app, Cursor or Grok Build, or `cursor-agent`), adds Cursor's hooks to
  `~/.cursor/hooks.json` the same way (see [Cursor](#cursor));
- copies the mod to `~/.claude/hooks/context-guard/mod` and installs it as the user plugin
  `context-guard@context-guard`. Claude Code reads it from that folder, so an update is a copy;
- adds a LaunchAgent, `~/Library/LaunchAgents/com.spaceterran.ContextGuard.codex.plist`, that keeps
  `context-guard codex` running for Codex sessions (see [Codex](#codex)). macOS says "Background
  Items Added";
- installs `~/Applications/Context Guard.app`, sets it to open at login, and starts it.

Running sessions pick up the hooks within a few seconds, and the mod at `/reload-plugins` or their
next start. Uninstalling stops the hooks waiting in the background, so none sends a save message
afterwards, and keeps your settings and session records in `~/.claude/context-guard`.

## Windows

On Windows 11, Context Guard is an icon in the notification area, at the right of the taskbar. It
asks, saves and compacts the same way, with the same words and settings; what's different is listed
below. `~` in the paths here is your user folder, `%USERPROFILE%`.

![Context Guard asking whether to compact a session, on Windows](docs/windows-popup.png)

| The menu | Settings |
|---|---|
| ![The menu from the notification area, a session opened](docs/windows-flyout.png) | ![Settings, the messages it sends, on Windows](docs/windows-settings.png) |

### Requirements on Windows

- Windows 11 on x64.
- Claude Code 2.1.287 or newer (tested with 2.1.322), signed in as usual.
- For Codex sessions: the Codex CLI 0.154 or newer (tested with 0.170.0), signed in as usual.
  Without it, nothing changes.
- For Codex app chats: the Codex app (tested with 26.1111.2228.0), signed in as usual. They don't
  need the Codex CLI.
- Smart App Control not on (Windows Security > App & browser control). Context Guard isn't signed,
  and Smart App Control blocks unsigned programs it doesn't know, even ones built on the same PC.
- To build it: Swift 6.4.2, Visual Studio 2022 Build Tools with the C++ workload and a Windows 11
  SDK, and the .NET 10 SDK. A PC you only install it on needs none of them.

### Install, update, uninstall on Windows

Download `context-guard-windows-x64.zip` from the
[latest release](https://github.com/SpaceTerran/context-guard/releases/latest), extract it, and run
the `install.ps1` in its `context-guard` folder. In PowerShell:

```
cd ~\Downloads
curl.exe -LO https://github.com/SpaceTerran/context-guard/releases/latest/download/context-guard-windows-x64.zip
Get-FileHash context-guard-windows-x64.zip   # the same as in the release's .sha256 file
Expand-Archive context-guard-windows-x64.zip -Force
powershell -ExecutionPolicy Bypass -File context-guard-windows-x64\context-guard\install.ps1
```

`install.ps1` installs what's in its folder, or updates what's installed, so doing the same with a
newer release updates it. Add `-NoCodex` to install without the Codex link (it removes one installed
before), or `-Uninstall` to remove the hooks, the hook program, the mod, the Codex link and the app.
Context Guard's Uninstall in Settings > Apps > Installed apps does the same.

To build it yourself instead, with the build tools above:

```
git clone https://github.com/SpaceTerran/context-guard.git
cd context-guard
powershell -ExecutionPolicy Bypass -File build.ps1
powershell -ExecutionPolicy Bypass -File dist\context-guard\install.ps1
```

`build.ps1` builds everything into `dist\context-guard`, and zips that folder as
`dist\context-guard-windows-x64-<build>.zip`, which installs on another PC the same way. After a
`git pull`, run both again to update.

`install.ps1` does the following:

- puts the hook program, `context-guard.exe`, and the Swift runtime DLLs it runs on in
  `~\.claude\hooks\context-guard`;
- adds the hooks to `~\.claude\settings.json`, as on the Mac. They run the program directly, with no
  shell in between;
- copies the mod to `~\.claude\hooks\context-guard\mod` and installs it as the user plugin
  `context-guard@context-guard`;
- adds a scheduled task, "Context Guard Codex link", that keeps the Codex link running while you're
  signed in (`context-guard-link.exe`, which has no window);
- installs the app in `%LOCALAPPDATA%\Programs\Context Guard`, with a Start menu shortcut and an
  entry in Settings > Apps, sets it to open at sign-in, and starts it.

Uninstalling stops the hooks waiting in the background, so their files can be deleted and none
sends a save message afterwards, and keeps your settings and session records in
`~\.claude\context-guard`.

### Differences from the Mac

- **Cursor** isn't guarded on Windows, the app or the CLI.
- **Settings** has three tabs: **General** (on or off, open at login, and for each tool what's
  installed and who judges), **When to Ask** (each tool's thresholds, and how long a question waits
  before it compacts by itself) and **Messages**.
- **The icon** sits under ^ in the notification area until you pin it to the taskbar. Clicking it
  opens the menu. A right-click gives **Context Guard On**, **Settings…** and **Quit Context
  Guard**.
- **Popups** stack at the bottom right, above the taskbar, where Windows shows its notifications.
  They never take the focus: what you type keeps going to the window you're typing in.
- **A question** plays Windows' notification sound (the Mac plays Glass).
- **Open at login** can also be turned off in Windows' Settings > Apps > Startup. Turning it on in
  Context Guard's Settings again wins.
- **Opening Context Guard from Start** while it runs opens its Settings.
- **The Codex link** is kept running by the scheduled task, in place of the LaunchAgent.
- **Codex sessions in a terminal run as administrator** aren't reached: Codex runs them outside its
  shared server.
- **The hook program** from PowerShell:
  `& "$env:USERPROFILE\.claude\hooks\context-guard\context-guard.exe" status`.

## How it works

Claude Code has no way for another app to type into a session, so the message goes in through
Claude Code's own hooks:

| Hook | What it does |
|---|---|
| `PostToolBatch` | Runs after each step (about 7 ms). It reads the new part of the transcript for the context size, asks at 300k, and adds a waiting save message to the session's next step. |
| `Stop` (`asyncRewake`) | Stays in the background after every turn, until the next turn replaces it (up to 12 hours). When you click Compact or Compact Now, or the session reaches 500k, it exits 2, which wakes the session with the save message once no turn is running. |
| `SessionStart`, `SessionEnd`, `StopFailure` | Note compactions, `/clear`, exits and failed turns. |

Nothing outside a session can run `/compact` in it, so compacting after the save message is done by a
**mod** (`mod/`): a Claude Code plugin whose code runs inside each interactive terminal session. It
holds no rules. Every 10 seconds it runs `context-guard mod tick` with the session's id, its running
subagents and whether the prompt box has text. The program reads the transcript and answers with one
step: ask Haiku (with the prompt to send), compact, send the continue message, or nothing. The mod
does it and reports back with `context-guard mod report`. It also runs `context-guard mod turn` as
each turn of the conversation starts and ends.

- **Delivery:** a save message goes out exactly once, by whichever path comes first. It counts as sent
  only once it shows up in the transcript.
- **Mid-turn:** a session is never woken in the middle of a turn. A wake there would land inside a
  tool result, where the model treats it as a prompt injection. Between turns a wake starts a new
  turn, even with agents or commands running in the background. Claude Code's session list says
  `busy` both mid-turn and while background agents run, so the mod's turn records tell the two apart.
  Without them (an older mod, or none), `busy` counts as mid-turn.
- **Which sessions:** only interactive terminal sessions are guarded. Subagents, `claude -p` and SDK
  runs are left alone.

| File | Written by |
|---|---|
| `~/.claude/context-guard/config.json` | the app and `context-guard on/off`: on/off, thresholds, messages, the wait before a question compacts by itself |
| `~/.claude/context-guard/sessions/<id>.json` | the hook, `context-guard mod` and `context-guard codex`: each session's size, where its save message stands, and how compacting is going |
| `~/.claude/context-guard/answers/<id>.json` | the app and `context-guard answer`: your answer to a popup |
| `~/.claude/context-guard/muted/<pid>-<start>.json` | the app and `context-guard watch`: a tab you stopped watching, by its Claude process |
| `~/.claude/context-guard/turns/<id>.json` | `context-guard mod turn`: whether the session's latest turn is running, and since when |

The hook program also works from a terminal. `install.sh` doesn't put it on your PATH, so give it a
short name first:

```
alias context-guard=~/.claude/hooks/context-guard/context-guard
context-guard status                  # every session and where it stands
context-guard answer <id> yes|later|skip
context-guard watch <id> on|off       # watch a session's tab, or stop
context-guard on | off
context-guard codex [--only-cwd <folder>] [--verbose]
                                      # the Codex link (the LaunchAgent runs it)
context-guard cursor install | uninstall
                                      # Cursor's hooks in ~/.cursor/hooks.json (Mac only)
```

## Codex

Codex hooks can't start a turn or a compaction, so Codex sessions are reached another way:
`context-guard codex`, the Codex link (kept running by the LaunchAgent), talks to Codex itself. There's
no Codex hook or plugin to install. Sessions in a terminal and chats in the Codex app are guarded
the same way. For each one, the link:

- reads its size from its file in `~/.codex/sessions`;
- sends the save message as a prompt from you, and the terminal or the app shows it like one. While
  Codex is working, it goes into the running turn, as a prompt you type then does, and Codex takes
  it at its next step; between turns, it starts a turn. It ends with a tag like `[cg-1a2b3c4d5e]`,
  which marks it as Context Guard's;
- asks the judge whether the session has finished saving;
- compacts the session, as `/compact` does, then sends the continue message the same way, between
  turns.

**In a terminal.** A plain `codex` in any terminal runs its session in Codex's shared background
server, and the link connects to that server's socket,
`~/.codex/app-server-control/app-server-control.sock`, the same way the terminal does. It connects
only while a Codex terminal has run in the last 5 minutes, and never starts or stops Codex's server.
It doesn't care which terminal you use (tested in Warp and Terminal): it talks to Codex's server, not
to the terminal.

**In the Codex app.** The app's windows share its chats through a channel of the app's own: a socket
in `~/.codex/ipc` on the Mac, the named pipe `\\.\pipe\codex-ipc` on Windows. While the app runs, the
link joins it, once it has checked that the app at the other end runs as you, and follows each chat
the app has open, as another of the app's windows would. What it sends shows in the chat as if you'd
typed it there. The app's chats are judged by the Codex that comes with the app, on the app's
sign-in, so they don't need the Codex CLI. It starts when a chat first needs it and stops after 5
minutes with no chat open in the app.

**The judge.** Haiku isn't available to Codex, so the judge is OpenAI's smallest model,
**gpt-6-luna** (or gpt-5.6-luna, else the session's own model), at low effort. It runs as a
throwaway Codex session with your Codex sign-in: no API key, no tools, no MCP servers, and nothing
saved to your history. Each check takes a few seconds and about 4k tokens of your Codex usage. It
follows the same rules as Haiku: a question to you, or a session still waiting on a push or CI,
holds it.

**Thresholds.** Codex models have different context windows (258k on most today), so the
thresholds are a share of each session's window: it asks at **60%** and, told to wait, compacts at
**80%**. Settings has both on its Codex tab (on Windows, in a Codex card on When to Ask). Codex
compacts by itself at about 95% of the window, and that would cut a save short, so Wait goes no
higher than 84%, and stays a tenth of the window below Codex's own point if you've lowered it
(`model_auto_compact_token_limit`). The popup shows both numbers: "Context at 62% (160k)".

What's different from Claude Code:

- **The prompt box can't be read** from outside Codex, so text you've typed but not sent doesn't
  hold the compaction. It stays in the box.
- **A terminal or the Codex app has to have the session open.** Messages go out only to a session
  one of them has open. Which ones a terminal has open is worked out from the `codex` processes
  running in terminals: the folder each runs in, the session a `codex resume <id>` names, and a
  session started there since (as `/new` does). A `codex resume` from another folder, without an id,
  isn't seen; its messages wait and `status` says "no terminal shows it". The Codex app has a chat
  open once you've opened it since the app started. Closing the app's window leaves its chats open
  (the app keeps running); quitting the app closes them until you open them again.
- **Archiving or deleting a chat** in the Codex app ends its session at once.
- **Watch This Session** belongs to the Codex session, not the tab. `/new` starts a new session,
  which is watched again.
- **Which sessions:** in terminals, only sessions in the shared server. A `codex` started with `-c`,
  `--profile`, `--no-daemon` or `--oss` runs its session inside the terminal's own process, where
  nothing else can reach it. In the Codex app, any chat of yours it has open, including one a
  terminal or `codex exec` started. Subagents are left alone, and so is `codex exec` until the app
  opens its chat.
- **An older Codex** missing something the link needs is only watched: its sessions show their size
  and "Only watching, not compacting", and nothing asks about them or is sent to them. Settings and
  `status` say why. One that can't take a prompt into a running turn gets the save message between
  turns. A Codex app that talks to its windows in a way this Context Guard doesn't know yet is only
  watched too, and nothing is sent on a guess.

| File (in `~/.claude/context-guard/`) | Written by |
|---|---|
| `codex-link.json` | `context-guard codex`, every 5 seconds: running or stopped, connected, Codex's version, the judge model, and the same for the Codex app with the number of chats it has open |
| `codex-link.log` | `context-guard codex`: what it did. At 1 MB it moves to `codex-link.log.1` and starts again |
| `codex-link.stderr` | launchd: anything the link printed as an error |
| `muted/codex-<id>.json` | the app and `context-guard watch`: a Codex session you stopped watching |

## Cursor

On the Mac, Context Guard also guards chats in the Cursor app and in the Cursor CLI (`cursor-agent`
in a terminal). Not on Windows. The app and the CLI both run Cursor's user hooks,
`~/.cursor/hooks.json`, and that's where `install.sh` adds Context Guard's when Cursor is on your Mac
(`context-guard cursor install` does the same, and `uninstall` takes them out). Your other hooks in
that file stay as they were, and it's backed up next to itself first.

From 3.35 the Cursor app is named **Grok Build**. It's the same app with the same hooks and records,
so everything here about the Cursor app holds for Grok Build, its Agents window included. System
Settings lists its Accessibility permission under Grok Build.

| Hook | What it does |
|---|---|
| `postToolUse` | Runs after each step. It reads the chat's context size, asks at 60%, and adds a waiting save message to the step's result. |
| `stop` | Stays in the background after every turn, until the next turn replaces it or you archive or delete the chat (up to 12 hours). It does what Claude Code's `Stop` hook and the mod do: sends the save message as your next prompt when it's due, asks the judge, compacts the chat and sends the continue message. |
| `beforeSubmitPrompt` | A turn starts. It notes whether Context Guard's message is the one going in. |
| `preCompact` | Notes that Cursor is summarizing the chat, typed or by itself. |
| `sessionEnd` | Notes that the chat was closed. |

Each chat's size and window come from Cursor's own records, read only: the app's
`~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`, and the CLI's
`~/.cursor/chats`. The app records a chat's full size only when a turn ends, so during a turn Context
Guard adds what each step brought in (a file read counts at its length), at about four characters a
token, until Cursor's figure catches up.

**Compacting.** Nothing outside Cursor can start a summary, so Context Guard types `/summarize` into
the chat, as you would:

- **In the Cursor app,** the typing runs inside Cursor's hook, with Cursor's own Accessibility
  permission (System Settings › Privacy & Security › Accessibility). Context Guard needs no
  permission of its own. It types when the Agents window is on this screen, or the chat has a tab in
  an editor window that is, the chat's prompt box is empty, and you haven't used the keyboard or
  mouse for 10 seconds. While the screen is locked, it waits. It brings Cursor to the front, types
  `/summarize`, picks Summarize and sends it, types the continue message (Cursor sends it once the
  summary is done), and gives the focus back to the app you were in. With several chats ready, it
  goes through them one at a time.

  The Agents window shows one chat at a time. For any other chat, Context Guard picks it in the
  sidebar, or finds it with the window's Search when the sidebar doesn't list it (its project is
  folded, it's under **More**, or the sidebar is hidden). Afterwards it goes back to what you had
  there, and a draft in that chat stays. In an editor window, a chat tab behind another tab is
  brought forward, and the tab you had there comes back after. A minimized window comes up and goes
  back to the Dock. Using the keyboard or mouse while it types stops it, and the chat, tab and
  window stay as they are then. In an editor window it never types into a chat that has the same name
  as another chat Cursor lists: there, the two can't be told apart.

  Reading Cursor's window turns on Cursor's accessibility support, so with
  `editor.accessibilitySupport` on `auto` (Cursor's default) Cursor switches the editor to Screen
  Reader Optimized and asks once whether to keep it. **No** sets it to `off`, and the typing works
  the same.
- **In a terminal,** a CLI chat running in a tmux or Herdr pane is typed into with tmux's or Herdr's
  own commands. The continue message goes in when the summary ends.
- **Otherwise** (Cursor doesn't have Accessibility, or the CLI runs in another terminal), a notice
  says the chat has saved and asks you to type `/summarize` in it. Once you do, the continue message
  goes in by itself. An app chat that can't be reached from this screen (no Agents window is open, or
  the window is on another desktop) gets a minute first, and if it's back on screen by then
  it's compacted with no notice. After that, the notice asks you to open it in Cursor or type
  `/summarize` in it; once it's back on screen, Context Guard still compacts it by itself.

Text in the prompt box holds the compaction. It's never typed over, and it's looked at again a
minute later.

**The judge.** Cursor's **Auto** model, through the Cursor CLI with your Cursor sign-in: no API key.
Each check is one `cursor-agent -p` run in ask mode (read only) in an empty folder of Context
Guard's, and its chat is deleted once it answers. It follows the same rules as Haiku. Without the
Cursor CLI, or signed out of it, you're asked whether the chat has saved instead.

**Thresholds.** A share of each chat's window (200k for most): it asks at **60%** and, told to wait,
compacts at **80%**. Both are on Settings' Cursor tab. Cursor summarizes a chat by itself at a point
its servers set and don't announce. Once a chat has done that, Wait stays a tenth of its window
below that point. Wait goes no higher than 84%.

What's different from Claude Code:

- **Watch This Session** belongs to the chat, not the tab.
- **Which chats:** chats in the Cursor app and `cursor-agent` chats in a terminal. `cursor-agent -p`
  runs, Context Guard's own judge among them, are left alone. So are chats in Grok Build's beta
  Agents window, for now: Grok's agent host runs them outside the app, where Context Guard can't
  type into the window (their hooks say `cursor_version` `headless`).

| File | Written by |
|---|---|
| `~/.cursor/hooks.json` | `install.sh` and `context-guard cursor install`: Context Guard's hooks among yours |
| `~/.claude/context-guard/sessions/<id>.json` | the hooks: each chat's size, where its save message stands, and how compacting is going |
| `~/.claude/context-guard/turns/<id>.json` | the hooks: whether the chat's latest turn is running |
| `~/.claude/context-guard/muted/cursor-<id>.json` | the app and `context-guard watch`: a Cursor chat you stopped watching |
| `~/.claude/context-guard/cursor.log` | the hooks: each step toward compacting a chat, and why one is waiting. Codes and the first 8 characters of the chat's id only, never anything from the chat. Stays on this Mac. At 1 MB it moves to `cursor.log.1` and starts again |

## Development

```
swift test                                     # the rules, transcript reading, hook runs, the Codex link,
                                               # Cursor's hooks
claude plugin test mod                         # the mod, against a mocked clock and program
live-test/ui-demo.sh start dark                # the app on staged sessions (four Claude Code, one Codex, one Cursor);
                                               # add codex-app to make the Codex one a Codex app chat
live-test/ui-demo.sh snap <folder> <name>      # the app draws its windows to PNGs (works with the
                                               # screen locked)
live-test/session.sh start <name> 60 75        # a real Haiku session with low thresholds
CG_TEST_PLUGIN_DIR=$PWD/mod CG_TEST_AUTO_YES=5 live-test/session.sh start <name> 60 75
                                               # the same, with the mod and a 5 s countdown
CG_TEST_TERMINAL=terminal CG_TEST_PROMPT="Read filler-1.txt" live-test/session.sh start <name> 60 75
                                               # the same in a Terminal.app window (or ghostty)
CG_TEST_CODEX_DIR=<folder> live-test/codex-session.sh start <name>
                                               # a real Codex session (gpt-6-luna), asks at 10%
live-test/cursor-session.sh start <name>       # a real Cursor CLI chat (Auto), asks at 10%
CG_TEST_TERMINAL=herdr live-test/cursor-session.sh start <name>
                                               # the same in a Herdr pane
```

The live tests keep their files in `.scratch/` at the repo root. They never touch your real
sessions or settings. Without `CG_TEST_TERMINAL`, `session.sh` runs Claude Code in a hidden terminal
that needs [`uv`](https://docs.astral.sh/uv/).

`codex-session.sh` runs `codex` in a hidden terminal on your own Codex server, with a test link that
looks only at the test's folder; `stop` deletes the test's Codex sessions. Codex asks whether to
trust a folder it doesn't know and saves the answer in your settings, so `CG_TEST_CODEX_DIR` should
be a folder inside a project Codex already trusts, not a git repo of its own. The test folder gets
Codex settings of its own: gpt-6-luna and no update check. Codex itself may note first-run flags in
`~/.codex/config.toml`; `stop` says when it did. The script's header lists its other commands.

`cursor-session.sh` runs `cursor-agent` in a tmux server of the test's own (with
`CG_TEST_TERMINAL=herdr`, in a Herdr session of its own), guarded by test hooks in the test
folder's `.cursor/hooks.json` that run the debug build with a scratch home. `~/.cursor/hooks.json`
and your other chats are left alone, and `stop` deletes the test's chats. The script's header lists
its other commands.

On Windows, in PowerShell from the repo root:

```
swift test                                     # the Swift tests, as on the Mac
powershell -ExecutionPolicy Bypass -File build.ps1
cd windows; dotnet test -c Release             # the app's side of the ui feed
```

The app's UI tests (`dotnet test -c Release` in `windows\ContextGuard.UITests`) drive the app
`build.ps1` made through UI Automation, so set `CONTEXT_GUARD_APP` to the full path of
`dist\context-guard\app\ContextGuard.exe` first. They open its windows on your desktop and bring
them to the front while they run. With `CONTEXT_GUARD_PROGRAM` set to the full path of
`dist\context-guard\context-guard.exe`, both test projects also run their tests against the real
program. `live-test\session.ps1` and `live-test\codex-session.ps1` are the live tests for Windows;
their headers say how to run them.

A tag `v*` runs the Release workflow: it builds the Windows zip on a GitHub-hosted runner and drafts
a GitHub Release with the zip and its SHA-256. Check the draft, then publish it. The version the
apps show is in `build.sh` and `build.ps1`.

## License

MIT. See [LICENSE](LICENSE).
