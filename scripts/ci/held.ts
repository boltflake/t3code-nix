// Write the versions held by open issues, for the updater (the resolve job).
//
//   node held.ts OUT_JSON [GITHUB_OUTPUT]
//
// Reads the repository's t3code-nix issues, writes [{package, version}]
// for every open hold (see HOLD_KINDS in issues.ts), and when GITHUB_OUTPUT
// is given appends the open-issue flags `stable-broken` and `cache-retry`.
// Needs GH_TOKEN with issues: read.
import { appendFileSync } from "node:fs";
import { writeJson } from "../lib/util.ts";
import { GitHub } from "./gh.ts";
import { heldVersions, openFlags } from "./issues.ts";

/** Write the open holds to `out`; returns what it found plus open-issue flags. */
export async function writeHeld(out: string, gh: Pick<GitHub, "issues">) {
  const list = await gh.issues();
  const held = heldVersions(list);
  const { stableBroken, cacheRetry } = openFlags(list);
  writeJson(out, held);
  return { held, stableBroken, cacheRetry };
}

if (import.meta.main) {
  const [out, outputs] = process.argv.slice(2);
  if (!out) {
    console.error("usage: held.ts OUT_JSON [GITHUB_OUTPUT]");
    process.exit(2);
  }
  const { held, stableBroken, cacheRetry } = await writeHeld(out, new GitHub());
  if (outputs) {
    appendFileSync(outputs, `stable-broken=${stableBroken}\ncache-retry=${cacheRetry}\n`);
  }
  console.log(`${held.length} held version(s)${held.length ? ": " + held.map((h) => `${h.package} ${h.version}`).join(", ") : ""}`);
}
