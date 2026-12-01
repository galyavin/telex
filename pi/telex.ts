// telex for Pi: when this session is idle and its telex name has unread mail, send it the notice.
// `telex install` copies this file into ~/.pi/agent/extensions/. See README.md.
import { execFile } from "node:child_process";
import { statSync } from "node:fs";
import { homedir } from "node:os";

const dir = process.env.TELEX_DIR || `${homedir()}/.telex`;
const size = () => { try { return statSync(`${dir}/telex.jsonl`).size; } catch { return -1; } };   // by path: reads replace the file

export default function (pi: any) {
  let timer: ReturnType<typeof setInterval> | undefined;
  pi.on("session_start", (_event: any, ctx: any) => {         // Pi rebuilds extensions on /new, /resume and fork
    if (!ctx.hasUI) return;                                   // print and JSON runs are left alone
    const session = `pi:${ctx.sessionManager.getSessionId()}`;
    let seen = -1, busy = -1, asking = false, held = false, rung = ""; // busy: room size at the last mid-turn check; held: we acted on this Interrupt; rung: key of the mail last rung
    timer = setInterval(() => {
      try {
        const now = size(), idle = ctx.isIdle();
        if (!asking && now !== (idle ? seen : busy)) {        // only when the room changed: an aborted turn does not re-ring
          asking = true; if (!idle) busy = now;
          execFile(`${dir}/telex`, ["_bell", session], (_err, out) => {
            asking = false;
            const [notice = "", key] = out.trim().split("\n"), hard = notice.startsWith("Interrupt");   // key: changes only when new mail arrives
            if (!hard) held = false;                          // else a room change before the read would abort the read turn too
            try {                                             // mark the room seen only once it is handled:
              if (!notice || key === rung) seen = now;        // nothing new: a turn that ended unread (a failed turn) is not rung again
              else if (ctx.isIdle()) { pi.sendUserMessage(notice); seen = now; rung = key; held = hard; }   // busy or a failed send retries next tick
              else if (notice.startsWith("Urgent")) { pi.sendUserMessage(notice, { deliverAs: "steer" }); seen = now; rung = key; }   // after this step, not again at turn end
              else if (hard && !held) { held = true; ctx.abort(); }   // like Esc; seen stays, so the next idle tick rings
            } catch {}
          });
        }
      } catch {}
    }, 1000);
    timer.unref?.();                                          // never keeps Pi running
  });
  pi.on("session_shutdown", () => clearInterval(timer));
}
