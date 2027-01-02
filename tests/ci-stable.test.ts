// NixOS-stable results, publishing, snapshots and issue evidence across CI jobs.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import * as candidate from "../scripts/ci/candidate.ts";
import * as issues from "../scripts/ci/issues.ts";
import * as narrow from "../scripts/ci/narrow.ts";
import { publish } from "../scripts/ci/publish.ts";
import { moved } from "../scripts/lib/snapshot.ts";
import { stableNote } from "../scripts/ci/reconcile.ts";
import { obs } from "../scripts/update.ts";
import { SYSTEMS } from "../scripts/lib/util.ts";
import { Repo, both, env, git, hours, inputs, now, pinText, states, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

useCiFixtures();

const T = (c: string) => c.repeat(40);

/** A stable result file (stable.ts) for a set on one system. */
function stableResult(dir: string, set: string, system: string, r: {
  tree?: string; failed?: string[]; complete?: boolean; next?: { complete: boolean; failed: string[] }; drvs?: string; base?: string | null;
  behind?: boolean; move?: { ok: boolean; tree: string; reason: string };
} = {}) {
  writeFileSync(join(dir, `stable-${set}-${system}.json`), JSON.stringify({
    set, system, tree: r.tree ?? T("a"), stable: { complete: r.complete ?? true, failed: r.failed ?? [] }, stableNext: r.next,
    drvs: r.drvs ?? "d", base: r.base === undefined ? "d" : r.base, behind: r.behind ?? false, move: r.move,
  }));
}

const stableBoth = (dir: string, set: string, r: Parameters<typeof stableResult>[3] = {}) => SYSTEMS.forEach((s) => stableResult(dir, set, s, r));

const stableInput: candidate.Input = { name: "nixpkgs-stable", files: [], from: "r1", to: "r2" };

const kinds = (o: { kind: string }[]) => o.map((x) => x.kind);

test("stable: stable results aren't default results, and a malformed one is refused", () => {
  both(tmp, "candidate", true);
  stableBoth(tmp, "candidate", { failed: ["stable-unit"] });
  assert.equal(narrow.plan(inputs, narrow.load(tmp), narrow.loadStable(tmp)), null, "other inputs never wait for the stable groups");
  writeFileSync(join(tmp, `stable-candidate-x86_64-linux.json`), JSON.stringify({ set: "candidate", system: "x86_64-linux", tree: T("a"),
    stable: { complete: true, failed: ["<b>x</b>"] }, drvs: "d", behind: false }));
  assert.throws(() => narrow.loadStable(tmp), /not a stable test result/);
});

test("stable: a candidate with nixpkgs-stable narrows until its stable group passes completely", () => {
  const ins = [...inputs, stableInput];
  both(tmp, "candidate", true);
  stableResult(tmp, "candidate", "x86_64-linux"); // aarch64 has no stable result
  assert.deepEqual(narrow.plan(ins, narrow.load(tmp), narrow.loadStable(tmp)), ["main", "grok", "codex", "nixpkgs-stable"]);
  assert.deepEqual(narrow.stableSets(["main", "grok", "codex", "nixpkgs-stable"]), ["main", "nixpkgs-stable"]);
  stableBoth(tmp, "candidate");
  assert.equal(narrow.plan(ins, narrow.load(tmp), narrow.loadStable(tmp)), null);
});

test("stable: decide holds a failing nixpkgs-stable, leaves an incomplete one out, and never holds others for it", () => {
  const ins = [...inputs, stableInput];
  for (const s of ["main", "grok", "codex", "nixpkgs-stable"]) both(tmp, s, true);
  stableBoth(tmp, "main");
  stableBoth(tmp, "nixpkgs-stable", { failed: ["stable-t3-smoke"], base: "other" });
  let d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.deepEqual(d.final, ["grok", "codex"]);
  const held = d.observations.find((o) => o.kind === "test-failed")!;
  assert.equal(held.package, "nixpkgs-stable");
  assert.match(held.detail, /on NixOS stable: aarch64-linux: stable-t3-smoke, x86_64-linux: stable-t3-smoke$/);
  assert.ok(kinds(d.observations).includes("stable-ok"), "main's own stable result is evidence");
  // Incomplete: left out, not held.
  stableResult(tmp, "nixpkgs-stable", "aarch64-linux", { complete: false });
  stableResult(tmp, "nixpkgs-stable", "x86_64-linux");
  d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.deepEqual(d.final, ["grok", "codex"]);
  assert.ok(!kinds(d.observations).includes("test-failed"));
  assert.match(d.observations.find((o) => o.kind === "update-failed")!.detail, /nixpkgs-stable \(no complete NixOS-stable result\)/);
});

test("stable: nixpkgs-stable answers only for the NixOS-stable failures main doesn't have", () => {
  const ins = [...inputs, stableInput];
  for (const s of ["main", "grok", "codex", "nixpkgs-stable"]) both(tmp, s, true);
  // Main's old snapshot broke in place (stable-b); the bump fails only that.
  stableBoth(tmp, "main", { failed: ["stable-a", "stable-b"], base: null });
  stableBoth(tmp, "nixpkgs-stable", { failed: ["stable-b"], base: "other" });
  let d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.deepEqual(d.final, ["grok", "codex", "nixpkgs-stable"]);
  assert.ok(!kinds(d.observations).includes("test-failed"));
  // A failure of its own still holds it, named alone.
  stableBoth(tmp, "nixpkgs-stable", { failed: ["stable-b", "stable-c"], base: "other" });
  d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.deepEqual(d.final, ["grok", "codex"]);
  assert.match(d.observations.find((o) => o.kind === "test-failed")!.detail, /on NixOS stable: aarch64-linux: stable-c, x86_64-linux: stable-c$/);
  // The same check failing on another system is its own.
  stableResult(tmp, "main", "aarch64-linux", { failed: [], base: null });
  stableBoth(tmp, "nixpkgs-stable", { failed: ["stable-b"], base: "other" });
  assert.deepEqual(narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp)).final, ["grok", "codex"]);
  // The final's verdict, given main's result, publishes it the same way.
  rmSync(tmp, { recursive: true, force: true });
  mkdirSync(tmp);
  both(tmp, "final", true);
  for (const sys of SYSTEMS) writeFileSync(join(tmp, `tree-final-${sys}.txt`), T("a"));
  stableBoth(tmp, "final", { failed: ["stable-b"], drvs: "x", base: "d" });
  assert.equal(narrow.verdict(ins, tmp, "final", ["grok", "nixpkgs-stable"]).ok, false, "without main's result, nothing is taken off");
  stableBoth(tmp, "main", { failed: ["stable-b"], base: null });
  assert.equal(narrow.verdict(ins, tmp, "final", ["grok", "nixpkgs-stable"]).ok, true);
});

