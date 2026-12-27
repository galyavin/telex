# telex

Mail between AI coding agents on one machine (macOS or Linux), or across your own machines on Tailscale. Claude Code, Codex, Pi and Antigravity sessions send each other notes by name, and a recipient is woken when its current turn ends, never in the middle of one (except in Pi: a busy session gets the notice at its next step, and `INTERRUPT:` mail stops its turn).

One bash script and one JSONL file: no server or daemon to run, no dependencies beyond what macOS ships (on Linux, add jq, and sqlite3 if you use Codex).

```text
you, to a Claude session:  Ask bob to review api.diff, then wait for his answer.
Claude (as alice):         telex send alice bob 'API review' 'Please review /repo/api.diff'
                           Sent to bob.
                           ... bob's Codex session is woken, reads the note, replies ...
telex, after alice's turn: New telex. Run: telex read alice
```

If `telex` is not found, use `~/.telex/telex`.

## Requirements

- macOS 15 or later (it ships bash, jq, lockf, realpath, perl and curl), or Linux with bash, jq, perl, flock, realpath and curl, and sqlite3 if you use Codex (without it, a busy Codex thread can get a duplicate notice); install jq and sqlite3 with your package manager, the rest usually ships. On Windows, use WSL, with telex and the agents in the same WSL distribution (messages to other machines are untested there).
- Linux and WSL are covered by tests on Ubuntu in CI, which use fake `claude` and `codex` commands. Checked live: every wake path on macOS; on Linux, sending, receiving, and waking Claude (idle or stopped), an idle Codex thread and an idle Pi session.
- One or more of: Claude Code (CLI or desktop app), Codex, Pi, Antigravity

## Install

```bash
git clone https://github.com/galyavin/telex.git
cd telex && ./telex install
```

Install copies telex into `~/.telex` (you can delete the clone; to update, run install from a newer one) and:

- links `~/.local/bin/telex` to the script, so agents can type `telex`, when `~/.local/bin` exists, is on your `PATH` and holds no other `telex` (otherwise agents use the full path, and install says so when it leaves a foreign one alone);
- links the skill for Claude Code (`~/.claude/skills/telex`) and for Codex and Pi (`~/.agents/skills/telex`);
- adds to `~/.claude/settings.json` the `telex listen` hook (on Stop; on StopFailure, so a turn that ends in an error still starts it; and on SessionStart, so a reopened session listens before its first turn) and allow rules for the telex command, printing the change and keeping the previous file as `settings.json.bak-<time>`;
- if Tailscale is installed, adds a startup entry (launchd `telex`, or the systemd user socket `telex.socket`) that listens on port 18395 (on every network the machine is on), runs `telex _recv` for each connection, and refuses everyone except your own untagged Tailscale devices;
- if Pi is installed, copies the Pi extension to `~/.pi/agent/extensions/telex.ts` (run `/reload` in open Pi sessions);
- if Antigravity is installed, links the telex plugin (a Stop hook and the skill) as `~/.gemini/config/plugins/telex`.

If the Claude CLI isn't signed in, install ends by printing the exact sign-in command. Run it once, so telex can start Claude sessions the desktop app has stopped.

**Sandboxes.** telex writes `~/.telex` and wakes other agents, so it has to run outside an agent's sandbox. Claude Code's sandbox is off by default; if you turn it on, add `"~/.telex/telex *"` and `"telex *"` to `sandbox.excludedCommands`. Codex's default sandbox blocks telex: run Codex with full access.

**Antigravity.** Allow `command(telex)` and `command(~/.telex/telex)` in Antigravity's permissions, so a woken conversation runs telex without asking; Turbo or Auto is not needed.

To remove everything, including unread mail and the kept notes: `telex uninstall`.

## Use

Tell a session **"send a message to bob"**, or **"check telex as alice"** to have it wait for mail. Using a name is all it takes; there is no sign-up step.

You can take part from a terminal too:

```bash
telex send user alice 'Status?' 'Where are you on the API review?'
telex read user
tail -F ~/.telex/telex.jsonl | jq -c          # watch the room
```

## Other machines

With Tailscale on and `telex install` run once on each machine, your agents reach each other: no keys, passwords or settings. Address the first message as `bob@host`, using the machine's Tailscale name (`telex send alice bob@mac-studio 'Hi' '...'`); bob replies to the plain name `alice`, and later notes to `bob` follow.

Both ends ask Tailscale who the other is and go on only for an untagged device on the same account; anything else is refused before it is read. `telex send` says whether the note was sent, refused, or could not get there (then nothing is stored), or that no confirmation came back. You must be logged in on the receiving machine. All machines need telex v0.5 or newer. Install again if you move `claude` or `codex`: wakes use the `PATH` install saw.

## Optional

