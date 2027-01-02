// CI reconciliation, base movement and checks for stale workflow definitions.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { current } from "../scripts/ci/gate.ts";
import type { Release } from "../scripts/ci/gh.ts";
import * as issues from "../scripts/ci/issues.ts";
import * as movedCheck from "../scripts/ci/moved.ts";
import { firstPublications, reconcile } from "../scripts/ci/reconcile.ts";
import { Repo, git, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

useCiFixtures();

test("reconcile: a version's first publication is its first commit, even after a rollback", () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const first = repo.head();
  repo.bump("t3code", "0.2.0"); git(repo.work, "commit", "-qam", "0.2.0");
  const second = repo.head();
  repo.bump("t3code", "0.1.9"); git(repo.work, "commit", "-qam", "back to 0.1.9");
  assert.deepEqual([...firstPublications()], [["0.1.9", first], ["0.2.0", second]]);
});

test("reconcile: missing tag restored at its first publication; a mismatch left alone", async () => {
  const repo = new Repo({ t3code: "0.1.8" });
  const first018 = repo.head();
  repo.bump("t3code", "0.1.9");
  git(repo.work, "commit", "-q", "-am", "0.1.9");
  writeFileSync(join(repo.work, "README"), "x");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "unrelated");
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.1.9": repo.head(), "refs/heads/bot/candidate/41": "x", "refs/heads/bot/candidate/42": "y" };
  gh.completed.add("41");
  const o = await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.refMap["refs/tags/t3code-v0.1.8"], first018);
  assert.equal(gh.refMap["refs/tags/t3code-v0.1.9"], repo.head()); // not moved
  const mismatch = o.find((x) => x.kind === "tag-mismatch" && x.version === "0.1.9");
  assert.equal(mismatch?.channel, "latest");
  assert.equal(mismatch && issues.keyOf(mismatch), "tag-mismatch/t3code/latest", "the issue's key names the latest channel");
  assert.deepEqual(o.filter((x) => x.kind === "tag-created").map((x) => [x.version, x.channel]), [["0.1.8", "latest"]]);
  // A finished run's leftover ref goes; a running one's may be publishing.
  assert.ok(!("refs/heads/bot/candidate/41" in gh.refMap) && "refs/heads/bot/candidate/42" in gh.refMap);
});

test("reconcile: a workflow disabled by hand stays disabled", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const wf = join(repo.work, ".github", "workflows");
  mkdirSync(wf, { recursive: true });
  writeFileSync(join(wf, "health.yml"), "name: health\n");
  const gh = new Fake();
  gh.workflows["health.yml"] = "disabled_manually";
  const o = await reconcile(gh, wf);
  assert.equal(gh.workflows["health.yml"], "disabled_manually");
  assert.ok(!o.some((x) => x.kind === "backstop-enabled"));
});

test("reconcile: a disabled backstop is enabled", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const wf = join(repo.work, ".github", "workflows");
  mkdirSync(wf, { recursive: true });
  writeFileSync(join(wf, "health.yml"), "name: health\n");
  const gh = new Fake();
  gh.workflows["health.yml"] = "disabled_inactivity";
  const o = await reconcile(gh, wf);
  assert.equal(gh.workflows["health.yml"], "active");
  assert.ok(o.some((x) => x.kind === "backstop-enabled"));
});

/** A Fake whose reads wait for the others in their group, and whose writes
 * take a moment and must never overlap. */
class Timed extends Fake {
  groups: { names: Set<string>; seen: Set<string>; release: () => void; done: Promise<void> }[];
  alone: string[] = [];
  writes: string[] = [];
  inFlight = 0;
  overlapped = false;
  constructor(...groups: string[][]) {
    super();
    this.groups = groups.map((names) => {
      let release!: () => void;
      const done = new Promise<void>((r) => (release = r));
      return { names: new Set(names), seen: new Set<string>(), release, done };
    });
  }
  private async read<T>(name: string, value: () => Promise<T>): Promise<T> {
    const g = this.groups.find((x) => x.names.has(name));
    if (g) {
      g.seen.add(name);
      if (g.seen.size === g.names.size) g.release();
      const late = await Promise.race([g.done.then(() => false), new Promise<boolean>((r) => setTimeout(() => r(true), 300))]);
      if (late) this.alone.push(name);
    }
    return value();
  }
  private async write<T>(name: string, act: () => Promise<T>): Promise<T> {
    if (++this.inFlight > 1) this.overlapped = true;
    await new Promise((r) => setTimeout(r, 5));
    const result = await act();
    this.writes.push(name);
    this.inFlight--;
    return result;
  }
  override refs(prefix: string) { return this.read(`refs ${prefix}`, () => super.refs(prefix)); }
  override workflowState(w: string) { return this.read(`state ${w}`, () => super.workflowState(w)); }
  override runCompleted(id: string) { return this.read(`run ${id}`, () => super.runCompleted(id)); }
  override createRef(ref: string, sha: string) { return this.write(`create ${ref}`, () => super.createRef(ref, sha)); }
  override deleteRef(ref: string) { return this.write(`delete ${ref}`, () => super.deleteRef(ref)); }
  override enableWorkflow(w: string) { return this.write(`enable ${w}`, () => super.enableWorkflow(w)); }
  override releases() { return this.read("releases", () => super.releases()); }
  override latestRelease() { return this.read("latest", () => super.latestRelease()); }
  override createRelease(r: { tag: string; target: string; name: string; body: string }) {
    return this.write(`release ${r.tag}`, () => super.createRelease(r));
  }
  override markLatest(r: Release) { return this.write(`latest ${r.tag}`, () => super.markLatest(r)); }
}