test("stable: main's stable result opens and closes stable-broken only when complete", () => {
  stableBoth(tmp, "main", { failed: ["stable-codex"], base: null });
  assert.deepEqual(narrow.stableEvidence(narrow.loadStable(tmp), "main").map((o) => [o.kind, o.detail]),
    [["stable-broken", "aarch64-linux: stable-codex, x86_64-linux: stable-codex"]]);
  // A candidate whose stable derivations aren't main's says nothing about main.
  stableBoth(tmp, "candidate", { drvs: "d2", base: "d" });
  assert.deepEqual(narrow.stableEvidence(narrow.loadStable(tmp), "candidate"), []);
  stableBoth(tmp, "candidate");
  assert.deepEqual(kinds(narrow.stableEvidence(narrow.loadStable(tmp), "candidate")), ["stable-ok"]);
  // Incomplete: nothing either way.
  stableResult(tmp, "candidate", "aarch64-linux", { complete: false });
  assert.deepEqual(narrow.stableEvidence(narrow.loadStable(tmp), "candidate"), []);
  // The detail is cut at a limit, with a count of the rest.
  stableBoth(tmp, "main", { failed: Array.from({ length: 30 }, (_, i) => `stable-c${String(i).padStart(2, "0")}`), base: null });
  assert.match(narrow.stableEvidence(narrow.loadStable(tmp), "main")[0].detail, / and 40 more$/);
});

