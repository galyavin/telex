#!/bin/bash
# Tests for telex, run in a throwaway room and fake home. Usage: ./test.sh
set -u
SRC="$(cd "$(dirname "$0")" && pwd -P)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home" TELEX_DIR="$T/home/.telex"; unset CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID CLAUDE_CODE_EXECPATH PI_SESSION_ID ANTIGRAVITY_CONVERSATION_ID ANTIGRAVITY_LS_ADDRESS ANTIGRAVITY_CSRF_TOKEN
mkdir -p "$HOME/.claude" "$HOME/.pi/agent" "$HOME/.gemini/config" "$T/bin"; C="$SRC/telex"; LOG="$TELEX_DIR/telex.jsonl"
fails=0
count() { wc -l < "${1:-/dev/stdin}" | tr -d ' '; }          # lines in a file, or on stdin
rows() { jq -R -r "fromjson? | $1" "$LOG"; }                       # the room, lenient like telex itself
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (got '$2', want '$3')"; fails=$((fails+1)); fi; }
unread() { "$C" read "$1" | grep -c '^--- from'; }

# fake claude and codex come first on PATH, so the tests never reach the real ones.
# The fake session list holds every Claude session linked in the room, minus $HOME/stopped, each with
# the status in $HOME/status-<id> (default idle). A fake headless turn logs itself and reads its mail.
cat > "$T/bin/claude" <<'EOF'
#!/bin/sh
[ -d "$PWD" ] || { echo "The current directory no longer exists" >&2; exit 1; }   # like the real one
case "$1" in
  agents) printf '['; sep=
    for s in $(jq -R -n -r 'inputs | fromjson? | select(.to == "telex" and .subject == "join") | .body
        | select(startswith("claude:")) | ltrimstr("claude:")' "$TELEX_DIR/telex.jsonl" 2>/dev/null | sort -u); do
      grep -qx "$s" "$HOME/stopped" 2>/dev/null && continue
      printf '%s{"sessionId":"%s","status":"%s"}' "$sep" "$s" "$(cat "$HOME/status-$s" 2>/dev/null || echo idle)"; sep=,
    done; echo ']' ;;
  auth) printf '{"loggedIn":%s}\n' "$(cat "$HOME/loggedin" 2>/dev/null || echo true)" ;;
  -p) echo "$(pwd -P) session=${CLAUDE_CODE_SESSION_ID:-} $*" >> "$HOME/wakes"   # env -i keeps HOME, USER, PATH, TELEX_DIR
      for a in "$@"; do n="$a"; done; sleep 0.3; [ -f "$HOME/noread" ] || eval "${n##*Run: }" >/dev/null 2>&1   # the notice is the last argument
      echo "{\"session_id\":\"$3\"}" | CLAUDE_CODE_ENTRYPOINT=sdk-cli perl -e 'alarm 3; exec @ARGV' "$TELEX_DIR/telex" listen >/dev/null 2>&1; echo $? >> "$HOME/hook-rc"   # the turn's Stop hook
      [ "$(cat "$HOME/after" 2>/dev/null)" = 31 ] && { perl -MPOSIX -e 'setsid; exec "sleep", 32' & trap "kill $!; exit 143" TERM; }   # a background job outside its group, which claude ends on TERM
      sleep "$(cat "$HOME/after" 2>/dev/null || echo 0)" ;;
esac
EOF
printf '#!/bin/sh\n[ "$1" = app-server ] && { env | grep -cE "^(CLAUDE|PI_|ANTIGRAVITY_)" > "$HOME/daemon-env"; exit 0; }\necho "push $*" >> "$HOME/pushes"; [ -z "${FAKE_CODEX_WARN:-}" ] || echo "Warning: queued, but could not resume: $FAKE_CODEX_WARN" >&2; exit ${FAKE_CODEX_RC:-1}\n' > "$T/bin/codex"; chmod +x "$T/bin/claude" "$T/bin/codex"
# fake tailscale: this machine is 127.0.0.2, the other one ("m2host") 127.0.0.1, "theirs" is someone else's. Fake service managers only log.
cat > "$T/bin/tailscale" <<EOF
#!/bin/sh
[ -f "$T/ts-off" ] && exit 1
case "\$1 \$2" in "ip -4") case "\$3" in "") echo 127.0.0.2 ;; m1host) echo 127.0.0.2 ;; m2host|127.0.0.1) echo 127.0.0.1 ;; theirs) echo 127.0.0.9 ;; *) exit 1 ;; esac ;;
  "whois --json") if [ "\$3" = 127.0.0.9 ]; then echo '{"Node":{},"UserProfile":{"LoginName":"other@x"}}'
    elif [ "\$3" = 127.0.0.1 ] && [ "\$HOME" = "$T/m2" ] && [ -f "$T/whois" ]; then cat "$T/whois"
    else echo '{"Node":{},"UserProfile":{"LoginName":"me@x"}}'; fi ;; esac
EOF
printf '#!/bin/sh\necho "$(basename "$0") $*" >> "%s/svc"\n' "$T" | tee "$T/bin/launchctl" > "$T/bin/systemctl"
# fake Antigravity: curl answers GetConversation with $HOME/agy-<id> as its run state (none: not found); agentapi logs its sends
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
echo "$*" >> "$HOME/curl-argv"
for a in "$@"; do case "$a" in *conversationId*) c="$(echo "$a" | jq -r .conversationId)" ;; esac; done
[ -f "$HOME/agy-$c" ] && printf '{"state":{"runState":"%s"}}\n' "$(cat "$HOME/agy-$c")" || exit 22
EOF
mkdir -p "$HOME/.gemini/antigravity/bin" "$HOME/.gemini/antigravity/daemon"; printf '#!/bin/sh\necho "$ANTIGRAVITY_LS_ADDRESS $*" >> "$HOME/agy-sends"; echo RUN_STATE_RUNNING > "$HOME/agy-$3"\n' > "$HOME/.gemini/antigravity/bin/agentapi"
chmod +x "$T/bin/"* "$HOME/.gemini/antigravity/bin/agentapi"
export PATH="$T/bin:$PATH"

# install from a download that is then deleted (uninstall at the end must give back these settings exactly)
echo '{"model":"m","permissions":{"allow":["Bash(ls:*)"]}}' > "$HOME/.claude/settings.json"; cp "$HOME/.claude/settings.json" "$T/settings.orig"
mkdir -p "$T/dl"; cp -R "$SRC/telex" "$SRC/skill" "$SRC/pi" "$SRC/agy" "$T/dl/"; echo false > "$HOME/loggedin"
out="$("$T/dl/telex" install)"; rm -rf "$T/dl" "$HOME/loggedin"
check "install works without its download" "$([ -f "$TELEX_DIR/telex" ] && [ ! -L "$TELEX_DIR/telex" ] && echo '{}' | "$TELEX_DIR/telex" listen \
  && cat "$HOME/.claude/skills/telex/SKILL.md" "$HOME/.agents/skills/telex/SKILL.md" >/dev/null && echo yes)" "yes"
check "install adds the hooks and allow rules, keeps the rest" \
  "$(jq -c '[(.hooks.Stop|length), (.hooks.StopFailure|length), (.hooks.SessionStart|length), (.permissions.allow|length), .model]' "$HOME/.claude/settings.json")" '[1,1,1,3,"m"]'
check "install copies the Pi extension" "$(cmp -s "$SRC/pi/telex.ts" "$HOME/.pi/agent/extensions/telex.ts" && echo pi)" "pi"
check "install links the Antigravity plugin, with its skill" "$(readlink "$HOME/.gemini/config/plugins/telex")/$(count "$HOME/.gemini/config/plugins/telex/skills/telex/SKILL.md")" "$TELEX_DIR/agy/$(count "$SRC/skill/SKILL.md")"
check "install says how to sign in the CLI" "$(echo "$out" | grep -cF "\"$T/bin/claude\" auth login")" "1"
"$TELEX_DIR/telex" install >/dev/null; check "install again from the installed copy" "$?/$(jq '.hooks.Stop|length' "$HOME/.claude/settings.json")" "0/1"

"$C" read bob >/dev/null; CLAUDE_CODE_SESSION_ID=S-A "$C" read alice >/dev/null
check "send to someone new works, with a heads-up" "$("$C" send bob Carol.2 early bird | grep -c 'gets this when it first reads')" "1"
check "a new name's heads-up points to name@host for another machine" "$("$C" send bob dora hi x | grep -o 'If .*')" "If dora is on another machine, send to dora@<host>."
check "their mail waits until they first read" "$(unread Carol.2)" "1"
TMPDIR=/nonexistent "$C" send bob alice lock "x" >/dev/null 2>&1; check "lock does not depend on TMPDIR" "$?" "0"
"$C" read alice >/dev/null; a="$(cksum < "$LOG")"; out="$("$C" send bob alice words this body has no quotes)"
check "loose words after the text are refused, with the block form; nothing is stored" "$?/$(sed -n '1s/:.*//p;2p' <<<"$out" | tr '\n' '|')$([ "$a" = "$(cksum < "$LOG")" ] && echo same)" "1/Not sent|~/.telex/telex send bob alice <<'TELEX'|same"
CODEX_THREAD_ID=T-1 "$C" read cx >/dev/null
out="$("$C" send bob cx hi there 2>&1)"; rc=$?
check "failed Codex wake still counts as sent" "$rc/$(echo "$out" | grep -c 'Sent to cx')" "0/1"
mv "$LOG" "$LOG.keep"; "$C" send bob alice fresh room >/dev/null 2>&1; check "missing room file is recreated" "$?" "0"
mv "$LOG.keep" "$LOG"
"$C" send user alice hi there >/dev/null; "$C" send alice user Re:hi back >/dev/null
check "a first-time sender can get replies" "$(unread user)" "1"; "$C" read alice >/dev/null

