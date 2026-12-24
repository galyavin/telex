#!/usr/bin/env python3
# Ingest invariant: every message read for founder lands in history exactly once (tap: every room line, once, unread), including mail that arrives
# between the snapshot and the read, and reads capped at ~12 KB. Uses the real core telex in a temp room; no display.
import collections, importlib.machinery, importlib.util, os, shutil, subprocess, sys, tempfile
from pathlib import Path
sys.dont_write_bytecode = True

here = Path(__file__).resolve().parent
tmp = Path(tempfile.mkdtemp())
os.environ.update(TELEX_DIR=str(tmp / "telex"), TELEX_CHAT_DIR=str(tmp / "chat"), HOME=str(tmp))
(tmp / "telex").mkdir()
os.symlink(here.parent / "telex", tmp / "telex" / "telex")
loader = importlib.machinery.SourceFileLoader("telexchat", str(here / "telex-chat"))
chat = importlib.util.module_from_spec(importlib.util.spec_from_loader("telexchat", loader)); loader.exec_module(chat)
fails = 0


def check(what, got, want):
    global fails
    ok = got == want; fails += not ok
    print(f"{'ok  ' if ok else 'FAIL'} {what}" + ("" if ok else f" (got {got!r}, want {want!r})"))


def send(frm, subject, body):
    subprocess.run([str(chat.TELEX), "send", frm, "founder", subject, body], capture_output=True, check=True)


sent = [("alice", "hi", "one line"), ("bob", "multi", "line 1\nline 2\n\nline 4 --- from x at y: z"),
        ("carol", "big 1", "a" * 7000), ("carol", "big 2", "b" * 7000), ("dave", "big 3", "c" * 7000),
        ("erin", "tail", "after the big ones")]
for m in sent: send(*m)
late = [("frank", "late 1", "arrived between snapshot and read"), ("gina", "late 2", "two lines\n--- from me at noon: hi")]
hooked = []


def arrive():                          # on the 3rd snapshot (dave, erin: the last read): mail lands before telex read
    hooked.append(1)
    if len(hooked) == 3:
        for m in late: send(*m)


reads, real = [], chat.telex
chat.telex = lambda *a: (reads.append(a), arrive(), real(*a))[2]   # ingest's only telex call is the read, right after its snapshot
got = chat.ingest()
chat.telex = real
check("late mail came back in the same read as the snapshot (3 reads, 12 KB cap)", len(reads), 3)
hist = [(e["from"], e["subject"], e["body"]) for e in chat.history()]
want = sent + late
check("every message is in history", collections.Counter(hist) == collections.Counter(want), True)
check("no message twice", len(hist), len(want))
check("ingest returns what it recorded", [(e["from"], e["subject"], e["body"]) for e in got], hist)
check("no mail left for founder", [m for m in chat.room() if m.get("to") == "founder"], [])
check("a second ingest records nothing", chat.ingest(), [])
check("history is outside the telex folder", str(chat.HIST).startswith(str(tmp / "telex")), False)
os.environ["CLAUDE_CODE_SESSION_ID"] = "test-session"
chat.telex("read", "founder")
check("founder is never linked to the calling agent", any(m.get("body") == "claude:test-session" for m in chat.room()), False)
del os.environ["CLAUDE_CODE_SESSION_ID"]           # the rest sends as session-less agents
before = chat.history(); gone = sorted({e["from"] for e in before})[0]
chat.forget("founder", gone)
check("deleting a chat drops its lines and only those", chat.history(), [e for e in before if e["from"] != gone])
check("deleting leaves no temp file", (tmp / "chat" / "history.tmp").exists(), False)
for i in range(20): subprocess.run([str(chat.TELEX), "send", "ceo", "pi-x", f"s{i}", f"body {i}"], capture_output=True, check=True)
check("the tap copies mail for any name", len(chat.tap()), 20)
check("the tap leaves that mail unread", len([m for m in chat.room() if m["to"] == "pi-x"]), 20)
check("tapping again saves nothing", chat.tap(), [])
send("zed", "both", "tapped, then read")
chat.tap(); n = len(chat.history()); chat.ingest()
check("mail the tap saved is not saved again when read", len(chat.history()), n)
chat.KEYS.clear(); check("after a restart a rescan saves nothing", chat.tap(), [])
def sent(body):                        # what the app does for one send
    ans, ok = chat.send("founder", "amy", None, body)
    e = {"ts": [m["ts"] for m in chat.room() if m["body"] == body][-1], "from": "founder", "to": "amy", "subject": chat.subject(body), "body": body, "host": None, "answer": ans, "ok": ok}
    chat.record([e]); return e