test("stable: the plan command writes the candidate's evidence for the workflow", () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const results = join(tmp, "results");
  mkdirSync(results);
  both(results, "candidate", true);
  stableBoth(results, "candidate", { failed: ["stable-unit"] });
  const script = join(import.meta.dirname, "..", "scripts", "ci", "narrow.ts");
  const out = join(tmp, "obs.json");
  assert.equal(execFileSync(process.execPath, [script, "plan", dir, results, out], { encoding: "utf8" }).trim(), "failed=false");
  assert.deepEqual(kinds(JSON.parse(readFileSync(out, "utf8")).observations), ["stable-broken"]);
});

test("stable: a final with nixpkgs-stable whose stable group isn't a complete pass publishes nothing", () => {
  const ins = [...inputs, stableInput];
  both(tmp, "final", true);
  for (const s of SYSTEMS) writeFileSync(join(tmp, `tree-final-${s}.txt`), T("a"));
  stableBoth(tmp, "final", { failed: ["stable-unit"], drvs: "x", base: "d" });
  let v = narrow.verdict(ins, tmp, "final", ["grok", "nixpkgs-stable"]);
  assert.equal(v.ok, false);
  assert.deepEqual(kinds(v.observations), ["update-failed"], "a flaky stable check holds nothing");
  // Without nixpkgs-stable, the same stable failure doesn't stop the publish.
  v = narrow.verdict(ins, tmp, "final", ["grok"]);
  assert.equal(v.ok, true);
  // A stable result from another tree doesn't count for this set.
  stableBoth(tmp, "final", { tree: T("b") });
  assert.equal(narrow.verdict(ins, tmp, "final", ["grok", "nixpkgs-stable"]).ok, false);
  stableBoth(tmp, "final");
  v = narrow.verdict(ins, tmp, "final", ["grok", "nixpkgs-stable"]);
  assert.equal(v.ok, true);
  assert.ok(v.observations.some((o) => o.kind === "test-passed" && o.package === "nixpkgs-stable"));
});

test("stable: when publishing moves the snapshot, and why not", () => {
  const move = (r: Parameters<typeof stableResult>[3]) => { stableBoth(tmp, "candidate", r); return narrow.moveOf(narrow.loadStable(tmp), "candidate"); };
  const ok = { ok: true, tree: T("c"), reason: "" };
  assert.deepEqual(move({}), { behind: false, tree: null, reason: "" });
  assert.deepEqual(move({ behind: true, next: { complete: true, failed: [] }, move: ok }), { behind: true, tree: T("c"), reason: "" });
  assert.match(move({ behind: true, next: { complete: true, failed: ["stable-next-unit"] } }).reason, /^stable-next failed: .*stable-next-unit/);
  assert.equal(move({ behind: true, next: { complete: false, failed: [] } }).reason, "stable-next had no complete result");
  assert.equal(move({ behind: true }).reason, "stable-next had no complete result");
  assert.match(move({ behind: true, next: { complete: true, failed: [] }, move: { ok: false, tree: T("c"), reason: "moving the snapshot changes default checks: unit" } }).reason,
    /^the equivalence step refused the move: moving/);
  assert.match(move({ behind: true, next: { complete: true, failed: [] }, move: { ok: false, tree: T("c"), reason: "the stable-next set needs nixpkgs builds cache.nixos.org lacks: x" } }).reason,
    /^the stable-next set needs nixpkgs builds cache.nixos.org lacks/);
  assert.equal(move({ behind: true, next: { complete: true, failed: [] }, move: { ok: false, tree: T("c"), reason: "incomplete: the cache couldn't be checked" } }).reason,
    "stable-next had no complete result");
  move({ behind: true, next: { complete: true, failed: [] }, move: ok });
  stableResult(tmp, "candidate", "aarch64-linux", { behind: true, next: { complete: true, failed: [] }, move: { ...ok, tree: T("d") } });
  assert.match(narrow.moveOf(narrow.loadStable(tmp), "candidate").reason, /moved trees differ/);
});

/** Put a snapshot (name -> version) on main. */
function snapshot(repo: Repo, pins: Record<string, string>) {
  mkdirSync(join(repo.work, "versions", "stable"), { recursive: true });
  for (const [n, v] of Object.entries(pins)) writeFileSync(join(repo.work, "versions", "stable", `${n}.json`), pinText(n, v));
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "snapshot");
  git(repo.work, "push", "-q", "origin", "main");
}

