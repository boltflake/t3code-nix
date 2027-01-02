// Push the allowlisted free packages to Cachix after checking each matches
// what the tests built (the cache job).
//
//   node cache.ts MANIFEST_JSON SYSTEM
//   node cache.ts needed NAMES [--electron=CHANNELS] [--retry]
//
// Runs in a checkout of the published tree, with Cachix configured. For
// every package in ci/cache-allowlist.json it builds the package (vendor
// code runs only inside the Nix build sandbox, in install checks) and
// compares the store path and narHash (including any split `electronRuntime`)
// with the test job's manifest. One `nix eval` gives every package's details,
// its .drv included, and the build uses the .drv paths, so the flake is evaluated once. Every input is
// pinned and fixed-output, so they should be identical; if one isn't,
// nothing is pushed and `nondeterministic` is observed. Otherwise the paths
// are pushed (`cachix push`) and `cache-ok` is observed. With DRY_RUN=true,
// what would be pushed is recorded instead.
//
// Before pushing it also checks the licenses: every allowlisted package must
// be free (meta.license), and the closure being pushed must not contain any
// unfree package (pkgs/unfree.nix) or its source download. Either failing
// pushes nothing and observes `update-failed`.
//
// The tests built these same .drvs, so a build that fails here is almost
// always a download that did: it's tried BUILD_TRIES times. If it still fails
// the job fails, and update.yml's issues job reports this system's
// `update-failed`, which stays open until its next `cache-ok`.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { parseChannels } from "../lib/electron-fallback.ts";
import { sleepSync } from "../lib/proc.ts";
import { narHashes, readJson, ROOT, run } from "../lib/util.ts";
import { obs, type Observation } from "../update.ts";

/** Input names (pin names in versions/ or "nixpkgs") that can change any
 * package in `allowlist` (ci/cache-allowlist.json), including a desktop app's
 * split `electronRuntime` and `-unwrapped` twins. */
export function cacheInputs(allowlist: readonly string[]): Set<string> {
  return new Set(["nixpkgs", ...allowlist.map((p) => p.replace(/-unwrapped(?=-|$)/, ""))]);
}

/** Whether the cache job needs to run for a publish of `names` (with Electron
 * fallback `electron`): when `retry` is true (an open per-system cache issue
 * waits to close) or any published input / newly activated fallback channel
 * affects a package in `allowlist`. */
export function cacheNeeded(names: readonly string[], electron: readonly string[], allowlist: readonly string[], retry = false): boolean {
  if (retry) return true;
  const inputs = cacheInputs(allowlist);
  return [...names, ...electron].some((n) => inputs.has(n));
}

/** The names in pkgs/unfree.nix (a plain list of strings), read without
 * another nix call. */