BIG="$(perl -e 'print "it'"'"'s \"q\" ünï\n", "x" x 12000')"
for i in 1 2 3 4 5 6; do "$C" send bob alice "c$i" "$BIG" >/dev/null & done; wait
echo 'not json {' >> "$LOG"
check "concurrent sends stay whole" "$(rows 1 | count)" "$(( $(count "$LOG") - 1 ))"
check "bad line skipped, big mail read one per read" "$(unread alice)" "1"
while [ "$(unread alice)" -gt 0 ]; do :; done

for i in 1 2 3 4 5 6 7 8 9 10; do "$C" send bob alice "b$i" "$(perl -e 'print "y" x 3000')" >/dev/null; done
reads=0; total=0; while n="$(unread alice)"; [ "$n" -gt 0 ]; do reads=$((reads+1)); total=$((total+n)); done
check "bounded reads show all 10 in parts" "$total/$([ "$reads" -gt 1 ] && echo parts)" "10/parts"

"$C" send bob alice huge "$(perl -e 'print "z" x 40000')" >/dev/null
check "one 40 KB message shown whole" "$("$C" read alice | awk 'length($0)==40000' | count)" "1"

"$C" send bob alice away ping >/dev/null
check "the same session coming back gets waiting mail" "$(CLAUDE_CODE_SESSION_ID=S-A unread alice)" "1"

( sleep 14 | { "$C" send op1 op2 held >/dev/null 2>"$T/open"; echo $? >> "$T/open"; } ) & open=$!      # a pipe left open; its result is checked further down
( { printf 'half'; sleep 14; } | { "$C" send op1 op2 >/dev/null 2>"$T/open2"; echo $? >> "$T/open2"; } ) & open2=$!

# listener: rings for an open session (any status but stopped); Claude holds a ring until the session is free
hookin() { echo "{\"session_id\":\"$1\"}"; }
hookin NOPE | "$C" listen; check "listener: non-member exits" "$?" "0"
CLAUDE_CODE_SESSION_ID=S-GONE "$C" read gone >/dev/null; "$C" send bob gone hi x >/dev/null; mkdir "$T/gone"
( cd "$T/gone" && rmdir "$T/gone" && hookin S-GONE | perl -e 'alarm 5; exec @ARGV' "$C" listen 2>/dev/null; echo $? > "$T/gone.rc" )
check "listener: rings when its folder was deleted" "$(cat "$T/gone.rc")" "2"; "$C" read gone >/dev/null
"$C" send bob alice ring x >/dev/null; hookin S-A | "$C" listen 2>/dev/null; check "listener: rings when mail waits and the session is idle" "$?" "2"
"$C" read alice >/dev/null
CLAUDE_CODE_SESSION_ID=S-B "$C" read bea >/dev/null; echo waiting > "$HOME/status-S-B"
( hookin S-B | perl -e 'alarm 8; exec @ARGV' "$C" listen 2>/dev/null; echo $? > "$T/rang" ) & bea=$!
sleep 1; hookin S-B | "$C" listen; check "listener: only one runs" "$?" "0"
"$C" send bob bea held x >/dev/null; wait "$bea"; "$C" read bea >/dev/null; rm "$HOME/status-S-B"
check "listener: rings while its window waits for its user (Claude holds the ring until the prompt is answered)" "$(cat "$T/rang")" "2"
"$C" send bob bea unk x >/dev/null; hookin S-B | CLAUDE_CODE_EXECPATH=/bin/false perl -e 'alarm 8; exec @ARGV' "$C" listen 2>/dev/null
check "listener: rings when the session list can't be read" "$?" "2"; "$C" read bea >/dev/null
# the same newest mail rings at most 3 times per name; new mail or a reopened session starts the count again, a failed turn does not
hk() {                                       # one hook event, given 2 s: prints the name rung, or nothing; then no listener is left
  echo "{\"session_id\":\"S-R\",\"hook_event_name\":\"$1\"}" | "$C" listen > "$T/hk" 2>&1 & local i p=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
  pkill -f '_listen S-R$'; wait "$p" 2>/dev/null; sed -n 's/.* read //p' "$T/hk"; }
hk3() { local e="${1:-Stop}"; echo "$(hk "$e")$(hk "$e")$(hk "$e")$(hk "$e")"; }   # four turns that end with event $1
CLAUDE_CODE_SESSION_ID=S-R "$C" read r1 >/dev/null; "$C" send bob r1 one x >/dev/null; a="$(hk3)"; "$C" send bob r1 two x >/dev/null
check "listener: the same mail rings 3 times, then not; new mail rings again" "$a/$(hk3)" "r1r1r1/r1r1r1"
"$C" send bob r1 three x >/dev/null; a="$(hk3 StopFailure)"; "$C" send bob r1 four x >/dev/null
check "listener: when every turn fails, the same mail still rings only 3 times; new mail rings again" "$a/$(hk3 StopFailure)" "r1r1r1/r1r1r1"
check "listener: past the limit, a reopened session starts the count again" "$(hk SessionStart)$(hk3)" "r1r1r1"
( echo '{"session_id":"S-R","hook_event_name":"Stop"}' | "$C" listen >/dev/null 2>&1; echo $? > "$T/quiet" ) & q=$!
sleep 1; echo '{"session_id":"S-R","hook_event_name":"SessionStart"}' | "$C" listen 2>/dev/null; sleep 2; pkill -f '_listen S-R$'; wait "$q"; check "listener: a reopened session starts the count again in a quiet listener that is still running" "$(cat "$T/quiet")" "2"
CLAUDE_CODE_SESSION_ID=S-R "$C" read r2 >/dev/null; "$C" send bob r2 newer x >/dev/null; hk SessionStart >/dev/null
check "listener: two names on one session are both rung" "$(for i in 1 2 3 4 5 6; do hk Stop; done | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}')" "r1:2 r2:3 "
"$C" read r1 >/dev/null; "$C" read r2 >/dev/null
CLAUDE_CODE_SESSION_ID=S-X "$C" read xia >/dev/null; echo S-X > "$HOME/stopped"; echo false > "$HOME/loggedin"
"$C" send bob xia hi x >/dev/null; hookin S-X | "$C" listen 2>/dev/null; check "listener: exits when its session has stopped" "$?" "0"
rm "$HOME/loggedin"; : > "$HOME/stopped"; "$C" read xia >/dev/null

wait "$open" "$open2"; check "a pipe that never ends is refused after 10 s, also with half a note in it" "$(for f in open open2; do grep -c 'not sent' "$T/$f"; tail -1 "$T/$f"; done | tr '\n' ' ')$(rows 'select(.to == "op2")' | count)" "1 1 1 1 0"

# registration happens on send and read
CLAUDE_CODE_SESSION_ID=S-M "$C" send matilda alice hi there >/dev/null; "$C" send alice matilda re back >/dev/null
hookin S-M | "$C" listen 2>/dev/null; check "a first send makes the sender wakeable" "$?" "2"; "$C" read matilda >/dev/null
CLAUDE_CODE_SESSION_ID=S-W "$C" read wendy >/dev/null; "$C" send bob wendy hi x >/dev/null
hookin S-W | "$C" listen 2>/dev/null; check "a first read makes the reader wakeable" "$?" "2"; "$C" read wendy >/dev/null
"$C" read alice >/dev/null; "$C" send alice bob x y >/dev/null; "$C" send bob alice ping x >/dev/null
hookin S-A | "$C" listen 2>/dev/null; check "a terminal using alice's name leaves her wakes alone" "$?" "2"; "$C" read alice >/dev/null
CLAUDE_CODE_SESSION_ID=S-A2 "$C" read alice >/dev/null; "$C" send bob alice moved x >/dev/null
hookin S-A2 | "$C" listen 2>/dev/null; a2=$?; hookin S-A | "$C" listen 2>/dev/null; a1=$?
check "a newer session takes over the name" "$a2/$a1" "2/0"

# a takeover while the old session's listener runs: only the new owner is woken
CLAUDE_CODE_SESSION_ID=Z-OLD "$C" read zed >/dev/null
( hookin Z-OLD | "$C" listen > "$T/old.out" 2>&1; echo $? > "$T/old.rc" ) & old=$!
sleep 1.5; CLAUDE_CODE_SESSION_ID=Z-NEW "$C" read zed >/dev/null
( hookin Z-NEW | "$C" listen > "$T/new.out" 2>&1; echo $? > "$T/new.rc" ) & new=$!
sleep 1.5; "$C" send bob zed "for the new owner" x >/dev/null; wait "$old" "$new"
check "takeover: old listener goes quiet, new one rings" "$(cat "$T/old.rc")/$(grep -c 'New telex' "$T/old.out")/$(cat "$T/new.rc")" "0/0/2"
"$C" read zed >/dev/null

# a session that has a name gets no name linked elsewhere by reading or sending under it; `takeover` moves it
G() { CLAUDE_CODE_SESSION_ID="$1" "$C" "${@:2}"; }; at() { rows "select(.subject == \"join\" and .from == \"$1\") | .body" | tail -1; }
G G-V read vera >/dev/null; G G-K read dick >/dev/null; "$C" read plain >/dev/null; "$C" send bob dick private x >/dev/null; "$C" send bob plain private x >/dev/null
echo '{"ts":"2026-01-01T00:00:00Z","from":"far","to":"telex","subject":"join","body":"ts:127.0.0.9"}' >> "$LOG"
a="$(cksum < "$LOG")"; out="$(G G-V read dick)"; rc=$?
check "guard: reading another session's name opens nothing, moves nothing, and says what to do" "$rc/$out/$([ "$a" = "$(cksum < "$LOG")" ] && echo same)" \
  "0/Not opened: dick is the mailbox of another session, and you are vera. Replies to you come to your own mailbox: ~/.telex/telex read vera. If your user gave you the name dick, take it over: ~/.telex/telex read dick takeover/same"