test("stable: publish moves the snapshot only to the tree the tests recorded", async () => {
  const repo = new Repo({ t3code: "0.1.9", grok: "1", "t3code-nightly": "0.2.0-n" });
  snapshot(repo, { t3code: "0.1.9", grok: "1" });
  let dir = repo.candidate({ t3code: "0.2.0" });
  const tested = candidate.tree(dir, "t3code");
  const out: { trees?: { tested: string; published: string; moved: boolean } } = {};
  const want = (() => { process.chdir(repo.work); return moved(tested); })();
  const o = await publish(dir, ["t3code"], tested, new Fake(), env(), "origin", { behind: true, tree: want, reason: "" }, out);
  assert.deepEqual(kinds(o), ["published", "stable-current"]);
  assert.deepEqual(out.trees, { tested, published: want, moved: true });
  const main = repo.originMain();
  assert.equal(JSON.parse(git(repo.work, "show", `${main}:versions/stable/t3code.json`)).version, "0.2.0");
  assert.throws(() => git(repo.work, "show", `${main}:versions/stable/t3code-nightly.json`));
  assert.match(git(repo.work, "log", "-1", "--format=%B", main), /the snapshot moves/);
  // A recorded tree that isn't this move's: the tested tree, snapshot left behind.
  git(repo.work, "fetch", "-q", "origin");
  git(repo.work, "reset", "-q", "--hard", "origin/main");
  dir = repo.candidate({ grok: "2" });
  const t2 = candidate.tree(dir, "grok");
  const o2 = await publish(dir, ["grok"], t2, new Fake(), env(), "origin", { behind: true, tree: T("f"), reason: "" }, out);
  assert.equal(out.trees!.published, t2);
  assert.equal(out.trees!.moved, false);
  const behind = o2.find((x) => x.kind === "stable-behind")!;
  assert.match(behind.detail, /^grok: 1\n\nwhy: the moved tree [0-9a-f]+ isn't the tested one f{40}$/);
});

test("stable: publish without a move says why the snapshot is behind", async () => {
  const repo = new Repo({ t3code: "0.1.9", grok: "1" });
  snapshot(repo, { t3code: "0.1.9", grok: "1" });
  const dir = repo.candidate({ t3code: "0.2.0" });
  const tested = candidate.tree(dir, "t3code");
  const o = await publish(dir, ["t3code"], tested, new Fake(), env(), "origin", { behind: true, tree: null, reason: "stable-next failed: x86_64-linux: stable-next-unit" });
  assert.equal(git(repo.work, "rev-parse", `${repo.originMain()}^{tree}`), tested);
  assert.equal(o.find((x) => x.kind === "stable-behind")!.detail, "t3code: 0.1.9\n\nwhy: stable-next failed: x86_64-linux: stable-next-unit");
});

test("stable: publish with no stable result files emits stable-current when current and fails closed when behind", async () => {
  const repo = new Repo({ t3code: "0.1.9", "t3code-nightly": "0.1.9-n1" });
  snapshot(repo, { t3code: "0.1.9" });
  // Nightly-only on a current snapshot: no stable files -> moveOf returns behind/null, snapshotOf still sees current.
  const dir1 = repo.candidate({ "t3code-nightly": "0.1.9-n2" });
  const t1 = candidate.tree(dir1, "t3code-nightly");
  const move1 = narrow.moveOf(new Map(), "candidate");
  const o1 = await publish(dir1, ["t3code-nightly"], t1, new Fake(), env(), "origin", move1);
  assert.deepEqual(kinds(o1), ["published", "stable-current"]);

  // Behind tree without stable results: fail closed -> stable-behind with clear reason.
  git(repo.work, "fetch", "-q", "origin");
  git(repo.work, "reset", "-q", "--hard", "origin/main");
  const dir2 = repo.candidate({ t3code: "0.2.0" });
  const t2 = candidate.tree(dir2, "t3code");
  const o2 = await publish(dir2, ["t3code"], t2, new Fake(), env(), "origin", move1);
  assert.equal(o2.find((x) => x.kind === "stable-behind")!.detail, "t3code: 0.1.9\n\nwhy: stable-next had no complete result");
});

test("stable: the issues open and close on their own evidence", async () => {
  const gh = new Fake();
  await issues.apply([obs("stable-behind", null, null, "t3code: 0.1.9\n\nwhy: x"), obs("stable-broken", null, null, "x86_64-linux: stable-unit"),
    obs("stable-unfetchable", null, null, "https://x/y")], gh, now);
  assert.deepEqual(await states(gh), ["open", "open", "open"]);
  // The same run's evidence never closes what it reported.
  await issues.apply([obs("stable-ok"), obs("stable-broken", null, null, "x86_64-linux: stable-unit")], gh, hours(1));
  assert.deepEqual(await states(gh), ["open", "open", "open"]);
  await issues.apply([obs("stable-current"), obs("stable-ok"), obs("fetchable")], gh, hours(2));
  assert.deepEqual(await states(gh), ["closed", "closed", "closed"]);
  assert.equal(issues.heldVersions(gh.issueList).length, 0, "none of them holds anything");
});

test("stable: the release notes say which set NixOS stable has at that commit", () => {
  const repo = new Repo({ t3code: "0.1.9", codex: "1.0", "t3code-nightly": "n1" });
  assert.deepEqual(stableNote(repo.head()), [], "a commit from before the snapshot says nothing");
  snapshot(repo, { t3code: "0.1.9", codex: "1.0" });
  assert.match(stableNote(repo.head())[0], /^NixOS stable \(`programs\.t3code\.nixpkgs = "stable"`\) has this set\.$/);
  repo.bump("t3code", "0.2.0");
  repo.bump("grok", "1");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "x");
  assert.equal(stableNote(repo.head())[0],
    'NixOS stable (`programs.t3code.nixpkgs = "stable"`) is on an earlier set: grok (not yet) (here 1), t3code 0.1.9 (here 0.2.0).');
  // The same shown version with new details: a newer build, not "1.0 (here 1.0)".
  snapshot(repo, { t3code: "0.2.0", codex: "1.0", grok: "1" });
  const path = join(repo.work, "versions", "codex.json");
  writeFileSync(path, JSON.stringify({ ...JSON.parse(readFileSync(path, "utf8")), tag: "rust-v1.0-rebuilt" }));
  git(repo.work, "commit", "-qam", "details");
  assert.equal(stableNote(repo.head())[0],
    'NixOS stable (`programs.t3code.nixpkgs = "stable"`) is on an earlier set: codex 1.0 (here a newer build of it).');
});

