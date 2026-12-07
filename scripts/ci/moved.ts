// Check whether the ref this run is testing has moved past its base commit
// (narrow-plan and reconcile).
//
//   node moved.ts BASE              prints moved=true|false
//   node moved.ts BASE OBS_FILE     also re-dispatches update.yml when moved
//                                   and writes {observations, dryRun} to OBS_FILE
//
// When a human merges a fix while a failing update run is in flight, the run
// skips narrowing on the old commit, drops its stale base verdicts, and starts
// a retry on the new head (up to MAX_ATTEMPTS in a row, shared with publish.ts).
//
// Environment: GH_TOKEN, GITHUB_REF, GITHUB_REF_NAME, ATTEMPT, DRY_RUN.
import { writeJson } from "../lib/util.ts";
import { obs, type Observation } from "../update.ts";
import { client, type Client } from "./gh.ts";

export const MAX_ATTEMPTS = 3;

const refOf = (env: NodeJS.ProcessEnv) => env.GITHUB_REF || "refs/heads/main";
const branchOf = (env: NodeJS.ProcessEnv) =>
  env.GITHUB_REF_NAME || (env.GITHUB_REF?.startsWith("refs/heads/") ? env.GITHUB_REF.slice("refs/heads/".length) : "main");

/** Whether the run's target ref now points past `base`. A transient API error
 * or missing ref warns and returns false so the run continues normally. */
export async function hasMoved(base: string, gh: Pick<Client, "refs">, env: NodeJS.ProcessEnv = process.env,
  warn = console.warn): Promise<boolean> {
  const ref = refOf(env);
  try {
    const refs = await gh.refs(ref.replace(/^refs\//, ""));
    const head = refs[ref];
    if (!head) {
      warn(`::warning::moved: couldn't find ${ref}; continuing`);
      return false;
    }
    return head !== base;
  } catch (e: any) {
    warn(`::warning::moved: couldn't check ${ref}: ${e?.message ?? e}; continuing`);
    return false;
  }
}

/** Re-dispatch update.yml after main moved during a run (up to MAX_ATTEMPTS
 * runs in a row). Shared by publish.ts and reconcile's moved check. */
export async function restart(gh: Pick<Client, "dispatch">, env: NodeJS.ProcessEnv = process.env): Promise<Observation> {
  const attempt = Number(env.ATTEMPT || 0);
  if (attempt + 1 >= MAX_ATTEMPTS) {
    return obs("update-failed", null, null, `main kept moving during ${MAX_ATTEMPTS} runs in a row; giving up until the next trigger`);
  }
  const inputs: Record<string, string> = { attempt: String(attempt + 1) };
  if (env.DRY_RUN === "true") inputs.dry_run = "true";
  await gh.dispatch("update.yml", branchOf(env), inputs);
  return obs("redispatched", null, null, `main moved during the run; attempt ${attempt + 1}`);
}

export async function checkMoved(base: string, gh: Pick<Client, "refs" | "dispatch">, env: NodeJS.ProcessEnv = process.env,
  dispatch = false, warn = console.warn, onMoved?: (moved: boolean) => void): Promise<{ moved: boolean; observations: Observation[] }> {
  const moved = await hasMoved(base, gh, env, warn);
  onMoved?.(moved);
  if (!moved || !dispatch) return { moved, observations: [] };
  return { moved, observations: [await restart(gh, env)] };
}

if (import.meta.main) {
  const [base, obsFile] = process.argv.slice(2);
  if (!base) {
    console.error("usage: moved.ts BASE [OBS_FILE]");
    process.exit(2);
  }
  const gh = client();
  const { observations } = await checkMoved(base, gh, process.env, Boolean(obsFile), console.warn, (m) => console.log(`moved=${m}`));
  if (obsFile) writeJson(obsFile, { observations, dryRun: gh.actions ?? null });
}