check "guard: the same for a name linked to a plain terminal or to another machine" "$(for i in plain far; do G G-V read "$i" | grep -c "^Not opened: $i is"; done | tr '\n' ' ')$([ "$a" = "$(cksum < "$LOG")" ] && echo same)" "1 1 same"
G G-V read vera2 >/dev/null; check "guard: a session with several names is told them all, and to read the first" "$(G G-V read dick | grep -o 'you are .*mailbox: .*vera[0-9]*\. If')" "you are vera, vera2. Replies to you come to your own mailbox: ~/.telex/telex read vera. If"
out="$(G G-V send dick bob 'as dick' x)"; b="$(G G-V send plain bob 'as plain' x | tail -1)"      # bob's mail to dick waits: no reason to refuse, since vera can't read it
check "guard: a send under such a name goes out, the link stays, and the last line says where replies go" "$(head -1 <<<"$out" | cut -c1-11)/$(tail -1 <<<"$out")/$b/$(at dick)/$(at plain)/$(rows 'select(.to == "bob" and (.subject | startswith("as "))) | .from' | tr '\n' ' ')" \
  "Sent to bob/dick stays linked to its own session, so replies go there, not to you./plain stays linked to its own session, so replies go there, not to you./claude:G-K/none/dick plain "
check "guard: no such line for a sender's own name, a new name or a plain terminal" "$({ G G-V send vera bob own x; G G-V send vera3 bob new x; "$C" send dick bob term x; } | grep -c 'stays linked')/$(at vera3)/$(at dick)" "0/claude:G-V/claude:G-K"
G G-V read dick 1 >/dev/null; check "guard: looking back at a name's read notes stays open to all, and moves nothing" "$(G G-V read dick 1)/$(at dick)" "No read notes kept for dick./claude:G-K"
check "guard: the owner reads as before" "$(G G-K read dick | grep -c '^--- from bob')" "1"; "$C" send bob dick handover x >/dev/null
check "takeover: links the name to this session and reads its mail; the old session's own names stay" "$(G G-V read Dick takeover | grep -c '^--- from bob .*: handover')/$(at dick)/$(at vera)" "1/claude:G-V/claude:G-V"
check "takeover: works for a new name, one's own, and one linked elsewhere" "$(for i in fresh dick plain far; do G G-V read "$i" takeover | grep -c "^Not opened"; at "$i"; done | tr '\n' ' ')" "0 claude:G-V 0 claude:G-V 0 claude:G-V 0 claude:G-V "
"$C" read dick takeover >/dev/null; check "takeover: a plain terminal reads, and never replaces a session" "$?/$(at dick)" "0/claude:G-V"
G G-N read dick >/dev/null; check "guard: a session with no name yet still gets a linked name" "$(at dick)" "claude:G-N"
"$C" read dick later >/dev/null 2>&1; check "guard: any other word after the name is refused" "$?" "2"; "$C" read bob >/dev/null

# an upgrade reaches a running listener: it carries on in the new code
CLAUDE_CODE_SESSION_ID=S-UP "$C" read upa >/dev/null
( hookin S-UP | "$TELEX_DIR/telex" listen > "$T/up.out" 2>&1; echo $? > "$T/up.rc" ) & up=$!
sleep 1.2; sed 's/New telex\./New telex (upgraded)./' "$TELEX_DIR/telex" > "$TELEX_DIR/telex.tmp"
chmod +x "$TELEX_DIR/telex.tmp"; mv "$TELEX_DIR/telex.tmp" "$TELEX_DIR/telex"
sleep 1.2; "$C" send bob upa hi x >/dev/null; wait "$up"
check "an upgrade reaches a running listener" "$(cat "$T/up.rc")/$(grep -c 'New telex (upgraded)\. Run: .* read upa' "$T/up.out")" "2/1"
cp "$C" "$TELEX_DIR/telex"; "$C" read upa >/dev/null

"$C" send bob telex x y >/dev/null 2>&1; a=$?; "$C" read telex >/dev/null 2>&1; b=$?
check "telex is not a usable name" "$a/$b" "1/1"

# a stopped Claude session gets headless turns, in its own folder, until its mail is read; a running one is left to its listener
mkdir -p "$T/proj" "$HOME/.claude/projects/p"; echo '{"cwd":"'"$T/proj"'"}' > "$HOME/.claude/projects/p/S-STOP.jsonl"
FAKE_LOG="$HOME/wakes"; : > "$FAKE_LOG"; echo S-STOP > "$HOME/stopped"
CLAUDE_CODE_SESSION_ID=S-STOP "$C" read sleepy >/dev/null
out="$(CLAUDE_CODE_SESSION_ID=S-SENDER "$C" send bob sleepy hi there)"
"$C" send bob sleepy again x >/dev/null; sleep 1.5
check "stopped session gets one turn, in its folder, as itself, and reads" \
  "$(count "$FAKE_LOG")/$(grep -c "^$(realpath "$T/proj") session= -p --resume S-STOP New telex\. Run: .*read sleepy" "$FAKE_LOG")/$(echo "$out" | grep -c 'started a turn')/$(unread sleepy)" "1/1/1/0"
: > "$FAKE_LOG"; : > "$HOME/stopped"; a="$("$C" send bob sleepy running x)"; echo waiting > "$HOME/status-S-STOP"; w="$("$C" send bob sleepy asking x)"; rm "$HOME/status-S-STOP"
perl -MFcntl=:flock -e 'open F, ">>", shift; flock F, LOCK_EX; sleep 2' "$TELEX_DIR/.listen-S-STOP" & sleep 0.5; l="$("$C" send bob sleepy heard x)"; wait; sleep 0.5
check "an open session starts no turn; with no listener the sender is told why, by status" "$(count "$FAKE_LOG")/$(grep -c 'open but not listening yet; it gets this when its current turn ends' <<<"$a")/$(grep -c 'waiting for someone to answer it' <<<"$w")/$(count <<<"$l")" "0/1/1/1"
printf '{"cwd":"%s"}\n{"cwd":"%s"}\n' "$T/moved-away" "$T/proj" > "$HOME/.claude/projects/p/S-MV.jsonl"      # the folder was renamed mid-session
CLAUDE_CODE_SESSION_ID=S-MV "$C" read mvx >/dev/null; echo S-MV > "$HOME/stopped"; : > "$FAKE_LOG"
"$C" send bob mvx hi x >/dev/null; sleep 1.5
check "a session whose first folder is gone is woken in its last one" "$(grep -c "^$(realpath "$T/proj") session= -p --resume S-MV" "$FAKE_LOG")/$(unread mvx)" "1/0"
# a headless turn runs in the permission mode the session last used outside headless turns (the app does not pass it on)
printf '{"cwd":"%s"}\n{"entrypoint":"claude-desktop","permissionMode":"bypassPermissions"}\n{"entrypoint":"sdk-cli","permissionMode":"default"}\n' "$T/proj" > "$HOME/.claude/projects/p/S-PM.jsonl"
CLAUDE_CODE_SESSION_ID=S-PM "$C" read pmx >/dev/null; echo S-PM > "$HOME/stopped"; : > "$FAKE_LOG"
"$C" send bob pmx hi x >/dev/null; sleep 1.5
check "a woken session keeps its own permission mode" "$(grep -c -- "-p --resume S-PM --permission-mode bypassPermissions New telex\. Run: .*read pmx" "$FAKE_LOG")/$(unread pmx)" "1/0"
# a listener that outlived its session still holds its lock: on seeing the mail it leaves a waker that starts the turn; one turn, not two
echo '{"cwd":"'"$T/proj"'"}' > "$HOME/.claude/projects/p/S-OLD.jsonl"; CLAUDE_CODE_SESSION_ID=S-OLD "$C" read oldl >/dev/null
( hookin S-OLD | "$C" listen >/dev/null 2>&1 ) & ol=$!; sleep 0.5; echo S-OLD > "$HOME/stopped"; : > "$FAKE_LOG"
out="$("$C" send bob oldl hi x)"; sleep 1.5; wait $ol
check "a stale listener's lock: the first send still starts a turn" "$(grep -c -- '-p --resume S-OLD' "$FAKE_LOG")/$(echo "$out" | grep -c 'on the way')/$(unread oldl)" "1/1/0"
: > "$HOME/stopped"
# the same listener orphaned (its listen hook is gone): its waker still starts the turn
command -v lockf >/dev/null && L=(lockf -s -k -t 0) || L=(flock -n -o); echo '{"cwd":"'"$T/proj"'"}' > "$HOME/.claude/projects/p/S-ORF.jsonl"
CLAUDE_CODE_SESSION_ID=S-ORF "$C" read orfl >/dev/null; ( "${L[@]}" "$TELEX_DIR/.listen-S-ORF" "$C" _listen S-ORF >/dev/null 2>&1 ) & ol=$!; sleep 0.5
echo S-ORF > "$HOME/stopped"; : > "$FAKE_LOG"; out="$("$C" send bob orfl hi x)"; sleep 1.5; wait $ol
check "an orphaned stale listener: the first send still starts a turn" "$(grep -c -- '-p --resume S-ORF' "$FAKE_LOG")/$(echo "$out" | grep -c 'on the way')/$(unread orfl)" "1/1/0"
: > "$HOME/stopped"
# /clear or compaction moves a conversation to a new session id; the new transcript says where it came from
mk() { mkdir -p "$HOME/.claude/projects/$1"; printf '{"type":"derived-from","v":1,"sessionId":"%s","sessions":[{"type":"claude_code_session","id":"%s","via":"%s"}]}\n{"cwd":"%s"}\n' "$2" "$3" "$4" "$T/proj" > "$HOME/.claude/projects/$1/$2.jsonl"; }
link() { grep "\"from\":\"$1\",\"to\":\"telex\"" "$LOG" | tail -1 | grep -o 'claude:[^"]*'; }
woke() { : > "$FAKE_LOG"; CLAUDE_CODE_SESSION_ID="$2" "$C" read "$1" >/dev/null; perl -e "alarm 10; exec @ARGV" "$C" send bob "$1" hi x >/dev/null; sleep 1.5; grep -o -- '--resume [^ ]*' "$FAKE_LOG" | cut -c10- | tr '\n' ' '; link "$1"; }
mk p S-C1 S-C0 launch; mk p S-C2 S-C1 clear; printf 'S-C1\nS-C2\n' > "$HOME/stopped"
check "after /clear, mail to the old session wakes the new one, which takes the name" "$(woke cl1 S-C1)" "S-C2 claude:S-C2"
mk p S-H2 S-H1 clear; mk p S-H3 S-H2 compact; echo '{}' > "$HOME/.claude/projects/p/S-H1.jsonl"; printf 'S-H1\nS-H2\nS-H3\n' > "$HOME/stopped"
check "a chain of clears is followed to its end" "$(woke ch1 S-H1)" "S-H3 claude:S-H3"
echo '{}' > "$HOME/.claude/projects/p/S-G1.jsonl"; mk p S-G2 S-G1 clear; printf 'S-G1\nS-G2\n' > "$HOME/stopped"; CLAUDE_CODE_SESSION_ID=S-G2 "$C" read gown >/dev/null
check "guard: the move after /clear still reaches a new session that already has a name" "$(woke gcl S-G1)" "S-G2 claude:S-G2"
mk p S-SF S-SF compact; echo S-SF > "$HOME/stopped"
check "a compaction record pointing at itself is not a successor" "$(woke sf1 S-SF)" "S-SF claude:S-SF"
echo '{}' > "$HOME/.claude/projects/p/S-R1.jsonl"; mk p S-R2 S-R1 resume; mk p2 S-O2 S-R1 clear; printf 'S-R1\nS-R2\nS-O2\n' > "$HOME/stopped"
check "a /resume record, or one in another project folder, is not a successor" "$(woke rs1 S-R1)" "S-R1 claude:S-R1"
echo '{}' > "$HOME/.claude/projects/p/S-U1.jsonl"; mk p S-U2 S-U1 clear; echo S-U1 > "$HOME/stopped"
check "a running new session gets the name and no headless turn" "$(woke un1 S-U1)" "claude:S-U2"
: > "$HOME/stopped"; : > "$FAKE_LOG"
mkdir -p "$T/locked"; chmod 000 "$T/locked"; echo '{"cwd":"'"$T/locked"'"}' > "$HOME/.claude/projects/p/S-LK.jsonl"
CLAUDE_CODE_SESSION_ID=S-LK "$C" read lkx >/dev/null; echo S-LK > "$HOME/stopped"; out="$("$C" send bob lkx hi x 2>/dev/null)"; chmod 755 "$T/locked"
check "a drive that cannot start is not reported as started" "$(echo "$out" | grep -c 'Could not wake lkx')/$(echo "$out" | grep -c 'started a turn')" "1/0"
: > "$HOME/stopped"; : > "$FAKE_LOG"
echo S-STOP > "$HOME/stopped"; echo false > "$HOME/loggedin"
out="$("$C" send bob sleepy nologin x)"; out="$out$("$C" send bob sleepy nologin2 x)"; sleep 0.5
check "without a CLI sign-in every send only reports" "$(count "$FAKE_LOG")/$(echo "$out" | grep -c "isn't running")" "0/2"
rm "$HOME/loggedin"
mkdir -p "$T/oldbin"; printf '#!/bin/sh\ncase "$1" in agents) echo "unknown command" >&2; exit 1 ;; auth) echo "{\\"loggedIn\\":true}" ;; -p) echo started >> "$HOME/wakes" ;; esac\n' > "$T/oldbin/claude"
chmod +x "$T/oldbin/claude"; : > "$FAKE_LOG"
out="$(PATH="$T/oldbin:$PATH" "$C" send bob sleepy oldcli x)"; sleep 0.5
check "an unanswerable running check starts no turn and says so" "$(count "$FAKE_LOG")/$(echo "$out" | grep -c "Couldn't check")/$(echo "$out" | grep -c 'was stopped')" "0/1/0"
: > "$FAKE_LOG"            # Codex kills a command's whole process group when it ends
( perl -e 'setpgrp(0, 0); exec @ARGV' sh -c '"$1" send bob sleepy detached x >/dev/null; kill -9 -$$' _ "$C"; true ) 2>/dev/null; sleep 1.5
check "the turn survives its launcher's process group being killed" "$(count "$FAKE_LOG")" "1"
"$C" read sleepy >/dev/null

