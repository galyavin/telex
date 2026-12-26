// telex for Pi: when this session's telex name has unread mail, send it the notice: at once if idle, else after its current step.
// `telex install` copies this file into ~/.pi/agent/extensions/. See README.md.
import { execFile } from "node:child_process";
import { statSync } from "node:fs";
import { homedir } from "node:os";

const dir = process.env.TELEX_DIR || `${homedir()}/.telex`;
const size = () => { try { return statSync(`${dir}/telex.jsonl`).size; } catch { return -1; } };   // by path: reads replace the file

export default function (pi: any) {
  let timer: ReturnType<typeof setInterval> | undefined, busy = -1, told = "";   // busy: room size at the last mid-turn check; told: the note this turn was told about
  pi.on("agent_settled", () => { busy = -1; told = ""; });   // the turn is over, retries too: the next one is told again
  pi.on("session_start", (_event: any, ctx: any) => {         // Pi rebuilds extensions on /new, /resume and fork
    if (!ctx.hasUI) return;                                   // print and JSON runs are left alone
    const session = `pi:${ctx.sessionManager.getSessionId()}`;
    let seen = -1, asking = false, held = false, rung = ""; // seen: room size last handled when idle; held: we acted on this Interrupt; rung: key of the mail last rung when idle
    timer = setInterval(() => {
      try {
        const now = size(), idle = ctx.isIdle();
        if (!asking && now !== (idle ? seen : busy)) {        // only when the room changed: an aborted turn does not re-ring
          asking = true; if (!idle) busy = now;
          execFile(`${dir}/telex`, ["_bell", session], (_err, out) => {
            asking = false;
            const [notice = "", key, note] = out.trim().split("\n"), hard = notice.startsWith("Interrupt");   // key: changes when new mail arrives; note: the oldest unread one, another once it is read
            if (!hard) held = false;                          // else a room change before the read would abort the read turn too
            try {
              if (!notice) seen = now;
              else if (ctx.isIdle()) {                        // mail a turn was told about but left unread rings once here; a turn that fails is not rung again
                if (key !== rung) { pi.sendUserMessage(notice); rung = key; told = note; held = hard; }
                seen = now;                                   // only once it is handled: a failed send retries next tick
              } else if (hard) { if (!held) { held = true; ctx.abort(); } }   // like Esc; seen stays, so the next idle tick rings
              else if (note !== told) { pi.sendUserMessage(notice, { deliverAs: "steer" }); told = note; }   // one notice until that note is read
            } catch {}
          });
        }
      } catch {}
    }, 1000);
    timer.unref?.();                                          // never keeps Pi running
  });
  pi.on("session_shutdown", () => clearInterval(timer));
}
