// CI narrowing plans, result files and verdicts for update candidates.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import * as issues from "../scripts/ci/issues.ts";
import * as narrow from "../scripts/ci/narrow.ts";
import { SYSTEMS } from "../scripts/lib/util.ts";
import { Repo, TREE, both, inputs, result, tmp, useCiFixtures } from "./ci-helpers.ts";

useCiFixtures();

test("narrow: manifests and tree files aren't results", () => {
  both(tmp, "candidate", true);
  assert.equal(narrow.plan(inputs, narrow.load(tmp)), null);
});

test("narrow: a missing architecture never passes, and isn't held as a test failure", () => {
  result(tmp, "candidate", "x86_64-linux", true);
  assert.deepEqual(narrow.plan(inputs, narrow.load(tmp)), ["main", "grok", "codex"]);
  both(tmp, "main", true);
  result(tmp, "grok", "x86_64-linux", true); // aarch64 never reported
  both(tmp, "codex", true);
  const { final, observations } = narrow.decide(inputs, narrow.load(tmp));
  assert.deepEqual(final, ["codex"], "not published");
  assert.ok(!observations.some((o) => o.kind === "test-failed"), "a dead runner says nothing about grok");
  assert.match(observations.find((o) => o.kind === "update-failed")!.detail, /grok \(no result for aarch64-linux\)/);
});

test("narrow: a failure on aarch64 alone fails the set, whatever order the files are read in", () => {
  result(tmp, "candidate", "aarch64-linux", false);
  result(tmp, "candidate", "x86_64-linux", true);
  assert.equal(narrow.passed(narrow.load(tmp), "candidate"), false);
  assert.notEqual(narrow.plan(inputs, narrow.load(tmp)), null);
});

test("narrow: one system failed and the other never reported is still a failure (held)", () => {
  const one = [{ name: "codex", files: [], from: "1", to: "2" }];
  result(tmp, "candidate", "x86_64-linux", false); // failed; aarch64 never reported
  both(tmp, "main", true);
  assert.equal(narrow.decide(one, narrow.load(tmp)).observations[0].kind, "test-failed");
});

test("narrow: decide and verdict on the command line", () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const results = join(tmp, "results");
  mkdirSync(results);
  const script = join(import.meta.dirname, "..", "scripts", "ci", "narrow.ts");
  const cli = (...args: string[]) => JSON.parse(execFileSync(process.execPath, [script, ...args], { encoding: "utf8" }));
  both(results, "main", true);
  both(results, "candidate", true);
  assert.deepEqual(cli("decide", dir, results).final, ["grok"]);
  both(results, "final", true);
  for (const s of SYSTEMS) writeFileSync(join(results, `tree-final-${s}.txt`), TREE);
  assert.deepEqual([cli("verdict", dir, results, "final", "grok").ok, cli("verdict", dir, results, "final", "grok").tree], [true, TREE]);
});

test("narrow: a final round whose aarch64 job died isn't a combination failure", () => {
  const two = [{ name: "grok", files: [], from: "1", to: "2" }, { name: "codex", files: [], from: "1", to: "2" }];
  result(tmp, "final", "x86_64-linux", true);
  writeFileSync(join(tmp, "tree-final-x86_64-linux.txt"), TREE);
  const v = narrow.verdict(two, tmp, "final", ["grok"]);
  assert.equal(v.ok, false);
  assert.deepEqual(v.observations.map((o) => o.kind), ["update-failed"]);
  assert.match(v.observations[0].detail, /no result for aarch64-linux/);
  // A real failure in the final round is still a combination failure.
  both(tmp, "final", false);
  assert.deepEqual(narrow.verdict(two, tmp, "final", ["grok", "codex"]).observations.map((o) => o.kind), ["combination-failed", "combination-failed"]);
});

test("narrow: a lone update whose aarch64 job died is retried, not held", () => {
  const one = [{ name: "codex", files: [], from: "1", to: "2" }];
  result(tmp, "candidate", "x86_64-linux", true);
  assert.deepEqual(narrow.plan(one, narrow.load(tmp)), ["main"]);
  both(tmp, "main", true);
  const { final, observations } = narrow.decide(one, narrow.load(tmp));
  assert.deepEqual(final, []);
  assert.deepEqual(observations.map((o) => o.kind).sort(), ["env-ok", "update-failed"]);
  assert.deepEqual(issues.heldVersions([]), []);
  // A real failure is still held.
  both(tmp, "candidate", false);
  assert.equal(narrow.decide(one, narrow.load(tmp)).observations[0].kind, "test-failed");
  // And env-broken needs main to have really failed, not just gone missing.
  rmSync(join(tmp, "main-x86_64-linux.json"));
  rmSync(join(tmp, "main-aarch64-linux.json"));
  result(tmp, "main", "x86_64-linux", true);
  assert.ok(!narrow.decide(one, narrow.load(tmp)).observations.some((o) => o.kind === "env-broken"));
});

test("narrow: one input failing while the rest publish", () => {
  both(tmp, "main", true); both(tmp, "grok", false); both(tmp, "codex", true);
  const { final, observations } = narrow.decide(inputs, narrow.load(tmp));
  assert.deepEqual(final, ["codex"]);
  assert.ok(observations.some((o) => o.kind === "test-failed" && o.package === "grok" && o.version === "2"));
  assert.ok(observations.some((o) => o.kind === "env-ok"));
});