# mail that lands during a headless turn gets the next one (the sender is told the turn is busy); turns that never read stop after three
CLAUDE_CODE_SESSION_ID=S-D "$C" read dora >/dev/null; echo S-D > "$HOME/stopped"; echo 1 > "$HOME/after"; : > "$FAKE_LOG"
"$C" send bob dora first x >/dev/null; sleep 0.8; out="$("$C" send bob dora follow-up x)"; sleep 3
check "a follow-up during a headless turn gets the next turn" "$(count "$FAKE_LOG")/$(echo "$out" | grep -c 'busy with a headless turn')/$(unread dora)" "2/1/0"
rm "$HOME/after"; CLAUDE_CODE_SESSION_ID=S-CAP "$C" read cap >/dev/null; echo S-CAP > "$HOME/stopped"; touch "$HOME/noread"; : > "$FAKE_LOG"
"$C" send bob cap x y >/dev/null; sleep 2
check "headless turns stop after three" "$(count "$FAKE_LOG")" "3"
rm "$HOME/noread"; "$C" read cap >/dev/null
# a turn still running at the limit (900 s, 1 s in this copy) is killed with its process group; its note is the next turn's mail
mkdir -p "$T/short"; perl -pe 's/\b900\b/1/' "$C" > "$T/short/telex"; chmod +x "$T/short/telex"
CLAUDE_CODE_SESSION_ID=S-LONG "$C" read lng >/dev/null; echo S-LONG > "$HOME/stopped"; echo 31 > "$HOME/after"; : > "$FAKE_LOG"
"$T/short/telex" send bob lng x y >/dev/null; sleep 4.5
check "a turn over the limit is killed and leaves a note for the next" "$(count "$FAKE_LOG")/$(pgrep -fx 'sleep 3[12]' | wc -l | tr -d ' ')/$(rows 'select(.to == "lng") | .from + ": " + .subject')" "3/0/telex: Your headless turn was stopped"
"$C" read lng >/dev/null
# the session is opened during a drive: its own hook's listener (not the turn's, sdk-cli) stands the drive down, leaves the note and rings
CLAUDE_CODE_SESSION_ID=S-SD "$C" read sdn >/dev/null; echo S-SD > "$HOME/stopped"; : > "$FAKE_LOG"
"$C" send bob sdn x y >/dev/null; sleep 0.6; : > "$HOME/stopped"; hookin S-SD | CLAUDE_CODE_ENTRYPOINT=sdk-cli perl -e 'alarm 5; exec @ARGV' "$C" listen; a=$?
out="$(hookin S-SD | perl -e 'alarm 5; exec @ARGV' "$C" listen 2>&1)"; rc=$?
check "an opened session's listener stands a drive down and rings; a headless one does not" \
  "$a/$(count "$FAKE_LOG")/$(pgrep -fx 'sleep 3[12]' | wc -l | tr -d ' ')/$rc/$(echo "$out" | grep -c 'read sdn')/$(rows 'select(.to == "sdn") | .subject')" "0/1/0/2/1/Your headless turn was stopped"
rm "$HOME/after"; "$C" read sdn >/dev/null
check "a headless turn's Stop hook exits at once" "$(sort -u "$HOME/hook-rc" | tr '\n' ' ')" "0 "

# each send queues a Codex notice, except while one waits in Codex's queue for a thread it has loaded (writer lock held)
CODEX_THREAD_ID=T-2 "$C" read cx2 >/dev/null; : > "$HOME/pushes"
for i in 1 2 3; do FAKE_CODEX_RC=0 "$C" send bob cx2 "b$i" x >/dev/null; done
check "with no Codex queue to read, every send queues a notice" "$(count "$HOME/pushes")" "3"
check "a Codex wake queues through the running daemon (--remote)" "$(grep -c "queue --remote unix:// " "$HOME/pushes")" "3"
lk="$HOME/.codex/thread-writer-locks/T-2.lock"; mkdir -p "${lk%/*}"; : > "$lk"; : > "$HOME/pushes"
sqlite3 "$HOME/.codex/queue_1.sqlite" "create table queued_items (id, thread_id, payload_json, queue_order, created_at_ms, updated_at_ms);
  insert into queued_items values ('q1', 'T-2', '{\"UserInput\":{\"content\":[{\"type\":\"text\",\"text\":\"New telex. Run: ~/.telex/telex read cx2\"}]}}', 1, 0, 0)"
