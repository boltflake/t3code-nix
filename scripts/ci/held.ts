// Write the versions held by open issues, for the updater (the resolve job).
//
//   node held.ts OUT_JSON
//
// Reads the repository's t3code-nix issues and writes [{package, version}]
// for every open hold (see HOLD_KINDS in issues.ts). Needs GH_TOKEN with
// issues: read.
import { writeJson } from "../lib/util.ts";
import { GitHub } from "./gh.ts";
import { heldVersions } from "./issues.ts";

/** Write the open holds to `out`; returns what it found. */
export async function writeHeld(out: string, gh: Pick<GitHub, "issues">) {
  const held = heldVersions(await gh.issues());
  writeJson(out, held);
  return { held };
}

if (import.meta.main) {
  const [out] = process.argv.slice(2);
  if (!out) {
    console.error("usage: held.ts OUT_JSON");
    process.exit(2);
  }
  const { held } = await writeHeld(out, new GitHub());
  console.log(`${held.length} held version(s)${held.length ? ": " + held.map((h) => `${h.package} ${h.version}`).join(", ") : ""}`);
}