test("narrow: main broken but the fix still gets through", () => {
  both(tmp, "main", false); both(tmp, "grok", false); both(tmp, "codex", true);
  const { final, observations } = narrow.decide(inputs, narrow.load(tmp));
  assert.deepEqual(final, ["codex"]);
  assert.ok(!observations.some((o) => o.kind === "env-broken"));
});

test("narrow: env-broken never while a change has no result", () => {
  both(tmp, "main", false); both(tmp, "grok", false);
  result(tmp, "codex", "x86_64-linux", true); // aarch64 never reported: no result yet
  const { observations } = narrow.decide(inputs, narrow.load(tmp));
  assert.ok(!observations.some((o) => o.kind === "env-broken"));
  assert.ok(observations.some((o) => o.kind === "update-failed"));
});

test("narrow: a set that passed with a tree file missing or different publishes nothing and holds nothing", () => {
  for (const set of ["candidate", "final"]) {
    both(tmp, set, true);
    rmSync(join(tmp, `tree-${set}-aarch64-linux.txt`));
    let v = narrow.verdict(inputs, tmp, set, ["grok", "codex"]);
    assert.equal(v.ok, false, `${set}: one tree file`);
    assert.deepEqual(v.observations.map((o) => o.kind), ["update-failed"], set);
    writeFileSync(join(tmp, `tree-${set}-aarch64-linux.txt`), `${"b".repeat(40)}\n`);
    v = narrow.verdict(inputs, tmp, set, ["grok", "codex"]);
    assert.deepEqual([v.ok, v.observations.map((o) => o.kind)], [false, ["update-failed"]], `${set}: different trees`);
    assert.match(v.observations[0].detail, /tree files differ or one is missing/);
  }
  // A final set whose tests failed is still a combination failure.
  both(tmp, "final", false);
  assert.deepEqual(narrow.verdict(inputs, tmp, "final", ["grok", "codex"]).observations.map((o) => o.kind), ["combination-failed", "combination-failed"]);
});

test("verdict: malformed tree files prevent publication without holding versions", () => {
  for (const [set, passed] of [["candidate", true], ["final", true], ["final", false]] as const) {
    both(tmp, set, passed);
    for (const invalid of ["", "a".repeat(39), "a".repeat(64), TREE.toUpperCase(), ` ${TREE}`, `${TREE}\n`, `${TREE.slice(0, -1)}g`]) {
      for (const system of SYSTEMS) writeFileSync(join(tmp, `tree-${set}-${system}.txt`), `${invalid}\n`);
      const v = narrow.verdict(inputs, tmp, set, ["grok", "codex"]);
      assert.deepEqual([v.ok, v.tree], [false, null], JSON.stringify(invalid));
      assert.deepEqual(v.observations.map((o) => [o.kind, o.version]), [["update-failed", null]]);
      assert.match(v.observations[0].detail, /can't be published/);
    }
  }
});

test("narrow: everything broken is env-broken", () => {
  for (const s of ["main", "grok", "codex"]) both(tmp, s, false);
  const { final, observations } = narrow.decide(inputs, narrow.load(tmp));
  assert.deepEqual([final, observations.map((o) => o.kind)], [[], ["env-broken"]]);
});

test("narrow: a single input isn't tested alone again", () => {
  both(tmp, "candidate", false);
  assert.deepEqual(narrow.plan([inputs[0]], narrow.load(tmp)), ["main"]);
  both(tmp, "main", true);
  const { final, observations } = narrow.decide([inputs[0]], narrow.load(tmp));
  assert.deepEqual(final, []);
  assert.ok(observations.some((o) => o.kind === "test-failed" && o.package === "grok"));
});

test("verdict: a passing set gives test-passed per input", () => {
  both(tmp, "candidate", true);
  const v = narrow.verdict(inputs, tmp, "candidate", ["grok", "codex"]);
  assert.deepEqual([v.ok, v.tree], [true, TREE]);
  assert.deepEqual(v.observations.filter((o) => o.package).map((o) => [o.kind, o.package]).sort(), [["test-passed", "codex"], ["test-passed", "grok"]]);
});

test("verdict: a failed final holds each input", () => {
  both(tmp, "final", false);
  const v = narrow.verdict(inputs, tmp, "final", ["grok", "codex"]);
  assert.equal(v.ok, false);
  assert.deepEqual(v.observations.map((o) => [o.kind, o.package, o.version]).sort(), [["combination-failed", "codex", "3"], ["combination-failed", "grok", "2"]]);
});

test("verdict: systems that tested different trees are refused", () => {
  result(tmp, "candidate", "x86_64-linux", true, TREE);
  result(tmp, "candidate", "aarch64-linux", true, "b".repeat(40));
  assert.equal(narrow.verdict(inputs, tmp, "candidate", ["grok", "codex"]).ok, false);
});

test("narrow: the command line the workflow reads", () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const results = join(tmp, "results");
  mkdirSync(results);
  const script = join(import.meta.dirname, "..", "scripts", "ci", "narrow.ts");
  const plan = () => execFileSync(process.execPath, [script, "plan", dir, results], { encoding: "utf8" }).trim();
  both(results, "candidate", true);
  assert.equal(plan(), "failed=false");
  both(results, "candidate", false);
  assert.equal(plan(), 'failed=true\nsets=["main"]\nstable-sets=["main"]');
});

test("verdict: a passing final candidate also shows the environment works", () => {
  both(tmp, "final", true);
  const v = narrow.verdict(inputs, tmp, "final", ["grok"]);
  assert.ok(v.ok);
  assert.ok(v.observations.some((o) => o.kind === "env-ok"));
});