perl -MFcntl=:flock -e 'open F, ">>", shift; flock F, LOCK_EX; sleep 3' "$lk" & sleep 0.5
FAKE_CODEX_RC=0 "$C" send bob cx2 held x >/dev/null; wait; FAKE_CODEX_RC=0 "$C" send bob cx2 free x >/dev/null
CODEX_THREAD_ID=T-4 "$C" read cx4 >/dev/null; : > "${lk%/*}/T-4.lock"; perl -MFcntl=:flock -e 'open F, ">>", shift; flock F, LOCK_EX; sleep 2' "${lk%/*}/T-4.lock" & sleep 0.5
FAKE_CODEX_RC=0 "$C" send bob cx4 other x >/dev/null; wait
check "a waiting notice skips the queue only while its thread's lock is held" "$(cut -d" " -f6 "$HOME/pushes" | tr '\n' ' ')" "T-2 T-4 "
CODEX_THREAD_ID=T-2 "$C" read cx2b >/dev/null; : > "$HOME/pushes"; perl -MFcntl=:flock -e 'open F, ">>", shift; flock F, LOCK_EX; sleep 3' "$lk" & sleep 0.5
FAKE_CODEX_RC=0 "$C" send bob cx2b new x >/dev/null; FAKE_CODEX_RC=0 "$C" send bob cx2 again x >/dev/null; wait
check "a waiting notice for one name on a thread does not hold back another name's" "$(grep -c 'read cx2b' "$HOME/pushes")/$(count "$HOME/pushes")" "1/1"; "$C" read cx2b >/dev/null
"$C" read cx2 >/dev/null; "$C" read cx4 >/dev/null
CODEX_THREAD_ID=T-3 "$C" read cx3 >/dev/null; FAKE_CODEX_RC=0 FAKE_CODEX_WARN="thread already has an active writer (code -32600)" "$C" send cxs cx3 open x | grep -c 'Could not wake' > "$T/aw"; "$C" read cx3 >/dev/null; out="$(CLAUDE_CODE_SESSION_ID=S-C CLAUDECODE=1 CLAUDE_CODE_MESSAGING_TOKEN=t PI_CODING_AGENT=1 ANTIGRAVITY_CSRF_TOKEN=t FAKE_CODEX_RC=0 FAKE_CODEX_WARN=1 "$C" send cxs cx3 hi x)"
check "a Codex queue that warns is not a wake (but an active writer is); the daemon starts with no agent vars" \
  "$(cat "$T/aw")/$(echo "$out" | grep -c 'Could not wake cx3')/$(cat "$HOME/daemon-env")" "0/1/0"
"$C" read cx3 >/dev/null

# Pi: a Pi session links as pi:<id> even inside another agent; its extension asks _bell
PI_SESSION_ID=P-1 CLAUDE_CODE_SESSION_ID=S-OUTER "$C" read pia >/dev/null
check "a Pi worker inside a Claude session links as itself" "$(rows 'select(.subject=="join" and .from=="pia") | .body')" "pi:P-1"
a="$("$C" _bell pi:P-1)"; "$C" send bob pia hi x >/dev/null; b="$("$C" _bell pi:P-1)"; "$C" read pia >/dev/null; c="$("$C" _bell pi:P-1)"
check "_bell rings only while mail waits" "$([ -z "$a" ] && echo quiet)/$(echo "$b" | grep -c 'read pia$')/$([ -z "$c" ] && echo quiet)" "quiet/1/quiet"
ub() { "$C" send bob pia "$1" x >/dev/null; "$C" _bell pi:P-1 | head -1 | cut -d. -f1; }
check "_bell knows two levels: INTERRUPT first, all else (URGENT too) is plain" "$(ub 'not INTERRUPT: x')/$(ub 'URGENT: stop')/$(ub 'INTERRUPT: now')/$(ub later)" \
  "New telex/New telex/Interrupt telex/Interrupt telex"
"$C" read pia >/dev/null; check "_bell is quiet again once that mail is read" "$("$C" _bell pi:P-1)" ""
PI_SESSION_ID=P-2 "$C" send old1 bob x y >/dev/null; PI_SESSION_ID=P-2 "$C" read new1 >/dev/null; "$C" send bob old1 hi x >/dev/null
check "a session that took a second name still rings for the first" "$("$C" _bell pi:P-2 | grep -c 'read old1$')" "1"
"$C" send bob new1 'INTERRUPT: stop' x >/dev/null
check "an INTERRUPT on a session's second name is found and named" "$("$C" _bell pi:P-2 | grep -c '^Interrupt telex. Run: .* read new1$')" "1"
"$C" read new1 >/dev/null
"$C" read old1 >/dev/null; "$C" read bob >/dev/null
k1="$("$C" send bob pia a x >/dev/null; "$C" _bell pi:P-1 | sed -n 2p)"; "$C" send bob other b x >/dev/null; k2="$("$C" _bell pi:P-1 | sed -n 2p)"
"$C" send bob pia c x >/dev/null; check "_bell's key changes with new mail for the session, not with other traffic" "$([ "$k1" = "$k2" ] && echo same)/$([ "$k2" != "$("$C" _bell pi:P-1 | sed -n 2p)" ] && echo new)" "same/new"
"$C" read pia >/dev/null; "$C" read other >/dev/null

# the Pi extension itself, in node with a fake Pi: its turns never read the mail (a usage limit) while the room stays busy
if command -v node >/dev/null || [ -n "${CI:-}" ]; then
  PI_SESSION_ID=F-1 "$C" read pf >/dev/null; PI_SESSION_ID=F-1 "$C" read pg >/dev/null
  cat > "$T/pi.mjs" <<'JS'
const [ext, C] = process.argv.slice(2), { execFileSync } = await import("node:child_process");
const ticks = [], on = {}, log = []; let idle = true; globalThis.setInterval = f => (ticks.push(f), {});
(await import(ext)).default({ on: (e, f) => (on[e] = f), sendUserMessage: (m, o) => log.push((o ? "steer " : "ring ") + m.split(" ")[0]) });
on.session_start({}, { hasUI: true, sessionManager: { getSessionId: () => "F-1" }, isIdle: () => idle, abort: () => log.push("abort") });
const step = (s, to = "pf") => { if (s) execFileSync(C, ["send", "bob", to, s, "x"]); ticks[0](); return new Promise(r => setTimeout(r, 500)); };
const read = () => execFileSync(C, ["read", "pf"]), end = async () => { idle = true; on.agent_settled?.(); await step(); }, turn = () => { log.push("|"); idle = false; on.agent_start?.(); };
await step("hi"); for (const i of [1, 2, 3, 4]) await step("noise", "pfo");      // failed turns, other traffic
await step("second");                                                             // new mail rings once more
turn(); read(); await step("one"); for (const to of ["pf", "pg", "pfo"]) await step("more", to);   // a busy turn is told once, also when more mail comes, on another name too
log.push("|"); await end(); await end(); await step("noise", "pfo");                           // it failed before the read, and so did the turn of the ring: one ring, then silence
await step(); turn(); await step();                                               // the next turn is told of the old mail, with no change in the room
read(); execFileSync(C, ["read", "pg"]); await step("URGENT: u");                 // read, and new mail before the next look
await end(); read(); await step();
turn(); await step("plain"); await step("INTERRUPT: i"); await step("noise", "pfo"); await end();   // passes a waiting notice, aborts once
idle = false; await step("during the read"); await step("noise", "pfo"); await end();   // no abort of the read turn
turn(); await step(); read(); await step("INTERRUPT: again");                     // the first is read, and another comes before the next look
await end(); read(); log.push("|"); await step("INTERRUPT: at idle"); idle = false; await step("noise", "pfo");   // the turn of a ring is neither aborted
await end(); read(); await step("at idle"); idle = false; await step("noise", "pfo");   // nor told twice
await end(); read(); log.push("|"); await step("INTERRUPT: unread"); turn(); await step(); await end(); turn(); await step(); await step("more");   // the turn of the ring fails before the read
console.log(log.join(" "));
JS
  pi="$(node "$T/pi.mjs" "$SRC/pi/telex.ts" "$C" 2>&1)"; part() { echo "$pi" | cut -d'|' -f"$1" | xargs; }
  check "an idle Pi session rings once per new message, however busy the room" "$(part 1)" "ring New ring New"
  check "a busy Pi session is told at its next step, once while that mail is unread" "$(part 2)" "steer New"
  check "mail a Pi turn left unread rings once when it ends" "$(part 3)" "ring New"
  check "a later Pi turn is told too, and again for mail that comes right after the read" "$(part 4)" "steer New steer New ring New"
  check "an INTERRUPT passes a waiting notice, aborts once, and does not abort the read turn" "$(part 5)" "steer New abort ring Interrupt ring Interrupt"
  check "an INTERRUPT that comes right after the last one was read still aborts" "$(part 6)" "abort ring Interrupt"
  check "the turn of a ring is not aborted or told again" "$(part 7)" "ring Interrupt ring New"
  check "a later turn is told once of an INTERRUPT left unread, and is not aborted" "$(part 8)/$(part 9)/$(part 10)" "ring Interrupt//steer Interrupt"
  "$C" read pf >/dev/null; "$C" read pg >/dev/null; "$C" read pfo >/dev/null
else echo "skip the Pi extension test: no node"; fi

# Antigravity: a notice only to an idle conversation, through the hub of a running Antigravity; its Stop hook rings after a turn
sh -c 'exit 0' & wait $!; echo "{\"pid\":$!,\"httpPort\":1,\"csrfToken\":\"dead\"}" > "$HOME/.gemini/antigravity/daemon/hub_0.json"   # a dead Antigravity's hub
echo "{\"pid\":$$,\"httpPort\":4242,\"csrfToken\":\"tk-secret\"}" > "$HOME/.gemini/antigravity/daemon/hub_1.json"
ANTIGRAVITY_CONVERSATION_ID=G-1 "$C" read ag >/dev/null; echo RUN_STATE_IDLE > "$HOME/agy-G-1"
check "an Antigravity conversation links as agy:<id>" "$(rows 'select(.subject=="join" and .from=="ag") | .body')" "agy:G-1"
"$C" send bob ag hi x >/dev/null; "$C" send bob ag again x >/dev/null
check "an idle conversation gets one notice per burst (the notice starts a turn), through the live hub" "$(cat "$HOME/agy-sends")" \
  "127.0.0.1:4242 send-message --title=telex G-1 New telex. Run: ~/.telex/telex read ag"