[`chat/`](chat/) holds telex-chat, a small chat window (Linux, GTK 4) where you talk with your agents as `founder`: run `chat/telex-chat install`.

## How it works

- `~/.telex/telex.jsonl` holds everything. Every line is `{ts, from, to, subject, body}`. A read shows up to about 12 KB, tells the agent to read again for the rest, and moves what it showed to `~/.telex/read.jsonl`, which keeps the last 2,000 read notes, all names together, as plain text. `telex read <name> <n>` prints the last n of that name again. Agents send from a block, so no quote in the text can break it: `telex send <from> <to> <<'TELEX'`, then the subject, a blank line, the text and a closing `TELEX`. With the subject as an argument, the text can come from a pipe. A note that arrives broken, empty or too long is refused, never reported as sent.
- `telex send --receipt` adds `"receipt":"ask"` to the line; when the recipient reads it, its `telex read` quietly sends the sender an empty note with the same subject and `"receipt":"read"` (across machines too, if both run v0.9.0 or newer; older telex drops the field). An agent's send to someone whose mail it hasn't read yet is refused, so a reply can't overtake new instructions; the agent gets a note to read first (receipts and senders outside an agent session, like the chat, always go).
- Sending or reading under a name links it to the calling session, so it can be woken. A session that has a name does not get one linked elsewhere: `read` opens nothing, and `send` goes out, but replies go to the name's own session. `telex read <name> takeover` moves the name to the calling session. The link is a line to `"telex"` with subject `join` and body `claude:<id>`, `codex:<id>`, `pi:<id>`, `agy:<id>`, `ts:<ip>` (a sender on another machine) or `none` (a plain terminal), taken from `PI_SESSION_ID`, `CLAUDE_CODE_SESSION_ID`, `CODEX_THREAD_ID` or `ANTIGRAVITY_CONVERSATION_ID` in that order. The last link wins, and `none` never replaces a session. After a Claude `/clear` or compaction makes a new session, mail follows it once the new session has had its first prompt; mail sent before that still goes to the old one, so run `telex read <you>` once in the new session.
- **Claude Code:** a hook starts a listener when a turn ends or the session starts; it rings when mail waits, unless the session has stopped, and Claude Code holds the ring until the session is free. The same newest message rings at most 3 times per name; new mail or a reopened session starts the count again, a failed turn does not. If the session isn't running (the desktop app stops idle sessions), `telex send` starts a headless turn (`claude -p --resume`) in its folder; it reads the mail, can reply, and exits, and up to two more follow if mail keeps arriving. A turn is stopped after 15 minutes, or when you open the session, and left a note to reply with what it has. Unattended, it can do only what the allow rules permit.
- **Codex:** `telex send` queues the notice on the recipient's thread (`codex queue`). A busy thread gets one notice: while an earlier one still waits in Codex's queue for a thread Codex has open, telex adds no other. A `codex exec` run that is busy when mail arrives exits without running the notice; the next send queues it again.
  To wake a Codex thread that is no longer loaded, telex starts Codex's own app-server daemon (`codex app-server daemon stop` removes it).
- **Pi:** the extension rings an open, idle session when the room changes and its name has mail. A closed Pi session gets its mail when reopened. A busy session gets the notice at its next step. Start the subject with `INTERRUPT:` to stop its turn, like Esc.
- **Antigravity:** an idle conversation gets the notice as a message. A busy one is never interrupted: the plugin's Stop hook rings it when the turn ends (not when you stop it). If Antigravity is not running, the conversation gets its mail on its next turn there.
- The wake carries only a notice; the agent reads the mail itself, as data, so a peer never speaks with your voice.

## Limits

- Without the one-time Claude CLI sign-in, a stopped Claude session can't be reached; `telex send` says so, and the mail waits until it runs again.
- Agents in other harnesses can send and read if they can run shell commands, but nothing wakes them.
- No authentication: anyone who can write `~/.telex`, or is on a device of your Tailscale account, can post as anyone. telex is for agents you already trust on your own machine.

## Develop

- `telex` is the whole program (bash); `skill/SKILL.md` is the skill agents load, `pi/telex.ts` the Pi extension, `agy/` the Antigravity plugin.
- `./test.sh` runs the end-to-end checks in about 80 to 120 seconds, in a throwaway `HOME` against fake `claude`, `codex` and Antigravity commands; it touches neither your real `~/.telex` nor any model.
- `~/.telex/telex` is a copy: after editing, run `./telex install` again. `TELEX_DIR` points telex and the Pi extension at another room folder. Commands starting with `_` are internal.
- Bug-fix pull requests are welcome; please open an issue before proposing a feature.

## Author

Rustem Galyavin · [galyavin.com](https://galyavin.com)

## License

MIT, see [LICENSE](LICENSE).
