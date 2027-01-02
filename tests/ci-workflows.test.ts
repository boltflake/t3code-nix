// CI workflow wiring, branch-only checks and the Dependabot action allowlist.
import { test } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { execFileSync, spawnSync } from "node:child_process";
import { UPDATE_JOBS } from "../scripts/ci/gh.ts";
import { BRANCH_ONLY, checkNames } from "../scripts/ci/test.ts";
import * as issues from "../scripts/ci/issues.ts";
import * as narrow from "../scripts/ci/narrow.ts";
import { SCHEDULED } from "../scripts/ci/reconcile.ts";
import { obs } from "../scripts/update.ts";
import { SYSTEMS } from "../scripts/lib/util.ts";
import { both, inputs, tmp, useCiFixtures } from "./ci-helpers.ts";

useCiFixtures();

test("workflows: afterPublish notes are written only after publish and ci.yml runs test.ts directly", () => {
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  const step = wf.slice(wf.indexOf("- name: Notes for after the publish"));
  assert.ok(wf.indexOf("- name: Notes for after the publish") > wf.indexOf("node scripts/ci/publish.ts"), "after publish");
  assert.match(step, /^- name: Notes for after the publish\n\s+if: steps\.publish\.outcome == 'success' && \(steps\.publish\.outputs\.published != '' \|\| inputs\.dry_run\)\n\s+run: \|\n\s+jq '\{observations: \.afterPublish\}' "\$RUNNER_TEMP\/obs\/observations-verdict\.json" > "\$RUNNER_TEMP\/obs\/observations-after-publish\.json"/);
  const ci = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "ci.yml"), "utf8");
  assert.match(ci, /DESKTOP: \$\{\{ matrix\.part == 'desktop' && '--desktop' \|\| '' \}\}\n\s+run: \|\n\s+PATH="\$\{DESKTOP_TOOLS_PATH:\+\$DESKTOP_TOOLS_PATH:\}\$PATH" \\\n\s+node scripts\/ci\/test\.ts branch \$\{\{ matrix\.system \}\} results \$\{DESKTOP:\+"\$DESKTOP"\} --part=\$\{\{ matrix\.part \}\}\n/);
  both(tmp, "final", true);
  assert.deepEqual(narrow.verdict(inputs, tmp, "final", ["grok"]).afterPublish, []);
});