check "the Antigravity token never shows in curl's command line" "$(grep -c tk-secret "$HOME/curl-argv")/$(count "$HOME/curl-argv")" "0/2"
hook() { (cd "$TELEX_DIR/agy" && echo "{\"terminationReason\":\"$1\",\"conversationId\":\"G-1\"}" | sh -c "$(jq -r '.telex.Stop[0].command' hooks.json)"); }
check "the Stop hook continues only after a plain turn end with mail waiting" "$(hook NO_TOOL_CALL | jq -r .decision)/$(hook USER_CANCELED)" "continue/{}"
"$C" read ag >/dev/null; check "the Stop hook is quiet once the mail is read" "$(hook NO_TOOL_CALL)" "{}"
check "a busy conversation gets no notice" "$("$C" send bob ag busy x | count)/$(count "$HOME/agy-sends")" "1/1"; "$C" read ag >/dev/null
rm "$HOME/agy-G-1"; a="$("$C" send bob ag gone x | grep -c "Antigravity isn't running; ag gets it")"; "$C" read ag >/dev/null
echo RUN_STATE_IDLE > "$HOME/agy-G-1"; rm "$HOME/.gemini/antigravity/daemon/hub_1.json"
check "an unknown conversation, or only a dead Antigravity's hub: no notice, and says so" "$a/$("$C" send bob ag off x | grep -c "Antigravity isn't running")/$(count "$HOME/agy-sends")" "1/1/1"
"$C" read ag >/dev/null

# names ignore case
check "Bob and bob are one mailbox" "$("$C" send carol Bob hi x | head -1)/$(unread bob)" "Sent to bob./1"
uh() { "$C" send carol uh1 "$1" x | sed 's/.*reads)//; s/ If uh1 .*//'; }                # a sender sees mail piling up; a new name gets the same hint
check "a burst of 3 shows no hint, then 2, then 3 unread" "$(uh a)|$(uh b)|$(uh c)" ".| (2 unread, oldest 0 min).| (3 unread, oldest 0 min)."
age() { jq -cn --argjson s "$1" '{ts: (now - $s | todate), from: "x", to: "uh2", subject: "old", body: ""}' >> "$LOG"; "$C" send carol uh2 n x | grep -o 'oldest [^)]*'; "$C" read uh2 >/dev/null; }
check "the oldest one's age rounds down: min, h, days" "$(age 3540)/$(age 3600)/$(age 172000)/$(age 172800)" "oldest 59 min/oldest 1 h/oldest 47 h/oldest 2 days"

# read mail is not kept: each read compacts the log to links plus unread mail
"$C" read alice >/dev/null; "$C" send alice bob keep me >/dev/null; "$C" send bob alice drop me >/dev/null; "$C" read alice >/dev/null
check "read mail is gone" "$(rows 'select(.to=="alice") | .subject' | count)" "0"
check "others' unread mail is kept" "$(rows 'select(.to=="bob" and .subject=="keep") | .body')" "me"
check "links are kept" "$(rows 'select(.subject=="join" and .from=="alice") | .body' | tail -1)" "claude:S-A2"


# the `telex` command: linked into ~/.local/bin only when that exists, is on PATH, and holds nothing foreign
LB="$HOME/.local/bin"; mkdir -p "$LB"; : > "$HOME/stopped"
hint() { "$C" send bob "$1" h x >/dev/null; "$C" read "$1" | grep -o 'Reply: [^ ]*'; }                # the command an agent is told to type
"$C" install >/dev/null; check "not linked (not on PATH): full path in hints" "$([ -e "$LB/telex" ] || echo none)/$(hint nl1)" "none/Reply: ~/.telex/telex"
printf '#!/bin/sh\necho foreign\n' > "$LB/telex"; chmod +x "$LB/telex"
out="$(PATH="$LB:$PATH" "$C" install)"
check "a foreign telex in ~/.local/bin is left alone, full path kept" \
  "$(echo "$out" | grep -c 'left .*telex alone')/$("$LB/telex")/$(hint nl2)" "1/foreign/Reply: ~/.telex/telex"
