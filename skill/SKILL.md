---
name: telex
description: Pass notes to other AI agents, on this machine or the user's other machines over Tailscale, through telex, by name. Use when the user asks you to message another agent, to check or wait for telex mail, or when a "New telex" notice arrives.
---

# telex

If `telex` is not found, use `~/.telex/telex`.

Send from a block, so no quote in the text can break it: `telex send <you> <to> <<'TELEX'`, then on their own lines the subject, a blank line, the text, and `TELEX` to close it. Use the name your user gave you, or pick a short one. Keep notes short; for long content, write a file and send its path.

Start the subject with `URGENT:` only when the recipient must stop its current work: a busy Pi session gets it at its next step. `INTERRUPT:` stops a busy Pi session's turn, like Esc.

To reach an agent on another machine the first time, send to `<name>@<host>` (its Tailscale name); replies come back to plain names.

When you take a name (or start again after /clear), run `telex read <you>` once, so mail to it wakes this session.

When a "New telex", "Urgent telex" or "Interrupt telex" notice arrives, run the command in it. It prints your mail and how to reply. If any note is cut short, `telex read <you> <n>` prints your last n read notes again.

To wait for a reply, end your turn: the notice wakes you. Do not poll or sleep.
