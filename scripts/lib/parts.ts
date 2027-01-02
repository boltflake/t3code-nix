// Branch CI and the update runs' test and final jobs run the default suite
// and NixOS stable in parts, each on a runner of its own, so they wait for
// the slowest part instead of the whole. Which part a check belongs to is
// decided here, once, for test.ts and stable.ts; given no part (the update
// runs' narrowing), they run everything.
//
// - The default suite (test.ts) in three: `desktop` (the T3 Code desktop
//   apps, `t3code*`, their desktop smokes, `module-eval`, the costliest
//   evaluation, and the Home Manager checks, `hm-*`, which evaluate
//   configurations too and build profiles with the desktop app), `rest1` and
//   `rest2` (which also runs the evaluations without flakes, lazily and of
//   NixOS stable, which build nothing); every other check goes to rest1 or
//   rest2 by a hash of its name, so adding a check moves no other.
// - NixOS stable (stable.ts) in two: `a` (the checks the runner smoke needs,
//   the desktop app, and the smoke itself; in branch CI also the check that
//   moving the snapshot leaves the default checks alone and that stable and
//   stable-next agree) and `b` (every other check), with the stable and
//   stable-next groups in jobs of their own (in branch CI, stable-next runs
//   only when the snapshot is behind).
import { createHash } from "node:crypto";

export const TEST_PARTS = ["desktop", "rest1", "rest2"] as const;
export type TestPart = (typeof TEST_PARTS)[number];
export const STABLE_PARTS = ["a", "b"] as const;
export type StablePart = (typeof STABLE_PARTS)[number];

/** 0 or 1, the same for a name every time. */
const half = (name: string) => createHash("sha256").update(name).digest()[0] % 2;

export function testPart(name: string): TestPart {
  if (name.startsWith("t3code")) return "desktop";
  // The costliest evaluation (NixOS configurations): each part evaluates
  // only its own checks, and desktop's are otherwise few (its time goes on
  // the smokes, which evaluate nothing).
  if (name === "module-eval" || name.startsWith("hm-")) return "desktop";
  return half(name) === 0 ? "rest1" : "rest2";
}

export function stablePart(name: string): StablePart {
  return /t3code/.test(name) ? "a" : "b";
}

/** The test/final matrix legs needed for a tree: always TEST_PARTS, plus
 * STABLE_PARTS when the stable group must run (`nixpkgs-stable` input or an
 * open `stable-broken` issue), and `<part>-next` when the NixOS-stable
 * snapshot is behind the tree's pins. */
export function testLegs({ stable, stableNext }: { stable: boolean; stableNext: boolean }): string[] {
  return [
    ...TEST_PARTS,
    ...(stable ? STABLE_PARTS : []),
    ...(stableNext ? STABLE_PARTS.map((p) => `${p}-next`) : []),
  ];
}

/** The part given on the command line (`--part=NAME`), checked against the
 * script's parts; undefined when none is given (the whole suite). */
export function partArg<P extends string>(argv: string[], parts: readonly P[]): P | undefined {
  const args = argv.filter((a) => a === "--part" || a.startsWith("--part="));
  if (args.length === 0) return undefined;
  if (args.length > 1) throw new Error("--part given more than once");
  const part = args[0].slice("--part=".length) as P;
  if (!parts.includes(part)) throw new Error(`--part must be one of ${parts.join(", ")}, not ${JSON.stringify(part)}`);
  return part;
}