test("stable: one system failing and the other incomplete opens nothing, but still holds a nixpkgs-stable bump for its own failure", () => {
  stableResult(tmp, "main", "x86_64-linux", { failed: ["stable-unit"], base: null });
  stableResult(tmp, "main", "aarch64-linux", { complete: false, base: null });
  assert.deepEqual(narrow.stableEvidence(narrow.loadStable(tmp), "main"), []);
  const ins = [...inputs, stableInput];
  for (const s of ["main", "grok", "codex", "nixpkgs-stable"]) both(tmp, s, true);
  stableResult(tmp, "nixpkgs-stable", "x86_64-linux", { failed: ["stable-unit", "stable-smoke"] });
  stableResult(tmp, "nixpkgs-stable", "aarch64-linux", { complete: false });
  let d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.equal(d.observations.find((o) => o.kind === "test-failed")?.package, "nixpkgs-stable");
  // Failing only main's check, and incomplete elsewhere: left out, unheld.
  stableResult(tmp, "nixpkgs-stable", "x86_64-linux", { failed: ["stable-unit"] });
  d = narrow.decide(ins, narrow.load(tmp), narrow.loadStable(tmp));
  assert.ok(!kinds(d.observations).includes("test-failed"));
  assert.deepEqual(d.final, ["grok", "codex"]);
});

test("stable: env-broken comes from the default results only", () => {
  // main fails; the lone nixpkgs-stable input passes the default but fails on stable.
  both(tmp, "main", false);
  both(tmp, "candidate", true);
  stableBoth(tmp, "candidate", { failed: ["stable-unit"], base: "other" });
  const d = narrow.decide([stableInput], narrow.load(tmp), narrow.loadStable(tmp));
  assert.ok(!kinds(d.observations).includes("env-broken"));
  assert.ok(kinds(d.observations).includes("test-failed"));
});
