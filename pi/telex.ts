// telex for Pi: when this session's telex name has unread mail, send it the notice: at once if idle, else after its current step.
// `telex install` copies this file into ~/.pi/agent/extensions/. See README.md.
import { execFile } from "node:child_process";
import { statSync } from "node:fs";
import { homedir } from "node:os";

const dir = process.env.TELEX_DIR || `${homedir()}/.telex`;
const size = () => { try { return statSync(`${dir}/telex.jsonl`).size; } catch { return -1; } };   // by path: reads replace the file

export default function (pi: any) {
  let timer: ReturnType<typeof setInterval> | undefined, seen = -1, told = "";   // seen: room size at the last look; told: the note this turn was told about
  pi.on("agent_settled", () => { seen = -1; told = ""; });   // the turn is over, retries too: look again, and the next turn is told again
  pi.on("agent_start", () => { seen = -1; });                 // a new turn is told of mail that a failed one left unread
  pi.on("session_start", (_event: any, ctx: any) => {         // Pi rebuilds extensions on /new, /resume and fork
    if (!ctx.hasUI) return;                                   // print and JSON runs are left alone
    const session = `pi:${ctx.sessionManager.getSessionId()}`;
    let asking = false, cut = "", rung = "";                  // cut: the last INTERRUPT acted on; rung: key of the mail last rung when idle
    timer = setInterval(() => {
      try {
        const now = size();
        if (!asking && now !== seen) {                        // only when the room changed, or a turn began or ended
          asking = true; seen = now;
          execFile(`${dir}/telex`, ["_bell", session], (_err, out) => {
            asking = false;
            const [notice = "", key, note] = out.trim().split("\n"), hard = notice.startsWith("Interrupt");   // key: changes when new mail arrives; note: the oldest unread one, another once it is read
            try {
              if (!notice) return;
              if (ctx.isIdle()) {                             // mail a turn was told about but left unread rings once here; a turn that fails is not rung again
                if (key !== rung) { pi.sendUserMessage(notice); rung = key; told = cut = note; }
              } else if (hard && note !== cut) { cut = told = note; ctx.abort(); }   // like Esc, once: it rings when idle, and the turn that reads it goes on
              else if (note !== told) { pi.sendUserMessage(notice, { deliverAs: "steer" }); told = note; }   // one notice until that note is read
            } catch {}                                        // only an extension that Pi has replaced throws here
          });
        }
      } catch {}
    }, 1000);
    timer.unref?.();                                          // never keeps Pi running
  });
  pi.on("session_shutdown", () => clearInterval(timer));
}