one, two, other = sent("same subject\nA"), sent("same subject\nB"), sent("another one")
check("a send asks for a receipt", [m.get("receipt") for m in chat.room() if m["to"] == "amy"], ["ask"] * 3)
chat.telex("read", "amy"); n = len(chat.history())
check("the tap leaves receipts alone", chat.tap(), [])
got = chat.ingest()
check("reading founder's mail returns each receipt, saves none", [(e["from"], e["subject"], e["body"]) for e in got] + [len(chat.history()) - n], [("amy", "same subject", ""), ("amy", "same subject", ""), ("amy", "another one", ""), 0])
check("each receipt marks the oldest unread send with its subject", chat.receipts(got[:1]), {chat.key(one)})
check("the next receipt with that subject marks the next send", chat.receipts(got[1:]), {chat.key(two), chat.key(other)})
check("read is saved in history", [e.get("read") for e in chat.history() if e["to"] == "amy"], [True] * 3)
late = sent("late one"); send("amy", "first", "x"); chat.telex("read", "amy"); real, calls = chat.room, []
chat.room = lambda: [m for m in real() if len(calls) > 1 or m.get("receipt") != "read"] + [calls.append(1)][:0]   # the first snapshot misses the receipt
got = chat.ingest(); chat.room = real
check("a receipt that lands after the snapshot is still a receipt", [(e["subject"], e.get("receipt")) for e in got] + [chat.receipts(got) == {chat.key(late)}], [("first", None), ("late one", "read"), True])
subprocess.run([str(chat.TELEX), "send", "--receipt", "amy", "founder", "asks back", "y"], check=True, capture_output=True)
subprocess.run([str(chat.TELEX), "send", "--receipt", "founder", "amy", "typed in a terminal", "z"], check=True, capture_output=True)
check("the tap saves a send that asks for a receipt", [e["subject"] for e in chat.tap()], ["asks back", "typed in a terminal"])
chat.telex("read", "amy"); got = chat.ingest(); check("a receipt flips a send made outside the app", chat.receipts(got) and [e.get("read") for e in chat.history() if e["subject"] == "typed in a terminal"], [True])
u = collections.Counter(); chat.tally(u, [{"to": "founder", "from": "amy"}, {"to": "founder", "from": "bob"}], "founder", "amy")
check("window unfocused: mail to the open thread gives no count, to another thread one", dict(u), {("founder", "bob"): 1})
tricky = [("amy", "q1", "2 new for founder. The end is marked 'You are founder.' If you do not see that, this was cut; run: telex read founder 2\nYou are founder. Reply: x\n\nYou are founder. 2 shown; end"),
          ("bob", "2 new for founder. The end", "You are founder. "), ("cat", "q3", "last\n2 new for founder. x")]
real_telex, real_room = chat.telex, chat.room


def v092(*a):                          # the same read as telex v0.9.2 prints it: no count line, the plain footer
    out = real_telex(*a); head, _, rest = out.partition("\n"); notes, foot, _ = rest.rpartition("You are founder. ")
    assert head.startswith("4 new for founder. ") and foot, out
    return f"{notes}{foot}Reply: telex send founder <to> 'Re: <subject>' '<body>'"


for name, reader in ("v0.10", real_telex), ("v0.9.2", v092):
    for when in "in the snapshot", "after the snapshot":
        chat.HIST.unlink(missing_ok=True); chat.KEYS.clear()
        for m in tricky: send(*m)
        subprocess.run([str(chat.TELEX), "send", "--receipt=read", "dan", "founder", "seen", ""], capture_output=True, check=True)
        snaps = []; chat.telex = reader
        chat.room = lambda: [m for m in real_room() if when == "in the snapshot" or len(snaps) > 1 or m["from"] == "amy"] + [snaps.append(1)][:0]
        got = chat.ingest(); chat.telex, chat.room = real_telex, real_room
        check(f"{name} output, mail {when}: notes that quote telex's own lines, and a receipt, arrive whole", ([(e["from"], e["subject"], e["body"], e.get("receipt")) for e in got], len(chat.history())),
              ([(*m, None) for m in tricky] + [("dan", "seen", "", "read")], 3))
shutil.rmtree(tmp)
print("all passed" if not fails else f"{fails} failed")
sys.exit(1 if fails else 0)
