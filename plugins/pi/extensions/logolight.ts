/**
 * LogoLight for pi: the Apple logo of the MacBook shows what pi is doing, so you can tell from across
 * the room, and with the lid closed too. Needs the LogoLight app (https://github.com/Ark0N/LogoLight).
 *
 *   agent_start, turn_start      working   nothing blinks; the Mac is kept awake behind a closed lid
 *   ui_prompt_start              waiting   two flashes, until you answer (5 minutes at most)
 *   agent_settled                done      three flashes, for 20 seconds
 *   ui_prompt_end, while idle    gone      nothing more to show for the session
 *   session_shutdown             gone      the session is over, and is forgotten at once
 *
 * The interface is LogoLight's command line, the same for every agent (plugins/README.md in the
 * LogoLight repository):
 *
 *   LogoLight --signal working|waiting|done|gone --agent pi --session <session id>
 */
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

type Signal = "working" | "waiting" | "done" | "gone";

/** Where LogoLight is: `LOGOLIGHT_APP` if it's set (the .app bundle), else /Applications, else ~/Applications. */
function findLogoLight(): string | undefined {
    const locations = process.env.LOGOLIGHT_APP
        ? [process.env.LOGOLIGHT_APP]
        : ["/Applications/LogoLight.app", join(homedir(), "Applications", "LogoLight.app")];
    return locations.find((app) => existsSync(join(app, "Contents", "MacOS", "LogoLight")));
}

/**
 * Sends a signal, and is done when LogoLight has had it (in about 10 ms). It doesn't matter here
 * whether LogoLight is running or listening.
 */
function send(pi: ExtensionAPI, signal: Signal, session: string): Promise<unknown> {
    const app = findLogoLight();
    if (!app) return Promise.resolve();
    const args = ["--signal", signal, "--agent", "pi", "--session", session];
    return pi.exec(join(app, "Contents", "MacOS", "LogoLight"), args, { timeout: 2000 }).catch(() => {});
}

export default function logolight(pi: ExtensionAPI): void {
    /** The session that said something last. At `session_shutdown` the context may be the next one's. */
    let session: string | undefined;
    /** An extension's prompt is open: a turn that starts meanwhile mustn't say the agent is working. */
    let prompting = false;
    /**
     * Signals go out one at a time, each once the one before has returned. Two that pi fires moments
     * apart, started together, can arrive in the other order: a `working` after a `done` would end
     * its blinking. pi doesn't wait for any of this.
     */
    let queue: Promise<unknown> = Promise.resolve();

    const tell = (signal: Signal, ctx: ExtensionContext): void => {
        session = ctx.sessionManager.getSessionId();
        queue = queue.then(() => send(pi, signal, session)).catch(() => {});
    };

    pi.on("agent_start", (_event, ctx) => tell("working", ctx));
    // A long run says so at every turn: the Mac is kept awake from the latest turn, not from the start.
    pi.on("turn_start", (_event, ctx) => {
        if (!prompting) tell("working", ctx);
    });
    pi.on("ui_prompt_start", (_event, ctx) => {
        prompting = true;
        tell("waiting", ctx);
    });
    pi.on("ui_prompt_end", (_event, ctx) => {
        prompting = false;
        // A prompt in the middle of a run is followed by more work. One while idle, e.g. of a
        // command, by nothing: the session has nothing more to show.
        tell(ctx.isIdle() ? "gone" : "working", ctx);
    });
    pi.on("agent_settled", (_event, ctx) => tell("done", ctx));
    // After a reload in the middle of a run, which `session_shutdown` said was gone.
    pi.on("session_start", (_event, ctx) => {
        if (!ctx.isIdle()) tell("working", ctx);
    });
    pi.on("session_shutdown", () => {
        if (session) queue = queue.then(() => send(pi, "gone", session)).catch(() => {});
    });
}