export function unfreeNames(text: string): string[] {
  const names = [...text.replace(/#.*$/gm, "").matchAll(/"([A-Za-z0-9._+-]+)"/g)].map((m) => m[1]);
  if (names.length === 0) throw new Error("pkgs/unfree.nix lists no packages");
  return names;
}

/** Builds tried in all, and the wait before the second (then twice it). What
 * one try built or downloaded is kept for the next. */
export const BUILD_TRIES = 3;
export const BUILD_WAIT_MS = 15_000;

export type Runner = (cmd: string, args: string[]) => string;

interface Info { free: boolean; out: string; drv: string; srcs: string[]; runtime?: string | null }

/** One evaluation for every package involved: is it free, its output, its
 * split Electron runtime (if any), and its downloads. Evaluating unfree
 * packages is fine (nothing is built). */
const apply = (names: string[]) => `ps: builtins.mapAttrs (_: p: let
  l = p.meta.license or [ ]; ls = if builtins.isList l then l else [ l ];
  r = p.electronRuntime or null;
in {
  free = ls != [ ] && builtins.all (x: x.free or false) ls;
  out = p.outPath;
  drv = p.drvPath;
  runtime = if builtins.isAttrs r && r ? outPath then r.outPath else null;
  srcs = (if p ? src then [ p.src.outPath ] else [ ]) ++ map (s: s.outPath) (p.srcs or [ ]);
}) (builtins.intersectAttrs (builtins.listToAttrs (map (name: { inherit name; value = null; }) ${JSON.stringify(names).replaceAll(",", " ")})) ps)`;

/** What the cache job would push, and what it observed. */
export function plan(manifest: Record<string, { path: string; narHash: string }>, allowlist: string[], unfree: string[],
  system: string, sh: Runner = run, pause: (ms: number) => void = sleepSync): { paths: string[]; observations: Observation[] } {
  const observations: Observation[] = [];
  const no = (o: Observation) => ({ paths: [] as string[], observations: [...observations, o] });
  const info: Record<string, Info> = JSON.parse(sh("nix", ["eval", "--json", `.#packages.${system}`, "--apply", apply([...allowlist, ...unfree])]));
  // Only packages.<system> is cached: a name that isn't there (a NixOS-stable
  // package, legacyPackages.<system>.stable, or one that's gone) is refused
  // as such, not as unfree.
  const absent = allowlist.filter((p) => !info[p]);
  if (absent.length) {
    return no(obs("update-failed", null, null,
      `on the cache allowlist but not in packages.${system} (only the default packages are cached, never NixOS stable's): ${absent.join(", ")}; nothing pushed`, system));
  }
  const notFree = allowlist.filter((p) => unfree.includes(p) || !info[p]?.free);
  if (notFree.length) return no(obs("update-failed", null, null, `on the cache allowlist but not free: ${notFree.join(", ")}; nothing pushed`, system));
  // Checked before anything is built.
  const forbidden = new Map<string, string>();
  for (const pkg of unfree) {
    if (!info[pkg]) throw new Error(`pkgs/unfree.nix names ${pkg}, which isn't a package`);
    for (const p of [info[pkg].out, ...info[pkg].srcs]) forbidden.set(p, pkg);
  }

  for (let i = 1; ; i++) {
    try {
      sh("nix", ["build", "--no-link", ...allowlist.map((p) => `${info[p].drv}^*`)]);
      break;
    } catch (e: any) {
      if (i >= BUILD_TRIES) throw e;
      // stderr: stdout is the JSON the job reads.
      console.error(`cache: build ${i} failed; trying again in ${BUILD_WAIT_MS * i / 1000} s\n${String(e?.stderr ?? e?.message ?? e).slice(-2000)}`);
      pause(BUILD_WAIT_MS * i);
    }
  }
  const paths = allowlist.map((p) => info[p].out);
  const checked: [string, string, string][] = allowlist.flatMap((p) => [
    [p, p, info[p].out],
    ...(info[p].runtime ? [[`${p}.electronRuntime`, p, info[p].runtime] as [string, string, string]] : []),
  ]);
  const narHash = narHashes(sh("nix", ["path-info", "--json", ...new Set(checked.map(([, , path]) => path))]));
  for (const [key, pkg, built] of checked) {
    const tested = manifest[key];
    if (!tested || tested.path !== built || tested.narHash !== narHash.get(built)) {
      observations.push(obs("nondeterministic", pkg, null, `${key}: built ${built} (${narHash.get(built)}), tested ${JSON.stringify(tested)}; nothing pushed`, system));
    }
  }
  if (observations.length) return { paths: [], observations };

  const bad = sh("nix", ["path-info", "--recursive", ...paths]).split("\n").filter((p) => forbidden.has(p));
  if (bad.length) {
    return no(obs("update-failed", null, null, `the cache closure contains unfree ${bad.map((p) => `${forbidden.get(p)} (${p})`).join(", ")}; nothing pushed`, system));
  }
  return { paths, observations };
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  if (args[0] === "needed") {
    const names = (args.slice(1).find((a) => !a.startsWith("--")) ?? "").split(",").filter(Boolean);
    const electron = parseChannels(args.find((a) => a.startsWith("--electron="))?.slice(11));
    const retry = args.includes("--retry");
    const allowlist = readJson<string[]>(join(ROOT, "ci", "cache-allowlist.json"));
    console.log(String(cacheNeeded(names, electron, allowlist, retry)));
  } else {
    const [manifestFile, system] = args;
    if (!manifestFile || !system) {
      console.error("usage: cache.ts MANIFEST_JSON SYSTEM | needed NAMES [--electron=CHANNELS] [--retry]");
      process.exit(2);
    }
    const manifest = readJson<Record<string, { path: string; narHash: string }>>(manifestFile);
    const allowlist = readJson<string[]>(join(ROOT, "ci", "cache-allowlist.json"));
    const unfree = unfreeNames(readFileSync(join(ROOT, "pkgs", "unfree.nix"), "utf8"));
    const { paths, observations } = plan(manifest, allowlist, unfree, system);
    let dryRun: unknown = null;
    if (observations.length === 0) {
      if (process.env.DRY_RUN === "true") {
        dryRun = [{ action: "cachix_push", paths }];
      } else {
        if (paths.length) run("cachix", ["push", process.env.CACHIX_CACHE!, ...paths], { stdio: ["ignore", "inherit", "inherit"] });
        observations.push(obs("cache-ok", null, null, `pushed ${paths.length} paths`, system));
      }
    }
    console.log(JSON.stringify({ observations, dryRun }, null, 2));
  }
}