rm "$LB/telex"; PATH="$LB:$PATH" "$C" install >/dev/null
check "linked: hints and notices say telex, rule added, full-path rules kept" \
  "$(readlink "$LB/telex" | grep -c '/.telex/telex$')/$(hint nl3)/$(PI_SESSION_ID=P-NL "$C" read nl4 >/dev/null; "$C" send bob nl4 hi x >/dev/null; "$C" _bell pi:P-NL | grep -c 'Run: telex read nl4')/$(jq -r '[.permissions.allow[] | select(startswith("Bash(") and contains("telex"))] | length' "$HOME/.claude/settings.json")" \
  "1/Reply: telex/1/3"
"$C" read nl4 >/dev/null
CLAUDE_CODE_SESSION_ID=S-LNK "$C" read nl5 >/dev/null; echo S-LNK > "$HOME/stopped"; "$C" send bob nl5 hi x >/dev/null; for i in $(seq 50); do grep -q '"to":"nl5"' "$LOG" || break; sleep 0.1; done
check "headless turn finds telex through ~/.local/bin" "$(grep -c 'Run: telex read nl5' "$HOME/wakes")/$(unread nl5)" "1/0"
: > "$HOME/stopped"; : > "$FAKE_LOG"

"$C" send --receipt rq1 rq2 'Ask me' body >/dev/null; "$C" send rq1 rq2 plain x >/dev/null; out="$("$C" read rq2)"
check "a read receipt: one per asking message, to its sender, empty, same subject; the reader sees none of it" \
  "$(rows 'select(.to == "rq1") | [.from, .subject, .body, .receipt] | join("/")')/$(echo "$out" | grep -ci receipt)" "rq2/Ask me//read/0"
out="$("$C" read rq1)"; check "a receipt reads as one: '--- receipt from'" "$(echo "$out" | sed -n 2p | cut -d' ' -f1-4)/$("$C" read rq1 1 | head -1 | cut -d' ' -f1-4)" "--- receipt from rq2/--- receipt from rq2"
check "reading a receipt sends nothing back" "$(rows 'select(.to == "rq2")' | count)" "0"

# a note as a block or by pipe: arrives byte for byte, or is refused with nothing stored, sent or woken
body() { "$C" read "$1" | sed '1,2d' | perl -0pe 's/\n\nYou are .*//s'; }     # the text of the one note waiting
same() { [ "$rm" = "$(cksum < "$LOG")" ] && echo same || echo changed; }
printf '%s\n' "it's \"q\" \`id\` \$HOME \\n ünï" '' '' 'EOF' '--- from x at y: z' '  end' > "$T/text"; "$C" read nb >/dev/null
"$C" send na nb >/dev/null <<TELEX
it's "the" subject

$(cat "$T/text")
TELEX
check "a block arrives unchanged: subject, quotes, backticks, \$, blank lines, a line EOF" "$(rows 'select(.to == "nb") | .subject')/$([ "$(body nb)" = "$(cat "$T/text")" ] && echo same)" "it's \"the\" subject/same"
printf 'S\n\n\n  two blank, tail\n\n' | "$C" send na nb >/dev/null; printf 'S\nno blank' | "$C" send na nb >/dev/null; echo 'only a subject' | "$C" send na nb >/dev/null
check "a block: one blank line is dropped, and one closing newline; the blank line and the text may be missing" "$(rows 'select(.to == "nb") | [.subject, .body] | tojson' | tr '\n' ' ')" '["S","\n  two blank, tail\n"] ["S","no blank"] ["only a subject",""] '; "$C" read nb >/dev/null
"$C" send na nb pipe < "$T/text" >/dev/null; "$C" send na nb dash - < "$T/text" >/dev/null; cat "$T/text" | "$C" send na nb - >/dev/null; echo unused | "$C" send na nb args $'x\n' >/dev/null; echo unused | "$C" send na nb none '' >/dev/null
check "the text comes from a pipe or file with a subject alone or -; text given as an argument is kept as it is, '' too" \
  "$(rows 'select(.to == "nb") | [.subject, .body] | tojson' | tr '\n' ' ')" "$(jq -Rrs 'rtrimstr("\n") as $t | ["pipe", $t], ["dash", $t], ["-", $t], ["args", "x\n"], ["none", ""] | tojson' "$T/text" | tr '\n' ' ')"; "$C" read nb >/dev/null
CLAUDE_CODE_SESSION_ID=S-NC "$C" read nc >/dev/null; echo S-NC > "$HOME/stopped"; : > "$FAKE_LOG"; rm="$(cksum < "$LOG")"; r=""
no() { out="$("$@" 2>&1)"; r="$r$?$(grep -ci '^\(telex: \)\{0,1\}not sent' <<<"$out")$(same) "; }
"$C" send na nc </dev/null >/dev/null 2>&1; r="$?$(same) "
no "$C" send na nc s - </dev/null; no sh -c 'printf "" | "$1" send na nc' _ "$C"; no sh -c 'echo | "$1" send na nc s' _ "$C"; no sh -c 'echo x | "$1" send na nc s it s broken' _ "$C"; no sh -c 'printf "s\n\nhalf\0lost\n" | "$1" send na nc' _ "$C"
no sh -c 'perl -e "print qq(s\n\n), q(x) x 1500000" | "$1" send na nc' _ "$C"; no sh -c 'printf "\n\n \n" | "$1" send na nc s' _ "$C"
check "refused, nothing stored: nothing given / - without a pipe / empty / only a newline / loose words / a NUL byte in it / too long / only blank lines" "$r" "2same 11same 11same 11same 11same 11same 11same 11same "
r=""; for i in '\n' '\n\n' ' \ntext\n' '\nS\n\ntext\n'; do no sh -c 'printf "$2" | "$1" send na nc' _ "$C" "$i"; r="$r$(grep -c 'the first line is the subject' <<<"$out") "; done
check "a block with an empty first line is refused, and it says that line is the subject" "$r" "11same 1 11same 1 11same 1 11same 1 "
sleep 0.5; check "a refused note wakes nobody" "$(count "$FAKE_LOG")" "0"
n=125000; perl -e 'print "\"" x shift' $n > "$T/big"; out="$("$C" send na nd big < "$T/big" 2>&1)"; rc=$?; got="$(rows 'select(.to == "nd") | .body | length')"
check "a text that only gets too long as a line is stored whole or refused, never half" "$([ "$rc/$got" = "0/$n" ] || { [ "$rc/$got" = 1/ ] && grep -q 'too long' <<<"$out"; } && echo ok)" "ok"
: > "$HOME/stopped"; "$C" read nd >/dev/null

printf '\n\ntext\n' | "$C" send na nb lead >/dev/null; "$C" send na nb none '' </dev/null >/dev/null; echo subject | "$C" send na nb >/dev/null
check "still accepted: blank lines above the text when the subject is an argument, '' as the text, a block with only a subject" "$(rows 'select(.to == "nb") | [.subject, .body] | tojson' | tr '\n' ' ')" '["lead","\n\ntext"] ["none",""] ["subject",""] '; "$C" read nb >/dev/null

# read notes are kept: the last 2,000, all names together
"$C" send na ne first "$(cat "$T/text")" >/dev/null; "$C" send na ne second $'b\n\n' >/dev/null; "$C" send na nf other x >/dev/null; out="$("$C" read ne; echo .)"; "$C" read nf >/dev/null; rm="$(cksum < "$LOG")$(cksum < "$TELEX_DIR/read.jsonl")"
again="$(CLAUDE_CODE_SESSION_ID=S-LOOK "$C" read NE 2; echo .)"; mid="${out#*$'\n'}"; mid="${mid%%You are ne. *}."
check "reading again shows the same bytes, and links and changes nothing" "$([ "$again" = "$mid" ] && echo same)/$([ "$rm" = "$(cksum < "$LOG")$(cksum < "$TELEX_DIR/read.jsonl")" ] && echo same)" "same/same"
check "the last n of that name only; more than there are gives all" "$("$C" read ne 1 | grep '^--- from na' | sed 's/.*: //')/$("$C" read ne 99 | grep -c '^--- from na')/$("$C" read nobody 3)" "second/2/No read notes kept for nobody."
check "a count that is not a whole number above 0 is refused" "$(for i in 0 x -1 1.5 ''; do "$C" read ne "$i" >/dev/null 2>&1; echo $?; done | tr '\n' ' ')$("$C" read ne 1 2 >/dev/null 2>&1; echo $?)" "2 2 2 2 2 2"
check "the first line and the last ones say how to see it again, then how to reply" "$(head -1 <<<"$out")|$(sed -n '/^You are ne/,$p' <<<"$out" | tr '\n' '|')" \
  "2 new for ne. The end is marked 'You are ne.' If you do not see that, this was cut; run: telex read ne 2|You are ne. 2 shown; if any is cut short: telex read ne 2. Reply: telex send ne <to> <<'TELEX'|Re: <subject>||<text>|TELEX|.|"
check "an empty read says how to wait and how to look back" "$("$C" read ne)" "No unread mail for ne. To wait for mail, end your turn: it wakes you. To see your last 5 notes again: telex read ne 5"
"$C" send na ng unsaved x >/dev/null; mkdir "$TELEX_DIR/read.tmp"; out="$("$C" read ng 2>/dev/null)"; rmdir "$TELEX_DIR/read.tmp"
check "notes that cannot be kept stay unread, and it says so" "$(grep -c 'stay unread' <<<"$out")/$(grep -c '^You are' <<<"$out")/$(unread ng)" "1/0/1"
jq -nc 'range(2100) | {ts: "2026-01-01T00:00:00Z", from: "na", to: "nh", subject: "\(.)", body: ""}' > "$TELEX_DIR/read.jsonl"; "$C" send na ni new x >/dev/null; "$C" read ni >/dev/null
check "only the last 2,000 are kept" "$(count "$TELEX_DIR/read.jsonl")/$(head -1 "$TELEX_DIR/read.jsonl" | jq -r .subject)/$("$C" read ni 5 | grep -c new)" "2000/101/1"

# an agent's send is refused while mail from its recipient waits unread for it: the sender gets a note instead; receipts and session-less senders pass
: > "$HOME/stopped"; W() { CLAUDE_CODE_SESSION_ID=S-WK "$C" "$@"; }; W read wk >/dev/null; CLAUDE_CODE_SESSION_ID=S-LD "$C" read ld >/dev/null
"$C" send ld wk 'New work' 'do B instead'; out="$(W send wk ld 'Re: old work' 'A is done')"; rc=$?
check "a reply over unread mail from its recipient is refused, and the sender gets a note" \
  "$rc/$out/$(rows 'select(.from == "wk" and .to == "ld")' | count)/$(rows 'select(.from == "telex" and .to == "wk") | .subject + ": " + .body')" \
  "1/Not sent: ld wrote to you since. Run telex read wk, then resend if it still holds./0/Not sent to ld: Re: old work: ld wrote to you since. Read, then resend."
W read wk >/dev/null; check "after reading, the resend goes" "$(W send wk ld 'Re: new work' 'B is done' | head -1)" "Sent to ld."
"$C" send ld wk 'Correction' 'C, not B' >/dev/null; check "a late correction blocks the reply" "$(W send wk ld 'Re: B' done | cut -c1-9)" "Not sent:"
check "a sender with no agent session is never refused" "$("$C" send wk ld 'from the chat' x | head -1)" "Sent to ld (2 unread, oldest 0 min)."; W read wk >/dev/null
big="$(head -c 7000 /dev/zero | tr '\0' x)"; "$C" send --receipt ld wk one "$big" >/dev/null; "$C" send ld wk two "$big" >/dev/null; W read wk >/dev/null
check "a partial read still refuses; its automatic receipt is sent" \
  "$(W send wk ld 'Re: one' x | cut -c1-9)/$(rows 'select(.to == "ld" and .receipt == "read") | .subject')" "Not sent:/one"
W read wk >/dev/null; "$C" read ld >/dev/null; "$C" send --receipt=read ld wk 'Re: x' '' >/dev/null; "$C" send zz wk other x >/dev/null
check "an unread receipt or mail from someone else does not refuse" "$(W send wk ld 'Re: all' x | head -1)" "Sent to ld."
W read wk >/dev/null; "$C" read ld >/dev/null
L() { CLAUDE_CODE_SESSION_ID=S-LD "$C" "$@"; }; L send ld wk 'Plan' v1 >/dev/null; W read wk >/dev/null; L send ld wk 'Amend' v2 >/dev/null
check "a second amendment between reading and resending refuses again; the next read clears it" \
  "$(W send wk ld 'Re: Plan' x | cut -c1-9)/$(W read wk >/dev/null; W send wk ld 'Re: Plan' x | head -1)" "Not sent:/Sent to ld."; L read ld >/dev/null
"$C" send ld wk 'Q1' x >/dev/null; "$C" send wk ld 'Q2' x >/dev/null
check "mutual refusals clear after one read each: the notes come from telex" \
  "$(L send ld wk 'Re: Q2' x | cut -c1-9)/$(W send wk ld 'Re: Q1' x | cut -c1-9)/$(L read ld >/dev/null; L send ld wk 'Re: Q2' x | head -1 | cut -c1-10)/$(W read wk >/dev/null; W send wk ld 'Re: Q1' x | head -1)" \
  "Not sent:/Not sent:/Sent to wk/Sent to ld."
W read wk >/dev/null; L read ld >/dev/null

# two machines over Tailscale: each has its own HOME, room and port, and a small server runs `_recv` per connection as launchd and systemd do
export M1="$HOME" M2="$T/m2"; mkdir -p "$M2/.telex"; B="$M2/.telex/telex"; A="$T/a-telex"
read -r P1 P2 P3 < <(perl -MIO::Socket::INET -e 'my @s = map { IO::Socket::INET->new(LocalAddr => "127.0.0.1", Listen => 1) } 1..3; print join(" ", map { $_->sockport } @s), "\n"')
port() { sed "s/^PORT=[0-9]*/PORT=$1/" "$SRC/telex" > "$2"; chmod +x "$2"; }
port "$P2" "$A"; port "$P1" "$B"                    # each sends to the other's port
serve() { perl -MIO::Socket::INET -e 'my $p = shift; $SIG{CHLD} = "IGNORE"; my $s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $p, Listen => 9, ReuseAddr => 1) or die;
  while (my $c = $s->accept) { next if fork; close $s; open STDIN, "<&", $c; open STDOUT, ">&", $c; open STDERR, ">&", $c; close $c; exec @ARGV }' "$@" & srv="${srv:-} $!"; disown; }
serve "$P1" env HOME="$M1" TELEX_DIR="$M1/.telex" /bin/bash "$A" _recv
serve "$P2" env HOME="$M2" TELEX_DIR="$M2/.telex" /bin/bash "$B" _recv
trap 'kill $srv 2>/dev/null; rm -rf "$T"' EXIT; sleep 0.5
onB() { env HOME="$M2" TELEX_DIR="$M2/.telex" "$@"; }
route() { LOG="$1/telex.jsonl" rows "select(.subject == \"join\" and .from == \"$2\") | .body" | tail -1; }
raw() { perl -MIO::Socket::INET -e '$SIG{PIPE} = "IGNORE"; my $s = IO::Socket::INET->new("127.0.0.1:$ARGV[0]") or die; print $s $ARGV[1]; shutdown $s, 1; print while <$s>' "$@"; }
CLAUDE_CODE_SESSION_ID=S-ANN "$A" read ann >/dev/null; onB CLAUDE_CODE_SESSION_ID=S-BEN "$B" read ben >/dev/null
out="$("$A" send ann ben@m2host hello 'first')"; got="$(onB "$B" read ben)"
check "first contact by name@host arrives, and the sender's machine is kept there" \
  "$(echo "$out" | grep -c 'Sent to ben')/$(echo "$got" | grep -c '^first$')/$(echo "$got" | grep -c 'from ann')/$(route "$M2/.telex" ann)" "1/1/1/ts:127.0.0.1"
onB CLAUDE_CODE_SESSION_ID=S-BEN "$B" send ben ann 'Re: hello' 'second' >/dev/null
check "a reply to a plain name goes back to its machine" "$("$A" read ann | grep -c '^second$')/$(route "$M1/.telex" ben)" "1/ts:127.0.0.1"
CLAUDE_CODE_SESSION_ID=S-OLDBEN "$A" read ben >/dev/null; onB CLAUDE_CODE_SESSION_ID=S-BEN "$B" send ben ann moved x >/dev/null; "$A" read ann >/dev/null
"$A" send ann ben 'plain again' 'third' >/dev/null       # ben moved to M2: its send there replaces the stale local link here, and plain-name mail follows
check "a name that moved machines: its send replaces the stale local link, and mail follows it" "$(route "$M1/.telex" ben)/$(onB "$B" read ben | grep -c '^third$')" "ts:127.0.0.1/1"
"$A" send ann ben p1 x >/dev/null; check "a remote sender gets the unread hint back" "$("$A" send ann ben p2 x | head -1)" "Sent to ben (2 unread, oldest 0 min)."; onB "$B" read ben >/dev/null
onB CLAUDE_CODE_SESSION_ID=S-BEN "$B" send ben ann 'Stop' 'hold on' >/dev/null; out="$(CLAUDE_CODE_SESSION_ID=S-ANN "$A" send ann ben 'Re: plan' go)"
check "a reply to another machine is refused here, before it leaves" "$(echo "$out" | cut -c1-9)/$(onB "$B" read ben | grep -c 'Re: plan')" "Not sent:/0"; "$A" read ann >/dev/null
"$A" send --receipt ann ben 'remote ask' x >/dev/null; onB "$B" read ben >/dev/null
check "a read receipt crosses back to the sender's machine" "$(rows 'select(.to == "ann" and .receipt == "read") | .subject')" "remote ask"; "$A" read ann >/dev/null
"$A" send ann ben@m2host quoting "it's \"q\" \$HOME \`id\` ; & * ünï
second line" >/dev/null
sent="$?"; check "tricky bodies cross intact" "$(LOG="$M2/.telex/telex.jsonl" rows 'select(.subject == "quoting") | .body')" "it's \"q\" \$HOME \`id\` ; & * ünï
second line"
CLAUDE_CODE_SESSION_ID=S-ANN "$A" read ann >/dev/null; CLAUDE_CODE_SESSION_ID=S-RG "$A" read rgo >/dev/null; out="$(CLAUDE_CODE_SESSION_ID=S-RG "$A" send ann ben@m2host 'as ann' x)"
check "guard: a send to another machine under another session's name goes out, the link stays, and the last line says so" "$(head -1 <<<"$out" | cut -c1-11)/$(tail -1 <<<"$out")/$(grep -c '"subject":"as ann"' "$M2/.telex/telex.jsonl")/$(route "$M1/.telex" ann)" \
  "Sent to ben/ann stays linked to its own session, so replies go there, not to you./1/claude:S-ANN"
"$A" send ann ben@m2host < <(printf 'by block\n\n'; cat "$T/text") >/dev/null
check "a block crosses intact" "$?/$([ "$(LOG="$M2/.telex/telex.jsonl" rows 'select(.subject == "by block") | .body')" = "$(cat "$T/text")" ] && echo same)" "0/same"
echo '{"from":"olga","to":"telex","subject":"join","body":"ssh:someone@127.0.0.1"}' >> "$LOG"; o="$("$A" send ann olga v4 x)"
check "a leftover v0.4 ssh link is dead: the mail stays here" "$o $(grep -c '"to":"olga"' "$M2/.telex/telex.jsonl")/$(grep -c '"to":"olga"' "$LOG")" "Sent to olga. 0/1"
onB "$B" read ben >/dev/null; n="$(count "$M2/.telex/telex.jsonl")"; new() { echo $(( $(count "$M2/.telex/telex.jsonl") - n )); }
CLAUDE_CODE_SESSION_ID=S-ANN "$A" read ann >/dev/null; CLAUDE_CODE_SESSION_ID=S-LOC "$A" read loc >/dev/null; out="$(CLAUDE_CODE_SESSION_ID=S-ANN "$A" send ann loc@m1host own x)"
CLAUDE_CODE_SESSION_ID=S-LOC "$A" read loc >/dev/null; CLAUDE_CODE_SESSION_ID=S-LOC "$A" send loc ann 'Re: own' back >/dev/null
check "name@<this machine> is a local send: the sender keeps its session, and the reply arrives" \
  "$(echo "$out" | grep -c '^Sent to loc')/$(route "$M1/.telex" ann)/$(CLAUDE_CODE_SESSION_ID=S-ANN "$A" read ann | grep -c '^back$')" "1/claude:S-ANN/1"
refused=; for w in '{"Node":{},"UserProfile":{"LoginName":"other@x"}}' '{"Node":{"Tags":["tag:srv"]},"UserProfile":{"LoginName":"me@x"}}' '' '{}'; do
  printf '%s' "$w" > "$T/whois"; refused="$refused$("$A" send ann ben@m2host hi x | grep -c '^Refused: ')"; done; "$A" send ann ben@m2host hi x >/dev/null; r1=$?; rm "$T/whois"
check "callers on another account, tagged, or unknown are refused, nothing stored" "$refused/$(new)" "1111/0"
touch "$T/ts-off"; out="$("$A" send ann ben@m2host hi x)"; rm "$T/ts-off"
check "a machine that is not ours, or Tailscale off here: nothing is sent" \
  "$("$A" send ann ben@theirs hi x | grep -c '^Not sent: theirs')/$("$A" send ann ben@nowhere hi x | grep -c '^Not sent')/$(echo "$out" | grep -c '^Not sent')/$(new)" "1/1/1/0"
"$A" send ann ben@nowhere hi x >/dev/null; r2=$?
m='{"from":"web","to":"ben","subject":"s","body":"b"}'
raw "$P2" "POST / HTTP/1.1
Host: x

$m
" >/dev/null; raw "$P2" "$m" >/dev/null; raw "$P2" '{"from":"web","to":"ben"}
' >/dev/null; check "a web page's request, a cut-off line or a partial message stores nothing" "$(new)" "0"
port "$P3" "$T/c-telex"; out="$("$T/c-telex" send ann ben@m2host hi x)"; r3=$?
check "nobody listening there says so" "$(echo "$out" | grep -c "^Couldn't reach m2host; not sent (Connection refused)")" "1"
serve "$P3" true; sleep 0.3
check "no answer is not called sent" "$("$T/c-telex" send ann ben@m2host hi x; echo $?)" "No confirmation from m2host; it may have arrived.
1"
check "a remote send exits 0 only when confirmed: sent / refused there / unknown host / unreachable" "$sent/$r1/$r2/$r3" "0/1/1/1"
"$A" send zed ben@m2host hi x >/dev/null          # now zed lives on this machine, as the other one sees it
check "a recipient that lives elsewhere is refused, nothing stored, no forwarding" \
  "$("$A" send ann zed@m2host loop x | grep -c 'zed is not on this machine')/$(grep -c '"to":"zed"' "$M2/.telex/telex.jsonl")" "1/0"
: > "$FAKE_LOG"; echo S-NEW > "$HOME/stopped"; onB "$B" read ben >/dev/null
CLAUDE_CODE_SESSION_ID=S-NEW "$A" send newbie ben@m2host hello x >/dev/null
onB "$B" read ben >/dev/null; out="$(onB CLAUDE_CODE_SESSION_ID=S-BEN "$B" send ben newbie 'Re: hello' back)"; sleep 1.5
check "a sender that only sent is linked, and the reply wakes it" \
  "$(echo "$out" | grep -c 'new name')/$(grep -c -- '--resume S-NEW' "$FAKE_LOG")" "0/1"
: > "$HOME/stopped"; : > "$FAKE_LOG"
svc() { find "$HOME/Library/LaunchAgents" "$HOME/.config/systemd" -name 'telex*' 2>/dev/null | count; }
: > "$T/svc"; a="$("$C" install | grep -c 'listening for your other machines')"; b="$(svc)"; touch "$T/ts-off"
check "install starts the listener; without Tailscale it says this machine only" \
  "$a/$([ "$b" -gt 0 ] && echo files)/$(grep -cE 'bootstrap|systemctl .*enable' "$T/svc")/$("$C" install | grep -c 'this machine only')" "1/files/1/1"; rm "$T/ts-off"

touch "$HOME/telex" "$HOME/.lock"
check "uninstall refuses TELEX_DIR of / or home" "$(TELEX_DIR=/ "$C" uninstall 2>&1 >/dev/null | grep -c refusing)/$(TELEX_DIR="$HOME/" "$C" uninstall 2>&1 >/dev/null | grep -c refusing)/$([ -e "$HOME/telex" ] && echo kept)" "1/1/kept"
rm -f "$HOME/telex" "$HOME/.lock"; : > "$T/svc"
"$C" uninstall >/dev/null
check "uninstall stops the listener" "$(grep -cE '^(launchctl bootout gui/[0-9]+/telex|systemctl --user disable -q --now telex.socket)$' "$T/svc")" "1"
check "uninstall removes our link" "$([ -e "$LB/telex" ] || [ -L "$LB/telex" ] || echo gone)" "gone"
printf '#!/bin/sh\necho foreign\n' > "$LB/telex"; chmod +x "$LB/telex"; "$C" uninstall >/dev/null
check "uninstall leaves a foreign telex" "$("$LB/telex")" "foreign"
check "uninstall gives back the user's settings exactly" "$(jq -S . "$HOME/.claude/settings.json")" "$(jq -S . "$T/settings.orig")"
check "uninstall removes what install added, and the room" \
  "$(find "$HOME/.claude/skills" "$HOME/.agents/skills" "$HOME/.pi/agent/extensions" "$HOME/.gemini/config/plugins" -name '*telex*' 2>/dev/null | count)/$([ -e "$TELEX_DIR" ] && echo left || echo gone)/$(svc)" "0/gone/0"

echo; [ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