test("reconcile: the reads run together, the writes one at a time and in order", async () => {
  const repo = new Repo({ t3code: "0.1.8" });
  repo.bump("t3code", "0.1.9");
  git(repo.work, "commit", "-q", "-am", "0.1.9");
  const wf = join(repo.work, ".github", "workflows");
  mkdirSync(wf, { recursive: true });
  writeFileSync(join(wf, "health.yml"), "name: health\n");
  // The five reads first; each leftover run's check once the refs are known.
  const gh = new Timed(["refs tags/t3code-v", "refs heads/bot/candidate/", "state health.yml", "releases", "latest"], ["run 41", "run 43"]);
  gh.refMap = { "refs/heads/bot/candidate/41": "x", "refs/heads/bot/candidate/42x": "y", "refs/heads/bot/candidate/43": "z" };
  gh.completed.add("41");
  gh.completed.add("43");
  gh.workflows["health.yml"] = "disabled_inactivity";
  await reconcile(gh, wf);
  assert.deepEqual(gh.alone, []);
  assert.equal(gh.overlapped, false);
  assert.deepEqual(gh.writes, [
    "create refs/tags/t3code-v0.1.8", "create refs/tags/t3code-v0.1.9",
    "delete refs/heads/bot/candidate/41", "delete refs/heads/bot/candidate/43", "enable health.yml",
    "release t3code-v0.1.8", "release t3code-v0.1.9", "latest t3code-v0.1.9",
  ]);
});

test("reconcile: a failed read stops it where it always did, after the same writes", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const gh = new Fake();
  gh.refMap = { "refs/heads/bot/candidate/41": "x" };
  gh.completed.add("41");
  const real = gh.refs.bind(gh);
  gh.refs = async (prefix: string) => {
    if (prefix.startsWith("heads/")) throw new Error("rate limited");
    return real(prefix);
  };
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows")), /rate limited/);
  // The tag was created before the candidate refs were needed.
  assert.ok("refs/tags/t3code-v0.1.9" in gh.refMap);
  assert.ok("refs/heads/bot/candidate/41" in gh.refMap);
});

test("reconcile: a failed run check stops it after the deletes before it", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.1.9": repo.head(), "refs/heads/bot/candidate/41": "x", "refs/heads/bot/candidate/43": "y" };
  gh.completed.add("41");
  gh.completed.add("43");
  const real = gh.runCompleted.bind(gh);
  gh.runCompleted = async (id: string) => {
    if (id === "43") throw new Error("HTTP 502");
    return real(id);
  };
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows")), /HTTP 502/);
  assert.ok(!("refs/heads/bot/candidate/41" in gh.refMap), "41's check came first and succeeded");
  assert.ok("refs/heads/bot/candidate/43" in gh.refMap);
});

test("reconcile: a disabled pages.yml is enabled too", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const wf = join(repo.work, ".github", "workflows");
  mkdirSync(wf, { recursive: true });
  writeFileSync(join(wf, "pages.yml"), "name: pages\n");
  const gh = new Fake();
  gh.workflows["pages.yml"] = "disabled_inactivity";
  const o = await reconcile(gh, wf);
  assert.equal(gh.workflows["pages.yml"], "active");
  assert.ok(o.some((x) => x.kind === "pages-enabled"));
});

test("reconcile: a disabled vm-tests.yml is enabled too", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const wf = join(repo.work, ".github", "workflows");
  mkdirSync(wf, { recursive: true });
  writeFileSync(join(wf, "vm-tests.yml"), "name: vm-tests\n");
  const gh = new Fake();
  gh.workflows["vm-tests.yml"] = "disabled_inactivity";
  const o = await reconcile(gh, wf);
  assert.equal(gh.workflows["vm-tests.yml"], "active");
  assert.ok(o.some((x) => x.kind === "vm-tests-enabled"));
});

