// CI candidate construction, held inputs and the resolve job's hold file.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import * as candidate from "../scripts/ci/candidate.ts";
import { writeHeld } from "../scripts/ci/held.ts";
import * as issues from "../scripts/ci/issues.ts";
import { obs } from "../scripts/update.ts";
import { Repo, git, now, pinText, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

useCiFixtures();

test("held: the resolve job's file lists the open holds and open-issue flags", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "d")], gh, now);
  const out = join(tmp, "held.json");
  assert.deepEqual(await writeHeld(out, gh), { held: [{ package: "grok", version: "2" }], stableBroken: false, cacheRetry: false });
  assert.deepEqual(JSON.parse(readFileSync(out, "utf8")), [{ package: "grok", version: "2" }]);
  await issues.apply([obs("test-failed", "muse", "3", "d")], gh, now);
  const result = await writeHeld(out, gh);
  const held = JSON.parse(readFileSync(out, "utf8")) as { package: string; version: string }[];
  assert.deepEqual(result.held, held, "writeHeld must return the versions it wrote");
  assert.deepEqual(held.sort((a, b) => a.package.localeCompare(b.package)), [
    { package: "grok", version: "2" }, { package: "muse", version: "3" },
  ], "the resolve job's hold file must keep both versions");

  // Run-level update-failed does NOT trigger cacheRetry; per-system cache issues and stable-broken do.
  await issues.apply([obs("update-failed", null, null, "run failed")], gh, now);
  assert.deepEqual(issues.openFlags(gh.issueList), { stableBroken: false, cacheRetry: false });
  await issues.apply([obs("stable-broken", null, null, "x86_64-linux: stable-unit")], gh, now);
  assert.deepEqual(issues.openFlags(gh.issueList), { stableBroken: true, cacheRetry: false });
  await issues.apply([obs("update-failed", null, null, "cache failed", "x86_64-linux")], gh, now);
  assert.deepEqual(issues.openFlags(gh.issueList), { stableBroken: true, cacheRetry: true });
  // Closing them clears both flags; nondeterministic on a system channel also sets cacheRetry.
  await issues.apply([obs("stable-ok"), obs("cache-ok", null, null, "", "x86_64-linux")], gh, now);
  assert.deepEqual(issues.openFlags(gh.issueList), { stableBroken: false, cacheRetry: false });
  await issues.apply([obs("nondeterministic", "codex", null, "mismatch", "aarch64-linux")], gh, now);
  assert.deepEqual(issues.openFlags(gh.issueList), { stableBroken: false, cacheRetry: true });
});

// A candidate repo with a nixpkgs lock, and holds in HELD_JSON.
function heldRepo(pins: Record<string, string>, holds: [string, string][]) {
  const repo = new Repo(pins);
  repo.lock("old");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "lock");
  const held = join(tmp, "held.json");
  writeFileSync(held, JSON.stringify(holds.map(([p, v]) => ({ package: p, version: v }))));
  process.env.HELD_JSON = held;
  return repo;
}

const leftOut = (file: string) => JSON.parse(readFileSync(file, "utf8")).observations.map((o: any) => [o.kind, o.package, o.version]);

test("candidate: an input that isn't in the candidate is refused", () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  assert.throws(() => candidate.apply(dir, "grok,nope"), /no such input\(s\) nope/);
  assert.throws(() => candidate.tree(dir, "nope"), /no such input/);
});

test("candidate: held inputs are left out, reverted and reported when anything else is new", () => {
  const repo = heldRepo({ grok: "1", codex: "1" }, [["nixpkgs", "bad"], ["codex", "2"]]);
  try {
    repo.lock("bad");
    repo.bump("codex", "2");
    repo.bump("grok", "2");
    const out = join(tmp, "left.json");
    assert.deepEqual(candidate.make(join(tmp, "c1"), out), ["grok"]);
    assert.equal(git(repo.work, "status", "--porcelain", "flake.lock", "versions/codex.json"), "", "both put back as on main");
    assert.deepEqual(leftOut(out), [["held", "nixpkgs", "bad"], ["held", "codex", "2"]]);
  } finally {
    delete process.env.HELD_JSON;
  }
});

test("candidate: held inputs are all tested when nothing else is new (the retry)", () => {
  const repo = heldRepo({ grok: "1" }, [["nixpkgs", "bad"], ["grok", "2"]]);
  try {
    repo.lock("bad");
    repo.bump("grok", "2");
    const out = join(tmp, "left.json");
    assert.deepEqual(candidate.make(join(tmp, "c1"), out), ["nixpkgs", "grok"]);
    assert.deepEqual(leftOut(out), []);
    // A non-held nixpkgs revision is new: the held pin is left out.
    git(repo.work, "checkout", "-q", "--", ".");
    repo.lock("good");
    repo.bump("grok", "2");
    assert.deepEqual(candidate.make(join(tmp, "c2"), out), ["nixpkgs"]);
    assert.deepEqual(leftOut(out), [["held", "grok", "2"]]);
  } finally {
    delete process.env.HELD_JSON;
  }
});

test("candidate: upstream moving between the updater's passes keeps the new version only", () => {
  // The second pass met codex 3 (not held) beside the held grok 2.
  const repo = heldRepo({ grok: "1", codex: "1" }, [["grok", "2"], ["codex", "2"]]);
  try {
    repo.bump("grok", "2");
    repo.bump("codex", "3");
    assert.deepEqual(candidate.make(join(tmp, "c1"), join(tmp, "left.json")), ["codex"]);
    assert.deepEqual(leftOut(join(tmp, "left.json")), [["held", "grok", "2"]]);
  } finally {
    delete process.env.HELD_JSON;
  }
});