test("workflow: resolve has Nix for update.ts's bump, which runs after the first pass (no bump step of its own)", () => {
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  const resolve = wf.slice(wf.indexOf("\n  resolve:\n") + 1).split(/\n  [a-z-]+:\n/)[0];
  const nix = resolve.indexOf("uses: cachix/install-nix-action@"), step = resolve.indexOf("- name: Resolve upstream versions");
  assert.ok(nix >= 0 && nix < step, "Nix is installed before the resolve step");
  assert.doesNotMatch(resolve, /^\s*(- )?(run: )?nix flake update/m, "the bump is update.ts's, after its first pass");
  assert.match(resolve.slice(step), /NIX_CONFIG: access-tokens = github\.com=\$\{\{ github\.token \}\}/);
  assert.match(resolve.slice(step), /node scripts\/update\.ts --write/);
  const src = readFileSync(join(import.meta.dirname, "..", "scripts", "update.ts"), "utf8");
  const first = src.indexOf("await resolveAll(report, wanted, held, false);"), bump = src.indexOf("await maybeBump(report, held, new Date(), undefined, startedAt);"),
    retry = src.indexOf("const retry = retryNames(report, nixpkgsBump(lock.head, lock.work, held));");
  assert.ok(first >= 0 && first < bump && bump < retry, "bump decided after the first pass, before the retry check");
  assert.match(src, /if \(args\.write && !args\.only\) \{/);
  assert.ok(src.indexOf("const startedAt = Date.now();") < first, "the bump's deadline counts from update.ts's start");
  assert.match(resolve, /\n    timeout-minutes: 57\n/);
});

test("workflow: resolve records the Electron each tree runs, after make and before the upload, never failing the run", () => {
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  const resolve = wf.slice(wf.indexOf("\n  resolve:\n") + 1).split(/\n  [a-z-]+:\n/)[0];
  const make = resolve.indexOf("candidate.ts make"), step = resolve.indexOf("- name: The Electron each tree runs"), upload = resolve.indexOf("id: candidate-artifact");
  assert.ok(make >= 0 && make < step && step < upload, "after the candidate is made, before it's uploaded");
  const body = resolve.slice(step, upload);
  assert.match(body, /if: steps\.candidate\.outputs\.desktop != ''\n/);
  assert.match(body, /continue-on-error: true\n/);
  assert.match(body, /timeout-minutes: 12\n/);
  assert.match(body, /NIX_CONFIG: access-tokens = github\.com=\$\{\{ github\.token \}\}/);
  assert.match(body, /run: node scripts\/ci\/electron-runtime\.ts table "\$RUNNER_TEMP\/candidate" >> "\$GITHUB_STEP_SUMMARY"\n/);
  // The script's own budget fits the step's limit.
  const src = readFileSync(join(import.meta.dirname, "..", "scripts", "ci", "electron-runtime.ts"), "utf8");
  assert.match(src, /budgetMs = 10 \* 60e3/);
});

test("dependabot: one entry and two groups (tested allowlist + manual catch-all) cover every workflow and composite action", async () => {
  const { ALLOWED_ACTIONS } = await import("../scripts/ci/automerge.ts");
  const root = join(import.meta.dirname, "..");
  const cfg = readFileSync(join(root, ".github", "dependabot.yml"), "utf8").replace(/^\s*#.*$/gm, "");
  // Entries are the `updates:` list items, whatever key comes first.
  assert.equal(cfg.match(/^  - /gm)?.length, 1, "one update entry");
  assert.equal(cfg.match(/package-ecosystem:/g)?.length, 1, "one ecosystem");
  assert.match(cfg, /- package-ecosystem: github-actions\n/);
  const block = cfg.match(/\n    directories:\n((?:      - .*\n)+)/);
  assert.ok(block, "a directories list");
  const listed = block[1].trim().split("\n").map((l) => l.replace(/^\s*- /, "").trim()).sort();
  // Every directory holding action.yml or action.yaml, as the unit check finds them.
  const actions: string[] = [];
  const walk = (dir: string) => {
    for (const e of readdirSync(join(root, dir), { withFileTypes: true })) {
      if (e.isDirectory()) walk(join(dir, e.name));
      else if (e.name === "action.yml" || e.name === "action.yaml") actions.push("/" + dir);
    }
  };
  walk(join(".github", "actions"));
  assert.ok(actions.length > 0, "composite actions found");
  assert.deepEqual(listed, ["/", ...actions].sort());
  assert.match(cfg, /\n    cooldown:\n      default-days: 7\n/);
  // Two groups in order: `tested` (minor/patch of ALLOWED_ACTIONS) before the
  // `actions` catch-all so automergeable bumps aren't mixed with manual ones.
  const parsed = JSON.parse(execFileSync("yq", ["-o=json", ".", join(root, ".github", "dependabot.yml")], { encoding: "utf8" }));
  const groups = parsed.updates[0].groups;
  assert.deepEqual(Object.keys(groups), ["tested", "actions"]);
  assert.deepEqual(groups.tested, { patterns: [...ALLOWED_ACTIONS], "update-types": ["minor", "patch"] });
  assert.deepEqual(groups.actions, { patterns: ["*"] });
  // Every allowlisted action is actually exercised by ci.yml (directly, or in
  // ./.github/actions/setup on its nix: false path, which one-commit runs),
  // and every workflow/composite action pins each allowlisted action to that
  // exact same SHA (parsed as YAML so quoted and unquoted `uses:` both count).
  const ci = readFileSync(join(root, ".github", "workflows", "ci.yml"), "utf8");
  const oneCommit = ci.slice(ci.indexOf("\n  one-commit:\n") + 1).split(/\n\n  (?=[#a-z])/)[0];
  assert.match(oneCommit, /uses: \.\/\.github\/actions\/setup\n\s+with:\n\s+nix: false\n/, "one-commit exercises setup's non-Nix path");
  assert.match(oneCommit, /node-version:/, "one-commit verifies setup-node's Node major");
  const usesInYaml = (rel: string): string[] => {
    const doc = JSON.parse(execFileSync("yq", ["-o=json", ".", join(root, rel)], { encoding: "utf8" }));
    const steps: any[] = [
      ...Object.values(doc?.jobs ?? {}).flatMap((j: any) => (Array.isArray(j?.steps) ? j.steps : [])),
      ...(Array.isArray(doc?.runs?.steps) ? doc.runs.steps : []),
    ];
    return steps.map((s) => s?.uses).filter((u): u is string => typeof u === "string");
  };
  const refsOf = (uses: string[], action: string) =>
    uses.filter((u) => u.startsWith(`${action}@`)).map((u) => u.slice(action.length + 1));
  const ciUses = usesInYaml(".github/workflows/ci.yml");
  const setupUses = usesInYaml(".github/actions/setup/action.yml");
  const allActionFiles = [
    ...readdirSync(join(root, ".github", "workflows")).filter((f) => /\.ya?ml$/.test(f)).map((f) => join(".github", "workflows", f)),
    ...actions.map((d) => join(d.slice(1), existsSync(join(root, d.slice(1), "action.yml")) ? "action.yml" : "action.yaml")),
  ];
  const fileUses = new Map(allActionFiles.map((rel) => [rel, usesInYaml(rel)]));
  for (const action of ALLOWED_ACTIONS) {
    const ciRefs = [...new Set(refsOf(action === "actions/setup-node" ? setupUses : ciUses, action))];
    assert.equal(ciRefs.length, 1, `ci.yml exercises ${action} at one pinned SHA`);
    for (const [rel, uses] of fileUses) {
      for (const ref of refsOf(uses, action)) assert.equal(ref, ciRefs[0], `${rel}: ${action} matches ci.yml's SHA`);
    }
  }
});

// Each workflow as parsed YAML (yq, in the unit check's inputs), so a test
// reads its jobs and steps however they're written.
const workflowDir = join(import.meta.dirname, "..", ".github", "workflows");
function workflow(file: string) {
  let json: string;
  try {
    json = execFileSync("yq", ["-o=json", ".", join(workflowDir, file)], { encoding: "utf8" });
  } catch (e: any) {
    throw new Error(`yq couldn't read ${file} (the unit check has it): ${e.message}`);
  }
  try {
    return JSON.parse(json);
  } catch (e: any) {
    throw new Error(`${file}: not one YAML document: ${e.message}`);
  }
}

function workflows(): [string, any][] {
  const files = readdirSync(workflowDir).filter((f) => /\.ya?ml$/.test(f)).sort();
  assert.ok(files.length > 0, "workflows found");
  return files.map((f) => [f, workflow(f)]);
}

test("workflow: the one-commit gate accepts exactly one commit above main", () => {
  const step = workflow("ci.yml").jobs["one-commit"].steps.find((s: any) => s.name === "Exactly one commit on top of main");
  assert.equal(typeof step?.run, "string", "ci.yml is missing the one-commit gate script");
  const dir = mkdtempSync(join(tmpdir(), "one-commit-"));
  try {
    writeFileSync(join(dir, "git"), `#!/bin/sh
case "$*" in
  "rev-list --count origin/main..HEAD") echo "$AHEAD" ;;
  "merge-base origin/main HEAD" | "rev-parse origin/main") echo base ;;
  *) echo "unexpected git arguments: $*" >&2; exit 2 ;;
esac
`, { mode: 0o755 });
    const counts = [0, 1, 2];
    const results = counts.map((count) => {
      const run = spawnSync("bash", ["--noprofile", "--norc", "-e", "-c", step.run], {
        cwd: dir, env: { PATH: `${dir}:${process.env.PATH}`, HOME: dir, AHEAD: String(count) },
        encoding: "utf8", timeout: 30_000,
      });
      assert.ifError(run.error);
      return run;
    });
    assert.deepEqual(results.map((r) => r.status), [1, 0, 1], "one-commit gate must refuse 0 and 2 commits and accept 1");
    for (const [index, count] of counts.entries()) {
      if (count !== 1) assert.ok(results[index].stdout.includes(`squash to one commit (found ${count})`), `one-commit gate did not explain its refusal of ${count} commits`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("workflow: update can post tested and only real cache runs authenticate with Cachix", () => {
  const jobs = workflow("update.yml").jobs;
  assert.equal(jobs.publish.permissions?.statuses, "write", "update.yml's publish job needs statuses: write to post tested");
  const cachix = jobs.cache.steps.find((s: any) => s.uses?.startsWith("cachix/cachix-action@"));
  assert.equal(cachix?.if, "${{ !inputs.dry_run }}", "the Cachix action must run on real updates and skip dry runs");
});

test("workflow: the cache job can push without adding its destination as a substituter", () => {
  const cache = workflow("update.yml").jobs.cache;
  const cachix = cache.steps.find((s: any) => s.uses?.startsWith("cachix/cachix-action@"));
  assert.equal(cachix.with.skipAddingSubstituter, true);
  assert.equal(cachix.with.authToken, "${{ secrets.CACHIX_AUTH_TOKEN }}");
  assert.equal(cachix.with.skipPush, true);
  const push = cache.steps.find((s: any) => s.run?.includes("node scripts/ci/cache.ts"));
  assert.equal(cachix.with.name, push.env.CACHIX_CACHE);
});

test("workflows: every scheduled workflow is in reconcile's SCHEDULED", () => {
  const scheduled = workflows().filter(([, wf]) => wf?.on?.schedule).map(([f]) => f);
  assert.ok(scheduled.length > 0);
  assert.deepEqual(SCHEDULED.map(([w]) => w).sort(), scheduled.sort());
});

test("workflow: a hanging test fails its step, below the job's limit (a cancelled job isn't narrowed)", () => {
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  // A hung build fails at the daemon's timeout. Up to two waves of hung
  // builds (max-jobs = auto: four, the runners' CPU count) in each of
  // test.ts's two passes stay inside every test step's limit, with 20 minutes
  // left for evaluation and the rest.
  const setup = readFileSync(join(import.meta.dirname, "..", ".github", "actions", "setup", "action.yml"), "utf8");
  const timeout = Number(/extra_nix_config: \|\n\s+timeout = (\d+)\n/.exec(setup)?.[1]);
  assert.ok(timeout > 0, "a nix timeout");
  for (const [job, step] of [["test", "Test the candidate"], ["narrow", "Test ${{ matrix.set }} alone"], ["final", "Test the final candidate"]]) {
    const body = wf.slice(wf.indexOf(`\n  ${job}:\n`) + 1).split(/\n  [a-z-]+:\n/)[0];
    const jobLimit = Number(/\n    timeout-minutes: (\d+)/.exec(body)?.[1]);
    const stepLimit = Number(new RegExp(`- name: ${step.replace(/[$.{}\\]/g, "\\$&")}\n(?:\\s+#.*\n)*\\s+timeout-minutes: (\\d+)`).exec(body)?.[1]);
    // Every step limit in the job (the test step and the NixOS-stable step),
    // with 20 minutes left for setup and the uploads.
    const steps = [...body.matchAll(/\n {8}timeout-minutes: (\d+)/g)].map((m) => Number(m[1]));
    const sum = steps.reduce((a, b) => a + b, 0);
    assert.ok(steps.length >= 2, `${job}: the test and NixOS-stable steps have limits`);
    assert.ok(stepLimit > 0 && jobLimit - sum >= 20, `${job}: steps ${steps.join("+")}, job ${jobLimit}`);
    assert.ok(4 * timeout <= (stepLimit - 20) * 60, `${job}: nix timeout ${timeout} s against a ${stepLimit}-minute step`);
  }
  assert.match(wf, /narrow-plan:\n.*\n    if: always\(\) && needs\.resolve\.outputs\.inputs != '' && needs\.test\.result != 'cancelled'/);
});

test("workflows: stale-run bailout, fallback never reopens, and landed.yml dispatches on main push", () => {
  const update = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  assert.ok(!update.includes("gh issue reopen"), "fallback never reopens closed issues");
  assert.ok(update.includes("gh issue list --label t3code-nix --state open"), "fallback looks up open issues only");
  // narrow-plan exposes `moved`, narrow & decide bail out on it.
  assert.ok(update.includes("moved: ${{ steps.moved.outputs.moved }}"));
  assert.ok(update.includes("&& needs.narrow-plan.outputs.moved != 'true'"));
  // reconcile runs its repairs before checking moved (so a failed dispatch
  // cannot skip repairs), guards dispatch with !cancelled(), and wires MOVED into issues.
  const rec = update.slice(update.indexOf("\n  reconcile:\n"), update.indexOf("\n  issues:\n"));
  assert.ok(rec.indexOf("scripts/ci/reconcile.ts") > 0 && rec.indexOf("scripts/ci/reconcile.ts") < rec.indexOf("scripts/ci/moved.ts"));
  assert.ok(rec.indexOf("scripts/ci/moved.ts") < rec.indexOf("actions/upload-artifact"));
  assert.ok(rec.includes("if: ${{ !cancelled() && needs.resolve.outputs.inputs != '' && needs.publish.outputs.published == '' }}"));
  const iss = update.slice(update.indexOf("\n  issues:\n"));
  assert.ok(iss.includes("MOVED: ${{ needs.narrow-plan.outputs.moved == 'true' || needs.reconcile.outputs.moved == 'true' }}"));
  assert.ok(iss.includes("flags+=(--moved)"));

  const landedEntry = workflows().find(([f]) => f === "landed.yml");
  assert.ok(landedEntry, "landed.yml exists");
  const landed = landedEntry[1];
  assert.deepEqual(landed.on.push, { branches: ["main"] });
  assert.equal(landed.concurrency["cancel-in-progress"], false);
  assert.deepEqual(landed.permissions, { contents: "read" });
  assert.equal(landed.jobs.dispatch.if, "vars.UPDATES == 'true'");
  assert.deepEqual(landed.jobs.dispatch.permissions, { actions: "write" });
  assert.equal(landed.jobs.dispatch.steps.length, 1);
  assert.ok(!landed.jobs.dispatch.steps[0].uses, "no checkout needed");
  assert.equal(landed.jobs.dispatch.steps[0].run.trim(), 'gh workflow run update.yml --repo "$GITHUB_REPOSITORY" --ref main');
});

test("workflow: the issues fallback matches the open issue by its metadata key", () => {
  const step = workflow("update.yml").jobs.issues.steps.find((s: any) => s.name === "Fallback if applying observations failed");
  assert.equal(step.if, "failure()");
  const dir = mkdtempSync(join(tmp, "issues-fallback-"));
  const gh = join(dir, "gh");
  writeFileSync(gh, String.raw`#!/bin/sh
set -e
case "$1 $2" in
  'issue list')
    case " $* " in *' --state open '*) ;; *) exit 1 ;; esac
    while [ "$#" -gt 0 ]; do
      if [ "$1" = --jq ]; then printf '%s\n' "$ISSUES" | jq -r "$2"; exit; fi
      shift
    done
    printf '%s\n' "$ISSUES"
    ;;
  'issue comment') printf 'comment %s\n' "$3" ;;
  'issue create') echo create ;;
  *) exit 1 ;;
esac
`, { mode: 0o755 });
  const run = (issues: { number: number; body: string | null }[], dryRun = false) =>
    execFileSync("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", step.run], { cwd: dir, timeout: 30_000, encoding: "utf8",
      env: { PATH: `${dir}:${process.env.PATH}`, RUNNER_TEMP: dir, RUN_URL: "https://run", DRY_RUN: String(dryRun), ISSUES: JSON.stringify(issues) } }).trim();
  const key = "update-failed/issues-job/-";
  const marker = (key: string, detail = "") => `<!-- t3code-nix: ${JSON.stringify({ key, version: null, detail })} -->`;
  const other = [
    { number: 1, body: `See ${key}` },
    { number: 2, body: marker("update-failed/-/-", key) },
    { number: 3, body: marker(`${key}more`) },
    { number: 4, body: `<!-- t3code-nix: { invalid ${key} } -->` },
  ];
  assert.equal(run([...other, { number: 6, body: marker(key) }]), "comment 6");
  assert.equal(run([...other, { number: 5, body: null }]), "create");
  assert.equal(run(other, true), "");
  assert.deepEqual(JSON.parse(readFileSync(join(dir, "dry-run", "fallback.json"), "utf8")), [{ action: "upsert_issue", key }]);
});

test("update: a release during a run waits for it; the run isn't restarted", () => {
  const root = join(import.meta.dirname, "..");
  const wf = readFileSync(join(root, ".github", "workflows", "update.yml"), "utf8");
  // A dispatch arriving during a real run waits in the same group; nothing
  // in the workflow cancels the run going.
  assert.ok(wf.includes("format('update-dry-{0}', github.ref) || 'update' }}"), "real runs share `update`");
  const cancels = [...wf.matchAll(/cancel-in-progress: *(\S+)/g)].map((m) => m[1]);
  assert.ok(cancels.length >= 3);
  assert.deepEqual([...new Set(cancels)], ["false"]);
  // Upstream is read once, in resolve; every later job tests and publishes
  // that candidate, so a release mid-run waits for the next run.
  const reads = [...wf.matchAll(/node scripts\/update\.ts/g)];
  assert.equal(reads.length, 1);
  assert.ok(reads[0].index! < wf.indexOf("\n  test:\n"), "in resolve");
  // Nor does anything else cancel or re-run a run: no workflow step, action,
  // script or the watcher calls `gh run cancel|rerun` or the API's
  // cancel, force-cancel or rerun endpoints.
  const walk = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? walk(join(d, e.name)) : /\.(ts|ya?ml|sh|js)$/.test(e.name) ? [join(d, e.name)] : []);
  const files = [".github", "scripts", "shared", "watcher/src"].flatMap((d) => walk(join(root, d)));
  for (const f of ["gh.ts", "watcher.ts", "update.yml", "action.yml"]) assert.ok(files.some((x) => x.endsWith(f)), f);
  const restart = /gh\s+run\s+(cancel|rerun)|\/(force-)?cancel\b|\/rerun|rerun-failed-jobs/;
  for (const f of files) assert.doesNotMatch(readFileSync(f, "utf8"), restart, f);
  // Branch CI alone replaces its own runs: it never runs on main, in a group
  // per branch.
  for (const f of files.filter((x) => !x.endsWith("workflows/ci.yml"))) {
    assert.doesNotMatch(readFileSync(f, "utf8"), /cancel-in-progress: *true/, f);
  }
  assert.match(readFileSync(join(root, ".github", "workflows", "ci.yml"), "utf8"), /branches-ignore: \[main/);
  assert.match("gh run cancel 1", restart);
  assert.match("`/repos/o/r/actions/runs/${id}/rerun-failed-jobs`", restart);
  assert.doesNotMatch("await res.body?.cancel();", restart);
});

test("workflows: pages.yml finds the live site on every kind of run", () => {
  // A scheduled run's event has no repository; GITHUB_REPOSITORY is always set.
  const pages = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "pages.yml"), "utf8");
  assert.ok(!pages.includes("github.event.repository"), "nothing read from the event's repository");
  assert.ok(pages.includes('${GITHUB_REPOSITORY#*/}/status.json'));
});

test("workflows: health's run lookups find update.yml's jobs by name", () => {
  const update = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  const jobs = update.slice(update.indexOf("\njobs:\n"));
  for (const id of Object.values(UPDATE_JOBS)) {
    const at = jobs.indexOf(`\n  ${id}:\n`);
    assert.ok(at >= 0, `update.yml has a ${id} job`);
    const next = jobs.slice(at + 1).search(/\n  [a-z][a-z0-9-]*:\n/);
    const block = jobs.slice(at, next < 0 ? undefined : at + 1 + next);
    assert.ok(!/\n    name:/.test(block), `the ${id} job has no name: (GitHub would list it by that instead)`);
  }
});

test("test.ts: formatting and linting are for branch CI only, never a candidate", () => {
  // Every branch-only name has a definition in a check file.
  const checksDir = join(import.meta.dirname, "..", "lib", "checks");
  const checksNix = readdirSync(checksDir, { recursive: true, withFileTypes: true })
    .filter((file) => file.isFile() && file.name.endsWith(".nix"))
    .map((file) => readFileSync(join(file.parentPath, file.name), "utf8"));
  for (const name of BRANCH_ONLY) {
    const definition = new RegExp(`\\n  ${name} =\\n`);
    assert.ok(checksNix.some((source) => definition.test(source)), `${name} is a check`);
  }
  assert.deepEqual([...BRANCH_ONLY].sort(), ["nix-format", "nix-lint"]);
  const all = ["unit", "nix-format", "nix-lint", "t3-smoke"];
  assert.deepEqual(checkNames(all, "branch"), ["nix-format", "nix-lint", "t3-smoke", "unit"]);
  for (const set of ["candidate", "final", "set-1"]) assert.deepEqual(checkNames(all, set), ["t3-smoke", "unit"]);
});

test("workflows: one queue of real update runs, no separate retry run", () => {
  const read = (f: string) => readFileSync(join(import.meta.dirname, "..", ".github", "workflows", f), "utf8");
  const update = read("update.yml"), health = read("health.yml");
  for (const [name, text] of [["update.yml", update], ["health.yml", health]]) {
    assert.ok(!/retry.held|update-retry/i.test(text), `${name} has no retry run left`);
  }
  assert.ok(update.includes("if: always() && needs.resolve.result != 'skipped' && (inputs.dry_run || github.ref == 'refs/heads/main') && (needs.resolve.result"),
    "a real run on a branch never writes issues, nor a run before updates are on");
  // Real runs only once UPDATES is on; dry runs always. The backstop waits too.
  assert.ok(update.includes("  resolve:\n    if: inputs.dry_run || vars.UPDATES == 'true'\n"), "resolve is gated");
  assert.ok(health.includes("  dispatch:\n    if: vars.UPDATES == 'true'\n"), "the backstop is gated");
  // Its issue job runs only once UPDATES is on and WATCHER_URL is set.
  assert.ok(health.includes("  issues:\n    if: >-\n      github.ref == 'refs/heads/main'\n      && vars.UPDATES == 'true' && vars.WATCHER_URL != ''\n"), "and its issues");
  assert.ok(health.includes("      - name: Read the watcher's health\n        id: watcher\n        if: vars.UPDATES == 'true' && vars.WATCHER_URL != ''\n"), "the watcher's read");
  assert.ok(health.includes('          if [ "$WATCHER_READ" = success ]; then\n            obs="$RUNNER_TEMP/observations-health.json"\n            node scripts/ci/health.ts'), "and its lag issues, only after a read that ran");
  assert.ok(health.includes("          WATCHER_READ: ${{ steps.watcher.outcome }}\n"));
  assert.ok(read("deploy-watcher.yml").includes("    if: github.ref == 'refs/heads/main' && "), "the watcher deploys only from main");
  // A branch's runs (dry, or real by mistake) never join main's queue.
  assert.ok(update.includes("group: ${{ (inputs.dry_run || github.ref != 'refs/heads/main') && format('update-dry-{0}', github.ref) || 'update' }}"));
  assert.ok(health.includes('gh workflow run update.yml --repo "$GITHUB_REPOSITORY" --ref main\n'), "a plain dispatch");
  assert.ok(update.includes('candidate.ts make "$RUNNER_TEMP/candidate" "$RUNNER_TEMP/obs/observations-candidate.json"'),
    "held inputs the candidate leaves out are reported with the run's observations");
  assert.ok(update.indexOf("observations-candidate.json") < update.indexOf("id: obs-artifact"), "before they're uploaded");
  for (const step of ["- name: Resolve upstream versions", "- id: candidate"]) {
    const at = update.indexOf(step);
    assert.ok(at > 0 && update.slice(at, update.indexOf("run:", at)).includes("HELD_JSON: ${{ runner.temp }}/held.json"), `${step} reads the holds`);
  }
});

test("workflow: cache observations are downloaded by the upload ID of each system", () => {
  const jobs = workflow("update.yml").jobs;
  const upload = jobs.cache.steps.find((s: any) => s.uses?.startsWith("actions/upload-artifact@"));
  assert.equal(upload.id, "obs-artifact");
  for (const system of SYSTEMS) {
    const output = `obs-artifact-${system}`;
    const id = `needs.cache.outputs.${output}`;
    assert.equal(jobs.cache.outputs[output], `\${{ matrix.system == '${system}' && steps.obs-artifact.outputs.artifact-id || '' }}`);
    const download = jobs.issues.steps.find((s: any) => s.with?.path === `\${{ runner.temp }}/obs-cache/${system}`);
    assert.ok(download.uses.startsWith("actions/download-artifact@"));
    assert.equal(download.if, `${id} != ''`);
    assert.equal(download.with["artifact-ids"], `\${{ ${id} }}`);
  }
  assert.ok(jobs.issues.steps.every((s: any) => !s.with?.pattern));
});

test("workflow: the issues step reports a cache job that ended early per system, other failures as the run's", () => {
  const step = workflow("update.yml").jobs.issues.steps.find((s: any) => s.name === "Apply observations");
  assert.equal(step.env.NEEDS, "${{ toJSON(needs) }}");
  const script = step.run;
  assert.match(script, /node scripts\/ci\/issues\.ts/);
  /** The step run with these job results and cache files: the flags and the
   * observations issues.ts would get. */
  const run = (results: Record<string, string>, cache: Record<string, string> = {}) => {
    const dir = mkdtempSync(join(tmp, "issues-step-"));
    for (const d of ["bin", "obs", "obs-cache", "dry-run", ...SYSTEMS.map((s) => `obs-cache/${s}`)]) mkdirSync(join(dir, d));
    for (const [name, text] of Object.entries(cache)) writeFileSync(join(dir, "obs-cache", name), text);
    writeFileSync(join(dir, "bin", "node"), `#!/bin/sh\nprintf '%s\\n' "$@"\n`);
    chmodSync(join(dir, "bin", "node"), 0o755);
    const needs = Object.fromEntries(Object.entries({ resolve: "success", publish: "success", cache: "success", ...results })
      .map(([job, result]) => [job, { result, outputs: { names: "a \"b\"\nc" } }]));
    // As GitHub runs a step (-e, pipefail), with no profile or bashrc.
    execFileSync("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", script], { cwd: dir, timeout: 30_000,
      env: { PATH: `${join(dir, "bin")}:${process.env.PATH}`, RUNNER_TEMP: dir, NEEDS: JSON.stringify(needs), MOVED: "false" } });
    const args = readFileSync(join(dir, "dry-run", "issues.json"), "utf8").trim().split("\n");
    const seen = issues.readObservations(args.filter((a) => a.endsWith(".json")), () => {});
    return { ok: args.includes("--run-ok"), seen: seen.map((o) => `${o.kind}/${o.channel ?? "-"}`).sort() };
  };
  const path = (system: string) => `${system}/observations-cache-${system}.json`;
  const file = (system: string, kind = "cache-ok", channel = system) =>
    ({ [path(system)]: JSON.stringify({ observations: [obs(kind, null, null, "", channel)] }) });
  const [x86, arm] = SYSTEMS;
  assert.deepEqual(run({}, { ...file(x86), ...file(arm) }), { ok: true, seen: [`cache-ok/${arm}`, `cache-ok/${x86}`] });
  assert.deepEqual(run({ cache: "skipped" }), { ok: true, seen: [] }, "nothing published");
  // Crashed (an empty file) or never started (none): that system's own.
  assert.deepEqual(run({ cache: "failure" }, { [path(x86)]: "", ...file(arm) }),
    { ok: false, seen: [`cache-ok/${arm}`, `update-failed/${x86}`] });
  assert.deepEqual(run({ cache: "failure" }, { ...file(x86, "cache-ok", arm), ...file(arm, "env-ok") }),
    { ok: false, seen: [`update-failed/${arm}`, `update-failed/${x86}`] });
  assert.deepEqual(run({ cache: "cancelled" }), { ok: false, seen: [`update-failed/${arm}`, `update-failed/${x86}`] });
  // Both reported, and the job failed after: the run's failure.
  assert.deepEqual(run({ cache: "failure" }, { ...file(x86), ...file(arm) }),
    { ok: false, seen: [`cache-ok/${arm}`, `cache-ok/${x86}`, "update-failed/-"] });
  for (const result of ["failure", "cancelled"]) {
    assert.deepEqual(run({ publish: result, cache: "skipped" }), { ok: false, seen: ["update-failed/-"] }, result);
  }
  assert.deepEqual(run({ resolve: "failure", cache: "failure" }, file(x86)),
    { ok: false, seen: ["update-failed/-", `cache-ok/${x86}`, `update-failed/${arm}`].sort() });
});

test("workflow: build jobs require the Nix sandbox and disable fallback", () => {
  const setup = readFileSync(join(workflowDir, "..", "actions", "setup", "action.yml"), "utf8");
  assert.match(setup, /extra_nix_config: \|\n\s+timeout = \d+\n\s+sandbox = true\n\s+sandbox-fallback = false\n/);
});

test("workflows: no job that installs Nix downloads the global flake registry", () => {
  const gh = join(import.meta.dirname, "..", ".github");
  const files = [join(gh, "actions", "setup", "action.yml"),
    ...readdirSync(join(gh, "workflows")).map((f) => join(gh, "workflows", f))];
  let installs = 0;
  for (const f of files) {
    for (const step of readFileSync(f, "utf8").split("uses: cachix/install-nix-action@").slice(1)) {
      installs++;
      assert.match(step.split(/\n\s+- /)[0], /extra_nix_config: \|\n(?: +\S.*\n)*? +flake-registry =(?:\n|$)/, f);
    }
  }
  assert.ok(installs >= 2);
});

test("workflow: branch CI runs the suite and NixOS stable in parts, and `tested` needs every part", async () => {
  const ci = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "ci.yml"), "utf8");
  // A job's text, up to the blank line before the next job (or its comment).
  const jobOf = (name: string) => ci.slice(ci.indexOf(`\n  ${name}:\n`) + 1).split(/\n\n  (?=[#a-z])/)[0];
  const oneCommit = jobOf("one-commit"), test = jobOf("test"), stable = jobOf("stable"), stableNext = jobOf("stable-next"), tested = jobOf("tested");
  const matrix = (body: string) => /\n    strategy:\n[\s\S]*?\n    runs-on: .*\n/.exec(body)?.[0];
  assert.ok(matrix(stable), "stable has a matrix");
  assert.ok(matrix(stableNext), "stable-next has a matrix");
  // one-commit exposes whether the NixOS-stable snapshot is behind, gating stable-next.
  assert.match(oneCommit, /\n    outputs:\n      behind: \$\{\{ steps\.snapshot\.outputs\.behind \}\}\n/);
  assert.match(oneCommit, /run: \|\n\s+behind=\$\(node scripts\/lib\/snapshot\.ts behind\)\n\s+\[ "\$behind" = true \] \|\| \[ "\$behind" = false \] \|\| \{ echo "unexpected behind output: \$behind"; exit 1; \}\n\s+echo "behind=\$behind" >> "\$GITHUB_OUTPUT"(?:\n|$)/);
  // Each job's legs: both systems on their runners, times its script's parts
  // (scripts/lib/parts.ts), and fail-fast off.
  const { TEST_PARTS, STABLE_PARTS } = await import("../scripts/lib/parts.ts");
  const legs = (body: string) => [...(matrix(body) ?? "").matchAll(/- \{ system: (\S+), runner: (\S+), part: (\S+) \}/g)].map((m) => m.slice(1).join(" ")).sort();
  const expected = (parts: readonly string[]) => [["x86_64-linux", "ubuntu-26.04"], ["aarch64-linux", "ubuntu-26.04-arm"]]
    .flatMap(([s, r]) => parts.map((p) => `${s} ${r} ${p}`)).sort();
  assert.deepEqual(legs(test), expected(TEST_PARTS));
  assert.deepEqual(legs(stable), expected(STABLE_PARTS));
  assert.deepEqual(legs(stableNext), expected(STABLE_PARTS));
  for (const job of [test, stable, stableNext]) assert.match(matrix(job) ?? "", /\n      fail-fast: false\n/);
  assert.match(stable, /\n    needs: one-commit\n/);
  assert.match(stableNext, /\n    needs: one-commit\n    if: needs\.one-commit\.outputs\.behind == 'true'\n/);
  // Every build job needs main under the branch's commit (HEAD~1).
  for (const job of [test, stable, stableNext]) assert.match(job, /uses: actions\/checkout@[0-9a-f]{40} # .*\n\s+with:\n\s+fetch-depth: 2\n\s+persist-credentials: false\n/);
  assert.match(test, /uses: \.\/\.github\/actions\/setup\n\s+with:\n\s+userns: true\n\s+desktop-tools: \$\{\{ matrix\.part == 'desktop' \}\}\n/);
  for (const job of [stable, stableNext]) {
    assert.match(job, /uses: \.\/\.github\/actions\/setup\n\s+with:\n\s+userns: true\n/);
    assert.doesNotMatch(job, /desktop-tools/, "stable.ts builds its smokes' tools itself");
  }
  // No Nix store cache in any job: builds start from scratch.
  for (const job of [test, stable, stableNext]) assert.doesNotMatch(job, /cache-nix-action/);
  // Both stable jobs keep their 45m step limit and 20m headroom, and check
  // their result file before uploading.
  for (const [label, job, stepName, group, suffix] of [
    ["stable", stable, "NixOS stable", "stable", ""],
    ["stable-next", stableNext, "NixOS stable-next", "next", "-next"],
  ] as const) {
    const at = (needle: string) => job.indexOf(needle);
    const step = job.slice(at(`- name: ${stepName}`)).split(/\n      - /)[0];
    assert.match(step, new RegExp(`^- name: ${stepName}\\n\\s+timeout-minutes: 45\\n\\s+run: \\|\\n`), label);
    assert.match(step, new RegExp(`\\n\\s+node scripts/ci/stable\\.ts branch \\$\\{\\{ matrix\\.system \\}\\} results --next --branch --parent=HEAD~1 --part=\\$\\{\\{ matrix\\.part \\}\\} --group=${group}\\n`), label);
    const jobLimit = Number(/\n    timeout-minutes: (\d+)/.exec(job)?.[1]);
    const steps = [...job.matchAll(/\n {8}timeout-minutes: (\d+)/g)].map((m) => Number(m[1]));
    assert.ok(steps.length >= 1 && jobLimit - steps.reduce((a, b) => a + b, 0) >= 20, `${label}: steps ${steps.join("+")}, job ${jobLimit}`);
    const guard = job.slice(at("- name: The result was written")).split(/\n      - /)[0];
    assert.equal(guard, `- name: The result was written\n        run: test -s results/stable-branch-\${{ matrix.system }}-\${{ matrix.part }}${suffix}.json`, `${label}: no condition or continue-on-error`);
    assert.ok(at("node scripts/ci/stable.ts") < at("- name: The result was written") && at("- name: The result was written") < at("upload-artifact@"), label);
  }
  for (const [job, name] of [
    [test, "results-${{ matrix.system }}-${{ matrix.part }}"],
    [stable, "results-${{ matrix.system }}-stable-${{ matrix.part }}"],
    [stableNext, "results-${{ matrix.system }}-stable-${{ matrix.part }}-next"],
  ]) {
    const upload = job.slice(job.indexOf("upload-artifact@")).split(/\n      - /)[0];
    assert.match(upload, new RegExp(`\\n\\s+name: ${name.replace(/[$.{}\\]/g, "\\$&")}\\n`));
    assert.match(upload, /if-no-files-found: error\n/);
    assert.match(upload, /if: \$\{\{ !cancelled\(\) \}\}\n/);
    assert.match(upload, /\n\s+path: results\n/);
  }
  assert.doesNotMatch(test, /stable\.ts/, "the default job no longer runs it");
  // The temporary timing pilot's sampler script is gone.
  assert.ok(!existsSync(join(import.meta.dirname, "..", "scripts", "ci", "sample.sh")));
  assert.doesNotMatch(ci, /sample\.sh|sampler/);
  // `test` checks its own result was written before the upload, as `stable` does.
  const written = test.slice(test.indexOf("- name: The result was written")).split(/\n      - /)[0];
  assert.equal(written, "- name: The result was written\n        run: test -s results/branch-${{ matrix.system }}-${{ matrix.part }}.json");
  assert.ok(test.indexOf("node scripts/ci/test.ts") < test.indexOf("- name: The result was written") && test.indexOf("- name: The result was written") < test.indexOf("upload-artifact@"));
  // `tested` needs every job and checks each job's own result as well as the files.
  assert.match(tested, /\n    needs: \[one-commit, test, stable, stable-next\]\n/);
  // The posting step runs whatever happened, with each job's result and the
  // download's outcome (a tolerated download failure is `failure` there).
  const job = workflow("ci.yml").jobs.tested;
  assert.equal(job.permissions?.statuses, "write", "ci.yml's tested job needs statuses: write to post tested");
  const post = job.steps.find((s: any) => s.name === "Post `tested` if the suite passed on both systems");
  assert.ok(post, "ci.yml is missing the tested status step");
  assert.equal(post.if, "always()");
  assert.equal(post["continue-on-error"], undefined, "a failed tested status step must fail the job");
  for (const [key, expr] of Object.entries({
    ONE_COMMIT: "${{ needs.one-commit.result }}", BEHIND: "${{ needs.one-commit.outputs.behind }}",
    TEST: "${{ needs.test.result }}", STABLE: "${{ needs.stable.result }}",
    STABLE_NEXT: "${{ needs.stable-next.result }}", DOWNLOAD: "${{ steps.download.outcome }}",
  })) assert.equal(post.env[key], expr, `the tested step reads ${key}`);
  assert.match(tested, /\[ "\$TEST" = success \] && \[ "\$STABLE" = success \]/);
  assert.match(tested, /\n    if: always\(\)\n/);
  assert.match(tested, /pattern: results-\*\n\s+path: results\n\s+merge-multiple: true\n/);

  // The status script itself, run with each job's result and the files.
  const script = post.run;
  assert.equal(typeof script, "string", "ci.yml is missing the tested status script");
  assert.match(script, /gh api -X POST/);
  const posted = (env: Record<string, string>, files: Record<string, unknown>) => {
    const dir = mkdtempSync(join(tmpdir(), "tested-"));
    try {
      mkdirSync(join(dir, "results")); mkdirSync(join(dir, "bin"));
      for (const [name, body] of Object.entries(files)) writeFileSync(join(dir, "results", name), typeof body === "string" ? body : JSON.stringify(body));
      // Run in the fixture folder, so nothing in the shell code names its path.
      writeFileSync(join(dir, "bin", "gh"), `#!/bin/sh\nprintf '%s\\n' "$@" > posted\nexit "\${GH_EXIT:-0}"\n`);
      chmodSync(join(dir, "bin", "gh"), 0o755);
      let code = 0;
      try {
        // No profile or bashrc, so the machine running the tests can't change
        // what the script sees (a bash given a pipe for stdin may read the
        // user's bashrc otherwise).
        execFileSync("bash", ["--noprofile", "--norc", "-e", "-c", script], { cwd: dir, stdio: "pipe", timeout: 30_000,
          env: { PATH: `${join(dir, "bin")}:${process.env.PATH}`, GITHUB_REPOSITORY: "o/r", SHA: "abc", URL: "u", GH_TOKEN: "t",
            ONE_COMMIT: "success", BEHIND: "false", TEST: "success", STABLE: "success", STABLE_NEXT: "skipped", DOWNLOAD: "success", ...env } });
      } catch (e: any) { code = e.status; }
      const args = existsSync(join(dir, "posted")) ? readFileSync(join(dir, "posted"), "utf8") : "";
      return { code, state: /state=(\w+)/.exec(args)?.[1] };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  };
  const good: Record<string, unknown> = {};
  const goodBehind: Record<string, unknown> = {};
  for (const system of SYSTEMS) {
    for (const part of TEST_PARTS) {
      good[`branch-${system}-${part}.json`] = { passed: true, failed: [] };
      goodBehind[`branch-${system}-${part}.json`] = { passed: true, failed: [] };
    }
    for (const part of STABLE_PARTS) {
      good[`stable-branch-${system}-${part}.json`] = { branch: [], behind: false };
      goodBehind[`stable-branch-${system}-${part}.json`] = { branch: [], behind: true };
      goodBehind[`stable-branch-${system}-${part}-next.json`] = { branch: [], behind: true };
    }
  }
  const without = (obj: Record<string, unknown>, name: string) => Object.fromEntries(Object.entries(obj).filter(([k]) => k !== name));
  assert.deepEqual(posted({}, good), { code: 0, state: "success" });
  assert.deepEqual(posted({ BEHIND: "true", STABLE_NEXT: "success" }, goodBehind), { code: 0, state: "success" });
  assert.deepEqual(posted({ GH_EXIT: "23" }, good), { code: 23, state: "success" },
    "the tested job must fail when posting its successful status fails");
  const failing: Record<string, string>[] = [
    { STABLE: "failure" }, { STABLE: "cancelled" }, { TEST: "failure" }, { ONE_COMMIT: "failure" }, { DOWNLOAD: "failure" },
    { STABLE_NEXT: "failure" }, { STABLE_NEXT: "success" }, { BEHIND: "" }, { BEHIND: "maybe" },
  ];
  for (const env of failing)
    assert.deepEqual(posted(env, good), { code: 1, state: "failure" }, JSON.stringify(env));
  for (const env of [{ BEHIND: "true", STABLE_NEXT: "skipped" }, { BEHIND: "true", STABLE_NEXT: "failure" }, { BEHIND: "true", STABLE_NEXT: "cancelled" }])
    assert.deepEqual(posted(env, goodBehind), { code: 1, state: "failure" }, JSON.stringify(env));
  // The script names every part's file, with the parts of scripts/lib/parts.ts.
  assert.match(script, new RegExp(`for part in ${TEST_PARTS.join(" ")}; do files\\+=`));
  assert.match(script, new RegExp(`for part in ${STABLE_PARTS.join(" ")}; do\\n\\s+stable\\+=`));
  const stray = { ...without(good, "branch-x86_64-linux-rest2.json"), "branch-x86_64-linux-rest3.json": { passed: true, failed: [] } };
  for (const files of [stray, without(good, "stable-branch-aarch64-linux-b.json"), without(good, "branch-x86_64-linux-rest2.json"),
    { ...good, "stable-branch-x86_64-linux-a.json": { branch: ["stable-t3"], behind: false } },
    { ...good, "stable-branch-x86_64-linux-a.json": { branch: [], behind: true } },
    { ...good, "stable-branch-x86_64-linux-a.json": { branch: [] } },
    { ...good, "stable-branch-x86_64-linux-a.json": { branch: [], behind: "false" } },
    { ...good, "branch-x86_64-linux-rest2.json": "" },
    { ...good, "stable-branch-x86_64-linux-b.json": "" },
    // An empty file beside one holding two results: still a file short.
    { ...good, "branch-x86_64-linux-rest2.json": "", "branch-x86_64-linux-rest1.json": '{"passed":true}\n{"passed":true}\n' },
    { ...good, "stable-branch-x86_64-linux-b.json": "", "stable-branch-x86_64-linux-a.json": '{"branch":[],"behind":false}\n{"branch":[],"behind":false}\n' },
    { ...good, "branch-aarch64-linux-desktop.json": { passed: false, failed: ["t3"] } }])
    assert.deepEqual(posted({}, files), { code: 1, state: "failure" }, Object.keys(files).join(" "));
  // When behind, every stable-next part file is required, non-empty, passing and behind: true.
  for (const files of [
    without(goodBehind, "stable-branch-aarch64-linux-b-next.json"),
    { ...goodBehind, "stable-branch-x86_64-linux-a-next.json": { branch: ["stable-next-t3"], behind: true } },
    { ...goodBehind, "stable-branch-x86_64-linux-b-next.json": { branch: [], behind: false } },
    { ...goodBehind, "stable-branch-x86_64-linux-b-next.json": "" },
  ])
    assert.deepEqual(posted({ BEHIND: "true", STABLE_NEXT: "success" }, files), { code: 1, state: "failure" }, Object.keys(files).join(" "));
});

test("workflow: update runs test and final in parts, merged for every job that reads the results; no store cache", async () => {
  const { TEST_PARTS, STABLE_PARTS } = await import("../scripts/lib/parts.ts");
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  const job = (name: string) => wf.slice(wf.indexOf(`\n  ${name}:\n`) + 1).split(/\n  [a-z-]+:\n/)[0];
  const parsed = workflow("update.yml").jobs;
  // resolve exposes open-issue flags and candidate legs; decide recomputes legs for final.
  assert.equal(parsed.resolve.outputs.legs, "${{ steps.candidate.outputs.legs || '[]' }}");
  assert.equal(parsed.resolve.outputs["stable-broken"], "${{ steps.held.outputs.stable-broken || 'false' }}");
  assert.equal(parsed.resolve.outputs["cache-retry"], "${{ steps.held.outputs.cache-retry || 'false' }}");
  assert.equal(parsed.decide.outputs.legs, "${{ steps.decide.outputs.legs || '[]' }}");
  assert.equal(parsed.publish.outputs.cache, "${{ steps.verdict.outputs.cache }}");
  assert.match(job("resolve"), /node scripts\/ci\/held\.ts "\$RUNNER_TEMP\/held\.json" "\$GITHUB_OUTPUT"/);
  assert.match(job("resolve"), /node scripts\/ci\/candidate\.ts legs "\$RUNNER_TEMP\/candidate"/);
  assert.match(job("decide"), /node scripts\/ci\/candidate\.ts legs "\$RUNNER_TEMP\/candidate" "\$final"/);
  assert.match(job("publish"), /node scripts\/ci\/cache\.ts needed "\$names"/);
  assert.ok(parsed.cache.if.includes("needs.publish.outputs.cache == 'true'"), "cache job is gated on publish.outputs.cache");

  const testExpr = TEST_PARTS.map((p) => `matrix.leg == '${p}'`).join(" || ");
  const stableExpr = [...STABLE_PARTS, ...STABLE_PARTS.map((p) => `${p}-next`)].map((p) => `matrix.leg == '${p}'`).join(" || ");
  for (const [name, set, legsOut] of [["test", "candidate", "needs.resolve.outputs.legs"], ["final", "final", "needs.decide.outputs.legs"]] as const) {
    const body = job(name);
    const j = parsed[name];
    assert.deepEqual(j.strategy.matrix.system, ["x86_64-linux", "aarch64-linux"], name);
    assert.equal(j.strategy.matrix.leg, `\${{ fromJSON(${legsOut}) }}`, name);
    assert.equal(j["runs-on"], "${{ matrix.system == 'aarch64-linux' && 'ubuntu-26.04-arm' || 'ubuntu-26.04' }}", name);
    assert.equal(j.strategy["fail-fast"], false, name);
    const applyStep = j.steps.find((s: any) => s.name === (set === "final" ? "Apply the final candidate" : "Apply the candidate"));
    const testStep = j.steps.find((s: any) => s.name === (set === "final" ? "Test the final candidate" : "Test the candidate"));
    const stableStep = j.steps.find((s: any) => s.name === "NixOS stable");
    assert.equal(applyStep.if, testExpr, name);
    assert.equal(testStep.if, testExpr, name);
    assert.equal(testStep.env.PART, "${{ matrix.leg }}", name);
    assert.equal(stableStep.if, `\${{ !cancelled() && (${stableExpr}) }}`, name);
    assert.equal(stableStep.env.LEG, "${{ matrix.leg }}", name);
    assert.match(testStep.run, /node scripts\/ci\/test\.ts \S+ \$\{\{ matrix\.system \}\} .* --part="\$PART"\n/);
    assert.match(stableStep.run, /tree=\$\(node scripts\/ci\/candidate\.ts tree "\$C"[^\n]*\)\nnode scripts\/ci\/stable\.ts \S+ \$\{\{ matrix\.system \}\} "\$R" --next --tree="\$tree" \\\n\s+--part="\$part" --group="\$group"\n/);
    // The tree before the tests: a step that ends after them still leaves it.
    assert.ok(testStep.run.indexOf(`> "$R/tree-part-${set}-`) > 0 && testStep.run.indexOf(`> "$R/tree-part-${set}-`) < testStep.run.indexOf("node scripts/ci/test.ts "), name);
    assert.match(body, new RegExp(`name: results-${set}-\\$\\{\\{ matrix\\.system \\}\\}-\\$\\{\\{ matrix\\.leg \\}\\}\\n`));
    assert.match(body, /desktop-tools: \$\{\{ needs\.resolve\.outputs\.desktop != '' && matrix\.leg == 'desktop' \}\}/);
  }
  // Every job that reads the parts' results merges them first, after setup
  // (Node) and the download.
  for (const name of ["narrow-plan", "decide", "publish", "cache"]) {
    const body = job(name);
    const at = (s: string) => body.indexOf(s);
    assert.ok(at("download-artifact@") >= 0 && at("download-artifact@") < at("./.github/actions/setup")
      && at("./.github/actions/setup") < at('node scripts/ci/merge-parts.ts "$RUNNER_TEMP/results"'), name);
  }
  assert.match(job("cache"), /pattern: results-\$\{\{ needs\.publish\.outputs\.set \}\}-\$\{\{ matrix\.system \}\}\*\n/);
  // Builds start from scratch everywhere: no Nix store cache.
  for (const f of ["update.yml", "ci.yml"]) {
    assert.doesNotMatch(readFileSync(join(import.meta.dirname, "..", ".github", "workflows", f), "utf8"), /cache-nix-action/, f);
  }
});

test("pages: a forced run deploys an unchanged site, only where deploys are on", () => {
  const pages = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "pages.yml"), "utf8");
  assert.match(pages, /\n      force:\n        description: [^\n]+\n        type: boolean\n        default: false\n/);
  assert.ok(pages.includes("          FORCE: ${{ inputs.force == true }}\n"));
  assert.ok(pages.includes('          if [ "$ENABLED" = true ] && [ "$FORCE" = true ]; then deploy=true; fi\n'));
  // Still after the deploy decision and before the live-read failure check.
  assert.ok(pages.indexOf('[ "$FORCE" = true ]') < pages.indexOf("the live reads failed and nothing else changed"));
});

test("pages: deploy retries once on failure and waits for the built digest before releasing concurrency", () => {
  const pages = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "pages.yml"), "utf8");
  assert.ok(pages.includes("      digest: ${{ steps.build.outputs.digest }}\n"));
  assert.ok(pages.includes('echo "digest=$digest" >> "$GITHUB_OUTPUT"\n'));
  assert.ok(pages.includes("url: ${{ steps.deploy.outputs.page_url || steps.deploy_retry.outputs.page_url }}\n"));
  assert.ok(pages.includes("      - id: deploy\n        continue-on-error: true\n"));
  assert.ok(pages.includes("      - id: deploy_retry\n        if: steps.deploy.outcome == 'failure'\n"));
  // Both deploy steps pin the same actions/deploy-pages SHA.
  const deployUses = [...pages.matchAll(/uses: (actions\/deploy-pages@[0-9a-f]{40} # v[^\n]+)/g)].map((m) => m[1]);
  assert.equal(deployUses.length, 2);
  assert.equal(deployUses[0], deployUses[1]);
  // The post-deploy wait polls with a distinct query string per check and runs after deploy_retry.
  assert.ok(pages.includes("DIGEST: ${{ needs.build.outputs.digest }}\n"));
  assert.ok(pages.includes('?deploy=${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-${i}'));
  assert.ok(pages.indexOf("id: deploy_retry") < pages.indexOf("Wait for built digest on live site"));
});

test("workflows: one-shot watcher and live-site curl reads retry in bounded loops without curl --retry", () => {
  const read = (f: string) => readFileSync(join(import.meta.dirname, "..", ".github", "workflows", f), "utf8");
  const pages = read("pages.yml"), health = read("health.yml");
  for (const [name, text] of [["pages.yml", pages], ["health.yml", health]]) {
    const code = text.split("\n").filter((l) => !/^\s*#/.test(l)).join("\n");
    assert.doesNotMatch(code, /--retry\b/, `${name} avoids curl --retry (which honors Retry-After)`);
  }
  assert.match(pages, /for attempt in 1 2 3; do\n\s+if curl -fsS --max-time 20 -H "Authorization: Bearer \$TOKEN" -o "\$RUNNER_TEMP\/health\.json" "\$URL\/health"; then/);
  assert.match(pages, /for attempt in 1 2 3; do\n\s+if curl -fsS --max-time 20 -o "\$RUNNER_TEMP\/live-site\.json" "\$site_status\?run=\$GITHUB_RUN_ID"; then/);
  assert.match(health, /for attempt in 1 2 3; do\n\s+rm -f "\$out"\n\s+if curl -sS --fail-with-body --max-time 20 -H "Authorization: Bearer \$TOKEN" -o "\$out" "\$URL\/health" 2> "\$RUNNER_TEMP\/curl\.err"; then/);
  assert.ok(health.includes('if [ -f "$out" ]; then head -c 300 "$out"; fi'), "missing body file on pre-response curl error does not fail the step");
});

test("workflow: vm-tests runs server and homeManager VM tests on ubuntu-26.04 with KVM checks", () => {
  const wf = workflow("vm-tests.yml");
  assert.ok(Array.isArray(wf.on.schedule) && wf.on.schedule.length === 1, "scheduled weekly");
  assert.ok("workflow_dispatch" in wf.on, "manual dispatch enabled");
  assert.deepEqual(wf.permissions, { contents: "read" });
  assert.equal(wf.concurrency.group, "vm-tests-${{ github.ref }}");
  assert.equal(wf.concurrency["cancel-in-progress"], false);

  const job = wf.jobs["vm-test"];
  assert.ok(job, "vm-test job exists");
  assert.equal(job.if, "github.event_name == 'workflow_dispatch' || (vars.UPDATES == 'true' && github.ref == 'refs/heads/main')");
  assert.equal(job["runs-on"], "ubuntu-26.04");
  assert.equal(job.strategy["fail-fast"], false);
  assert.deepEqual(job.strategy.matrix.test, ["server", "homeManager"]);
  assert.ok(job["timeout-minutes"] > 0 && job["timeout-minutes"] <= 60, "bounded job timeout");

  const checkout = job.steps.find((s: any) => s.uses?.startsWith("actions/checkout@"));
  assert.equal(checkout?.with?.["persist-credentials"], false);
  assert.equal(checkout?.with?.ref, undefined, "no hardcoded ref so manual dispatches test the selected branch");

  const setupIndex = job.steps.findIndex((s: any) => s.uses === "./.github/actions/setup");
  const kvmIndex = job.steps.findIndex((s: any) => s.name === "Check KVM and Nix system-features");
  const runIndex = job.steps.findIndex((s: any) => s.name === "Run VM test");
  assert.ok(setupIndex > 0 && kvmIndex > setupIndex && runIndex > kvmIndex, "setup -> KVM check -> VM test order");

  const kvm = job.steps[kvmIndex];
  assert.match(kvm.run, /\/dev\/kvm/);
  assert.match(kvm.run, /nix config show system-features/);
  assert.match(kvm.run, /for feature in kvm nixos-test;/);

  const build = job.steps[runIndex];
  assert.ok(build["timeout-minutes"] > 0 && build["timeout-minutes"] < job["timeout-minutes"], "step timeout fits inside job timeout");
  assert.equal(build.env.TEST, "${{ matrix.test }}");
  assert.doesNotMatch(build.run, /\$\{\{/, "no template expression inside shell run");
  assert.equal(build.run.trim(), 'nix build --no-link --no-accept-flake-config -L ".#legacyPackages.x86_64-linux.vmTests.$TEST"');
});