test("gate: only .github/ and scripts/ changes make a definition stale", () => {
  const repo = new Repo({ grok: "1" });
  const defined = repo.head();
  writeFileSync(join(repo.work, "README"), "docs");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "docs");
  assert.equal(current(defined, repo.head()), true);
  mkdirSync(join(repo.work, "scripts"));
  writeFileSync(join(repo.work, "scripts", "x.ts"), "changed");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "scripts");
  assert.equal(current(defined, repo.head()), false);
  // What the workflow reads: current=false after re-dispatching (recorded
  // in a dry run), current=true otherwise.
  const script = join(import.meta.dirname, "..", "scripts", "ci", "gate.ts");
  const out = (sha: string) => execFileSync(process.execPath, [script, sha, repo.head()],
    { cwd: repo.work, encoding: "utf8", env: { ...process.env, DRY_RUN: "true", RUNNER_TEMP: tmp, GITHUB_REF_NAME: "main" } }).trim();
  assert.equal(out(defined), "current=false");
  assert.match(readFileSync(join(tmp, "dry-run-gate.json"), "utf8"), /"update\.yml"/);
  assert.equal(out(repo.head()), "current=true");
  // The re-dispatch is on the run's own ref, as the same kind of run.
  const branch = execFileSync(process.execPath, [script, defined, repo.head()],
    { cwd: repo.work, encoding: "utf8", env: { ...process.env, DRY_RUN: "true", RUNNER_TEMP: tmp, GITHUB_REF_NAME: "review-branch", ATTEMPT: "2" } }).trim();
  assert.equal(branch, "current=false");
  const recorded = JSON.stringify(JSON.parse(readFileSync(join(tmp, "dry-run-gate.json"), "utf8")));
  assert.match(recorded, /"review-branch"/);
  assert.match(recorded, /"dry_run":"true"/);
  assert.match(recorded, /"attempt":"2"/);
  // A workflow-only change is stale too.
  const wf = repo.head();
  mkdirSync(join(repo.work, ".github"), { recursive: true });
  writeFileSync(join(repo.work, ".github", "x.yml"), "changed");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "workflow");
  assert.equal(current(wf, repo.head()), false);
});

test("moved: detects ref movement, dispatches retries up to the cap, and handles errors", async () => {
  const base = "a".repeat(40);
  const next = "b".repeat(40);
  const gh = new Fake();
  gh.refMap["refs/heads/main"] = base;
  assert.deepEqual(await movedCheck.checkMoved(base, gh, {}, true), { moved: false, observations: [] });
  assert.deepEqual(gh.dispatches, []);

  gh.refMap["refs/heads/main"] = next;
  // Check-only mode (narrow-plan / post-publish reconcile): no dispatch.
  assert.deepEqual(await movedCheck.checkMoved(base, gh, {}, false), { moved: true, observations: [] });
  assert.deepEqual(gh.dispatches, []);

  // Dispatch mode: starts attempt 1 on main.
  const r1 = await movedCheck.checkMoved(base, gh, { ATTEMPT: "0" }, true);
  assert.equal(r1.moved, true);
  assert.deepEqual(r1.observations.map((o) => o.kind), ["redispatched"]);
  assert.deepEqual(gh.dispatches, [["update.yml", "main", { attempt: "1" }]]);

  // Dry run on a branch carries dry_run and the branch name.
  gh.refMap["refs/heads/fix/x"] = next;
  const dry = await movedCheck.checkMoved(base, gh, { GITHUB_REF: "refs/heads/fix/x", GITHUB_REF_NAME: "fix/x", DRY_RUN: "true" }, true);
  assert.equal(dry.moved, true);
  assert.deepEqual(gh.dispatches.at(-1), ["update.yml", "fix/x", { attempt: "1", dry_run: "true" }]);

  // Cap reached: update-failed, no further dispatch.
  const before = gh.dispatches.length;
  const capped = await movedCheck.checkMoved(base, gh, { ATTEMPT: String(movedCheck.MAX_ATTEMPTS - 1) }, true);
  assert.equal(capped.moved, true);
  assert.deepEqual(capped.observations.map((o) => o.kind), ["update-failed"]);
  assert.equal(gh.dispatches.length, before);

  // Missing ref or API error warns and returns moved=false.
  const warnings: string[] = [];
  const empty = new Fake();
  assert.equal(await movedCheck.hasMoved(base, empty, {}, (m) => warnings.push(m)), false);
  const broken = { refs: async () => { throw new Error("502"); } };
  assert.equal(await movedCheck.hasMoved(base, broken, {}, (m) => warnings.push(m)), false);
  assert.equal(warnings.length, 2);

  // Movement is reported before dispatch runs, so a dispatch failure still tells
  // issues to drop stale base verdicts.
  const emitted: boolean[] = [];
  const failingDispatch = {
    refs: async () => ({ "refs/heads/main": next }),
    dispatch: async () => { throw new Error("503"); },
  };
  await assert.rejects(movedCheck.checkMoved(base, failingDispatch, {}, true, () => {}, (m) => emitted.push(m)), /503/);
  assert.deepEqual(emitted, [true]);
});