test("candidate: a held version of a package new on the branch is removed, not checked out", () => {
  const repo = heldRepo({ grok: "1" }, [["newp", "1"]]);
  try {
    repo.bump("newp", "1");
    repo.bump("grok", "2");
    assert.deepEqual(candidate.make(join(tmp, "c1"), join(tmp, "left.json")), ["grok"]);
    assert.ok(!existsSync(join(repo.work, "versions", "newp.json")));
  } finally {
    delete process.env.HELD_JSON;
  }
});

test("candidate: a details-only change is never held, even to main's own held version", () => {
  // grok 1 on main is held (its new bytes failed); now upstream serves the
  // old bytes again under a new URL: details only, so it's new, not a retry.
  const repo = heldRepo({ grok: "1" }, [["grok", "1"], ["nixpkgs", "bad"]]);
  try {
    repo.lock("bad");
    writeFileSync(join(repo.work, "versions", "grok.json"), pinText("grok", "1", { tag: "moved" }));
    const out = join(tmp, "left.json");
    assert.deepEqual(candidate.make(join(tmp, "c1"), out), ["grok"]);
    assert.deepEqual(leftOut(out), [["held", "nixpkgs", "bad"]]);
    // New bytes for that held version are held: alone, they're a retry.
    git(repo.work, "checkout", "-q", "--", ".");
    writeFileSync(join(repo.work, "versions", "grok.json"), pinText("grok", "1", { assets: { "x86_64-linux": { hash: "new" } } }));
    assert.deepEqual(candidate.make(join(tmp, "c2"), out), ["grok"]);
    assert.deepEqual(leftOut(out), []);
  } finally {
    delete process.env.HELD_JSON;
  }
});

test("candidate: a change under versions/stable/ is refused (only the publish job moves the snapshot)", () => {
  const repo = new Repo({ grok: "1" });
  mkdirSync(join(repo.work, "versions", "stable"));
  writeFileSync(join(repo.work, "versions", "stable", "grok.json"), pinText("grok", "2"));
  assert.throws(() => candidate.make(join(tmp, "c")), /written only by the publish job/);
});

test("candidate: legs skips unaffected NixOS-stable groups and recomputes behind for final subsets", () => {
  const repo = new Repo({ codex: "1", "t3code-nightly": "0.1.0-n1", "nixpkgs-stable": "rev1" });
  mkdirSync(join(repo.work, "versions", "stable"), { recursive: true });
  writeFileSync(join(repo.work, "versions", "stable", "codex.json"), pinText("codex", "1"));
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "snapshot");

  // 1. Nightly-only on a current snapshot: neither stable nor stable-next.
  let dir = repo.candidate({ "t3code-nightly": "0.1.0-n2" });
  assert.deepEqual(candidate.legs(dir), ["desktop", "rest1", "rest2"]);
  // With stable-broken open: adds stable (a, b), still no stable-next.
  assert.deepEqual(candidate.legs(dir, undefined, true), ["desktop", "rest1", "rest2", "a", "b"]);
  // CLI form matches.
  const cli = join(import.meta.dirname, "..", "scripts", "ci", "candidate.ts");
  assert.deepEqual(JSON.parse(execFileSync(process.execPath, [cli, "legs", dir], { cwd: repo.work, encoding: "utf8" })),
    ["desktop", "rest1", "rest2"]);
  assert.deepEqual(JSON.parse(execFileSync(process.execPath, [cli, "legs", dir, "--stable-broken"], { cwd: repo.work, encoding: "utf8" })),
    ["desktop", "rest1", "rest2", "a", "b"]);

  // 2. Non-nightly pin + nightly + nixpkgs-stable: candidate needs all four stable legs,
  //    but narrowing subsets flip stable / stable-next independently.
  dir = repo.candidate({ codex: "2", "t3code-nightly": "0.1.0-n2", "nixpkgs-stable": "rev2" });
  assert.deepEqual(candidate.legs(dir), ["desktop", "rest1", "rest2", "a", "b", "a-next", "b-next"]);
  assert.deepEqual(candidate.legs(dir, "codex"), ["desktop", "rest1", "rest2", "a-next", "b-next"]);
  assert.deepEqual(candidate.legs(dir, "nixpkgs-stable"), ["desktop", "rest1", "rest2", "a", "b"]);
  // behind: true -> false when codex is dropped in final.
  assert.deepEqual(candidate.legs(dir, "t3code-nightly"), ["desktop", "rest1", "rest2"]);

  // 3. behind: false -> true when main is behind (codex 2 vs snapshot 1), candidate downgrades
  //    codex back to 1 alongside nightly, and narrowing drops codex.
  repo.bump("codex", "2");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "main behind");
  dir = repo.candidate({ codex: "1", "t3code-nightly": "0.1.0-n3" });
  assert.deepEqual(candidate.legs(dir), ["desktop", "rest1", "rest2"], "candidate matches snapshot again");
  assert.deepEqual(candidate.legs(dir, "t3code-nightly"), ["desktop", "rest1", "rest2", "a-next", "b-next"], "final without downgrade is behind again");
});
