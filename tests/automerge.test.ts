import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import {
  ALLOWED_ACTIONS,
  CI_WORKFLOW_PATH,
  SETUP_ACTION_PATH,
  automerge,
  bumpsOf,
  diffTrees,
  verifyCiExercisesTargets,
  type AutomergeApi,
  type BranchRule,
  type CommitInfo,
  type PullRequest,
  type PullSummary,
  type StatusInfo,
  type Tree,
} from "../scripts/ci/automerge.ts";

const SHA_A = "949feb2413d6458794dcd2491c4babbbce0c15c1";
const SHA_B = "8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce";
const SHA_C = "3d3c42e5aac5ba805825da76410c181273ba90b1";
const SHA_D = "1111111111111111111111111111111111111111";
const SHA_E = "cf430e030ddbb5b0abf93d22962f4752f3646cd9";
const SHA_F = "9000827ccba6bdab643e8b6fd33ac0654aef8333";
const HEAD_SHA = "84958248c975f5bf023971da321b280fd212c3d1";
const PARENT_SHA = "2222222222222222222222222222222222222222";
const BRANCH = "dependabot/github_actions/tested-321546ba53";

const SETUP_OLD = [
  "    - if: inputs.nix != 'true'",
  `      uses: actions/setup-node@${SHA_A} # v7.1.0`,
  "      with:",
  "        node-version: 26",
  "",
].join("\n");

const SETUP_NEW = [
  "    - if: inputs.nix != 'true'",
  `      uses: actions/setup-node@${SHA_B} # v7.2.0`,
  "      with:",
  "        node-version: 26",
  "",
].join("\n");

const CI_BASE = [
  "jobs:",
  "  one-commit:",
  "    steps:",
  `      - uses: actions/checkout@${SHA_C} # v7.0.1`,
  "      - uses: ./.github/actions/setup",
  "        with:",
  "          nix: false",
  "",
  "  test:",
  "    steps:",
  `      - uses: actions/upload-artifact@${SHA_E} # v7.0.2`,
  "",
  "  tested:",
  "    steps:",
  `      - uses: actions/download-artifact@${SHA_F} # v8.0.2`,
  "",
].join("\n");

test("bumpsOf: accepts PR #61 fixture, minor/patch bumps, multi-digit versions, and multi-occurrence bumps", () => {
  const pr61 = bumpsOf(SETUP_OLD, SETUP_NEW);
  assert.deepEqual(pr61, {
    ok: true,
    bumps: [{ action: "actions/setup-node", oldSha: SHA_A, newSha: SHA_B, oldVersion: "7.1.0", newVersion: "7.2.0" }],
  });

  // Numeric comparison: 7.10.0 > 7.9.0.
  const multiDigit = bumpsOf(
    `      - uses: actions/checkout@${SHA_C} # v7.9.0\n`,
    `      - uses: actions/checkout@${SHA_D} # v7.10.0\n`,
  );
  assert.equal(multiDigit.ok, true);

  // Patch bump + multiple occurrences in one file.
  const multiLine = bumpsOf(
    `      - uses: actions/checkout@${SHA_C} # v7.0.1\n      - uses: actions/checkout@${SHA_C} # v7.0.1\n`,
    `      - uses: actions/checkout@${SHA_D} # v7.0.2\n      - uses: actions/checkout@${SHA_D} # v7.0.2\n`,
  );
  assert.equal(multiLine.ok, true);
  assert.equal(multiLine.ok && multiLine.bumps.length, 2);
});

test("bumpsOf: refuses major bumps, downgrades, non-allowlisted actions, malformed comments, and extra edits", () => {
  const cases: [string, string, string][] = [
    ["major bump", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v8.0.0`],
    ["downgrade", `      uses: actions/setup-node@${SHA_B} # v7.2.0`, `      uses: actions/setup-node@${SHA_A} # v7.1.0`],
    ["same version (SHA-only change)", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v7.1.0`],
    ["comment-only change (same SHA)", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_A} # v7.2.0`],
    ["major-only tag (# v7)", `      uses: actions/setup-node@${SHA_A} # v7`, `      uses: actions/setup-node@${SHA_B} # v7`],
    ["missing space (#v7.2.0)", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} #v7.2.0`],
    ["prerelease tag", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v7.2.0-rc.1`],
    ["quoted uses", `      uses: "actions/setup-node@${SHA_A}" # v7.1.0`, `      uses: "actions/setup-node@${SHA_B}" # v7.2.0`],
    ["CRLF line ending", `      uses: actions/setup-node@${SHA_A} # v7.1.0\r`, `      uses: actions/setup-node@${SHA_B} # v7.2.0\r`],
    ["trailing space", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v7.2.0 `],
    ["uppercase hex SHA", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B.toUpperCase()} # v7.2.0`],
    ["short SHA", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B.slice(0, 12)} # v7.2.0`],
    ["indent/prefix change", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `    - uses: actions/setup-node@${SHA_B} # v7.2.0`],
    ["action swap", `      uses: actions/checkout@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v7.2.0`],
    ["lookalike action", `      uses: actions/checkout-x@${SHA_A} # v7.1.0`, `      uses: actions/checkout-x@${SHA_B} # v7.2.0`],
    ["sub-action path", `      uses: actions/checkout/sub@${SHA_A} # v7.1.0`, `      uses: actions/checkout/sub@${SHA_B} # v7.2.0`],
    ["cachix/install-nix-action", `      uses: cachix/install-nix-action@${SHA_A} # v32.1.0`, `      uses: cachix/install-nix-action@${SHA_B} # v32.2.0`],
    ["cachix/cachix-action", `      uses: cachix/cachix-action@${SHA_A} # v17.0.0`, `      uses: cachix/cachix-action@${SHA_B} # v17.1.0`],
    ["actions/upload-pages-artifact", `      uses: actions/upload-pages-artifact@${SHA_A} # v5.0.0`, `      uses: actions/upload-pages-artifact@${SHA_B} # v5.0.1`],
    ["actions/deploy-pages", `      uses: actions/deploy-pages@${SHA_A} # v5.0.1`, `      uses: actions/deploy-pages@${SHA_B} # v5.0.2`],
    ["mixed allowed and disallowed",
      `      uses: actions/setup-node@${SHA_A} # v7.1.0\n      uses: actions/deploy-pages@${SHA_C} # v5.0.1`,
      `      uses: actions/setup-node@${SHA_B} # v7.2.0\n      uses: actions/deploy-pages@${SHA_D} # v5.0.2`],
    ["added line", `      uses: actions/setup-node@${SHA_A} # v7.1.0`, `      uses: actions/setup-node@${SHA_B} # v7.2.0\n      # extra`],
    ["removed line", `      uses: actions/setup-node@${SHA_A} # v7.1.0\n      # extra`, `      uses: actions/setup-node@${SHA_B} # v7.2.0`],
    ["unrelated line edited", `      uses: actions/setup-node@${SHA_A} # v7.1.0\n        node-version: 26`, `      uses: actions/setup-node@${SHA_B} # v7.2.0\n        node-version: 24`],
    ["identical file", SETUP_OLD, SETUP_OLD],
  ];
  for (const [label, oldText, newText] of cases) {
    const res = bumpsOf(oldText, newText);
    assert.equal(res.ok, false, `expected refusal for: ${label}`);
  }
});

test("diffTrees: accepts in-place 100644 edits to workflows and composite actions only", () => {
  const ok = diffTrees(
    { truncated: false, entries: [
      { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "old1" },
      { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "old2" },
      { path: "README.md", mode: "100644", type: "blob", sha: "same" },
    ] },
    { truncated: false, entries: [
      { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "new1" },
      { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "new2" },
      { path: "README.md", mode: "100644", type: "blob", sha: "same" },
    ] },
  );
  assert.deepEqual(ok, {
    ok: true,
    changed: [
      { path: SETUP_ACTION_PATH, oldSha: "old1", newSha: "new1" },
      { path: CI_WORKFLOW_PATH, oldSha: "old2", newSha: "new2" },
    ],
  });

  assert.equal(diffTrees({ truncated: true, entries: [] }, { truncated: false, entries: [] }).ok, false);
  assert.equal(diffTrees(
    { truncated: false, entries: [{ path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "a" }] },
    { truncated: false, entries: [{ path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "a" }] },
  ).ok, false);
  for (const badPath of ["README.md", ".github/dependabot.yml", ".github/workflows/nested/ci.yml", ".github/actions/setup/helper.sh", "scripts/ci/automerge.ts"]) {
    assert.equal(diffTrees(
      { truncated: false, entries: [{ path: badPath, mode: "100644", type: "blob", sha: "a" }] },
      { truncated: false, entries: [{ path: badPath, mode: "100644", type: "blob", sha: "b" }] },
    ).ok, false, badPath);
  }
  assert.equal(diffTrees(
    { truncated: false, entries: [] },
    { truncated: false, entries: [{ path: ".github/workflows/new.yml", mode: "100644", type: "blob", sha: "b" }] },
  ).ok, false);
  assert.equal(diffTrees(
    { truncated: false, entries: [{ path: ".github/workflows/old.yml", mode: "100644", type: "blob", sha: "a" }] },
    { truncated: false, entries: [] },
  ).ok, false);
  for (const mode of ["100755", "120000"]) {
    assert.equal(diffTrees(
      { truncated: false, entries: [{ path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "a" }] },
      { truncated: false, entries: [{ path: CI_WORKFLOW_PATH, mode, type: "blob", sha: "b" }] },
    ).ok, false, mode);
  }
});

test("verifyCiExercisesTargets: requires every incoming SHA to be exercised by ci.yml / setup", () => {
  assert.equal(
    verifyCiExercisesTargets(CI_BASE, SETUP_NEW, new Map([["actions/setup-node", { sha: SHA_B, version: "7.2.0" }]])).ok,
    true,
  );
  // Bumped in another workflow only, while ci.yml still runs the old SHA.
  assert.equal(
    verifyCiExercisesTargets(CI_BASE, SETUP_OLD, new Map([["actions/download-artifact", { sha: SHA_D, version: "8.0.3" }]])).ok,
    false,
  );
  // Mixed old and new SHA inside ci.yml (including quoted uses).
  assert.equal(
    verifyCiExercisesTargets(
      CI_BASE + `      - uses: 'actions/checkout@${SHA_D}' # v7.0.2\n`,
      SETUP_OLD,
      new Map([["actions/checkout", { sha: SHA_D, version: "7.0.2" }]]),
    ).ok,
    false,
  );
  // one-commit no longer invokes setup with nix: false, or gates the step with `if:`.
  assert.equal(
    verifyCiExercisesTargets(
      CI_BASE.replace("nix: false", "nix: true"),
      SETUP_NEW,
      new Map([["actions/setup-node", { sha: SHA_B, version: "7.2.0" }]]),
    ).ok,
    false,
  );
  assert.equal(
    verifyCiExercisesTargets(
      CI_BASE.replace("      - uses: ./.github/actions/setup", "      - uses: ./.github/actions/setup\n        if: false"),
      SETUP_NEW,
      new Map([["actions/setup-node", { sha: SHA_B, version: "7.2.0" }]]),
    ).ok,
    false,
  );
  assert.equal(
    verifyCiExercisesTargets(
      CI_BASE.replace("      - uses: ./.github/actions/setup", '      - uses: ./.github/actions/setup\n        "if": false'),
      SETUP_NEW,
      new Map([["actions/setup-node", { sha: SHA_B, version: "7.2.0" }]]),
    ).ok,
    false,
  );
});

interface Fixture {
  openPulls: PullSummary[];
  pull: PullRequest;
  pullOnSecondCall?: PullRequest;
  pullCalls: number;
  commit: CommitInfo;
  statuses: StatusInfo[];
  mainSha: string;
  branchRules: BranchRule[];
  recursiveTrees: Record<string, Tree>;
  blobs: Record<string, string | null>;
  tags: Record<string, string | null | Error>;
  callOrder: string[];
  mergedCalls: { number: number; sha: string }[];
}

function makeFixture(): { api: AutomergeApi; f: Fixture } {
  const f: Fixture = {
    openPulls: [{ number: 61 }],
    pull: {
      number: 61,
      state: "open",
      draft: false,
      commits: 1,
      user: { login: "dependabot[bot]", type: "Bot" },
      base: { ref: "main", repoFullName: "boltflake/t3code-nix" },
      head: { ref: BRANCH, sha: HEAD_SHA, repoFullName: "boltflake/t3code-nix" },
    },
    pullCalls: 0,
    commit: {
      sha: HEAD_SHA,
      parents: [PARENT_SHA],
      authorLogin: "dependabot[bot]",
      committerLogin: "web-flow",
      verified: true,
    },
    statuses: [{ context: "tested", state: "success" }],
    mainSha: PARENT_SHA,
    branchRules: [
      { type: "required_status_checks", strictRequiredStatusChecks: true, requiredStatusChecks: ["tested"] },
    ],
    recursiveTrees: {
      [PARENT_SHA]: {
        truncated: false,
        entries: [
          { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "blob-old" },
          { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "ci-base" },
        ],
      },
      [HEAD_SHA]: {
        truncated: false,
        entries: [
          { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "blob-new" },
          { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "ci-base" },
        ],
      },
    },
    blobs: {
      "blob-old": SETUP_OLD,
      "blob-new": SETUP_NEW,
      "ci-base": CI_BASE,
    },
    tags: {
      "actions/setup-node@7.2.0": SHA_B,
    },
    callOrder: [],
    mergedCalls: [],
  };
  const api: AutomergeApi = {
    repo: "boltflake/t3code-nix",
    async openPullsByHead() { return f.openPulls; },
    async pull() {
      f.pullCalls++;
      f.callOrder.push(`pull#${f.pullCalls}`);
      return f.pullCalls >= 2 && f.pullOnSecondCall ? f.pullOnSecondCall : f.pull;
    },
    async commit() { return f.commit; },
    async statuses() { return f.statuses; },
    async branchHeadSha() {
      f.callOrder.push("branchHeadSha");
      return f.mainSha;
    },
    async branchRules() {
      f.callOrder.push("branchRules");
      return f.branchRules;
    },
    async tree(ref) { return f.recursiveTrees[ref]; },
    async blobText(sha) {
      f.callOrder.push(`blob:${sha}`);
      return f.blobs[sha] ?? null;
    },
    async tagCommitSha(action, version) {
      f.callOrder.push(`tag:${action}@${version}`);
      const v = f.tags[`${action}@${version}`];
      if (v instanceof Error) throw v;
      return v ?? null;
    },
    async mergeRebase(number, sha) {
      f.callOrder.push("mergeRebase");
      f.mergedCalls.push({ number, sha });
    },
  };
  return { api, f };
}

test("automerge: merges a verified PR #61-style bump, multi-file bumps, and checks freshness after tags", async () => {
  const { api, f } = makeFixture();
  const res = await automerge(BRANCH, HEAD_SHA, api);
  assert.equal(res.merged, true);
  assert.equal(res.pr, 61);
  assert.deepEqual(f.mergedCalls, [{ number: 61, sha: HEAD_SHA }]);
  // Freshness checks (branchRules, branchHeadSha, second pull) run AFTER tag checks and immediately before merge.
  const tagIdx = f.callOrder.indexOf("tag:actions/setup-node@7.2.0");
  const mergeIdx = f.callOrder.indexOf("mergeRebase");
  assert.ok(tagIdx >= 0 && f.callOrder.indexOf("branchHeadSha") > tagIdx && f.callOrder.indexOf("branchHeadSha") < mergeIdx);
  assert.ok(f.callOrder.indexOf("pull#2") > tagIdx && f.callOrder.indexOf("pull#2") < mergeIdx);

  // Multi-file bump of actions/checkout across ci.yml and update.yml.
  const m = makeFixture();
  m.f.recursiveTrees[PARENT_SHA].entries.push({ path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-old" });
  m.f.recursiveTrees[HEAD_SHA].entries.find((e) => e.path === CI_WORKFLOW_PATH)!.sha = "ci-new";
  m.f.recursiveTrees[HEAD_SHA].entries.push({ path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-new" });
  m.f.blobs["ci-new"] = CI_BASE.replace(`actions/checkout@${SHA_C} # v7.0.1`, `actions/checkout@${SHA_D} # v7.0.2`);
  m.f.blobs["upd-old"] = `      - uses: actions/checkout@${SHA_C} # v7.0.1\n`;
  m.f.blobs["upd-new"] = `      - uses: actions/checkout@${SHA_D} # v7.0.2\n`;
  m.f.tags["actions/checkout@7.0.2"] = SHA_D;
  const res2 = await automerge(BRANCH, HEAD_SHA, m.api);
  assert.equal(res2.merged, true);
  assert.equal(m.f.mergedCalls.length, 1);
});

test("automerge: refuses on every failed precondition without merging", async () => {
  const mutations: [string, (f: Fixture) => void, string?, string?][] = [
    ["non-dependabot branch", () => {}, "feat/other", HEAD_SHA],
    ["invalid head SHA", () => {}, BRANCH, "not-a-sha"],
    ["no open PR", (f) => { f.openPulls = []; }],
    ["two open PRs", (f) => { f.openPulls = [{ number: 61 }, { number: 62 }]; }],
    ["draft PR", (f) => { f.pull.draft = true; }],
    ["closed PR", (f) => { f.pull.state = "closed"; }],
    ["two commits", (f) => { f.pull.commits = 2; }],
    ["non-dependabot user", (f) => { f.pull.user = { login: "someone", type: "User" }; }],
    ["non-Bot user type", (f) => { f.pull.user = { login: "dependabot[bot]", type: "User" }; }],
    ["fork head repo", (f) => { f.pull.head.repoFullName = "evil/t3code-nix"; }],
    ["non-main base", (f) => { f.pull.base.ref = "dev"; }],
    ["head moved", (f) => { f.pull.head.sha = SHA_D; }],
    ["PR retargeted before merge", (f) => {
      f.pullOnSecondCall = { ...f.pull, base: { ref: "other", repoFullName: "boltflake/t3code-nix" } };
    }],
    ["merge commit (2 parents)", (f) => { f.commit.parents = [PARENT_SHA, SHA_D]; }],
    ["wrong commit author", (f) => { f.commit.authorLogin = "someone"; }],
    ["wrong committer", (f) => { f.commit.committerLogin = "someone"; }],
    ["unverified commit", (f) => { f.commit.verified = false; }],
    ["missing tested status", (f) => { f.statuses = []; }],
    ["failing tested status", (f) => { f.statuses = [{ context: "tested", state: "failure" }]; }],
    ["main moved past parent", (f) => { f.mainSha = SHA_D; }],
    ["main ruleset not strict", (f) => {
      f.branchRules = [{ type: "required_status_checks", strictRequiredStatusChecks: false, requiredStatusChecks: ["tested"] }];
    }],
    ["main ruleset missing tested", (f) => {
      f.branchRules = [{ type: "required_status_checks", strictRequiredStatusChecks: true, requiredStatusChecks: ["other"] }];
    }],
    ["bump only in update.yml, not exercised by ci.yml", (f) => {
      f.recursiveTrees[PARENT_SHA].entries = [
        { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "blob-old" },
        { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "ci-base" },
        { path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-old" },
      ];
      f.recursiveTrees[HEAD_SHA].entries = [
        { path: SETUP_ACTION_PATH, mode: "100644", type: "blob", sha: "blob-old" },
        { path: CI_WORKFLOW_PATH, mode: "100644", type: "blob", sha: "ci-base" },
        { path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-new" },
      ];
      f.blobs["upd-old"] = `      - uses: actions/download-artifact@${SHA_F} # v8.0.2\n`;
      f.blobs["upd-new"] = `      - uses: actions/download-artifact@${SHA_D} # v8.0.3\n`;
      f.tags["actions/download-artifact@8.0.3"] = SHA_D;
    }],
    ["undecodable blob", (f) => { f.blobs["blob-new"] = null; }],
    ["inconsistent target across files", (f) => {
      f.recursiveTrees[PARENT_SHA].entries.push({ path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-old" });
      f.recursiveTrees[HEAD_SHA].entries.push({ path: ".github/workflows/update.yml", mode: "100644", type: "blob", sha: "upd-new" });
      f.blobs["upd-old"] = `      uses: actions/setup-node@${SHA_A} # v7.1.0\n`;
      f.blobs["upd-new"] = `      uses: actions/setup-node@${SHA_D} # v7.3.0\n`;
      f.tags["actions/setup-node@7.3.0"] = SHA_D;
    }],
    ["upstream tag 404", (f) => { f.tags["actions/setup-node@7.2.0"] = null; }],
    ["upstream tag SHA mismatch", (f) => { f.tags["actions/setup-node@7.2.0"] = SHA_D; }],
  ];
  for (const [label, mutate, branch = BRANCH, sha = HEAD_SHA] of mutations) {
    const { api, f } = makeFixture();
    mutate(f);
    const res = await automerge(branch, sha, api);
    assert.equal(res.merged, false, `expected refusal for: ${label}`);
    assert.deepEqual(f.mergedCalls, [], `must not merge on: ${label}`);
  }
});

test("automerge: API errors throw instead of silently refusing", async () => {
  const { api, f } = makeFixture();
  f.tags["actions/setup-node@7.2.0"] = new Error("HTTP 503");
  await assert.rejects(() => automerge(BRANCH, HEAD_SHA, api), /HTTP 503/);
  assert.deepEqual(f.mergedCalls, []);
});

test("workflow: automerge.yml runs main's gate on ci completion and never checks out PR code", () => {
  const root = join(import.meta.dirname, "..");
  const wf = readFileSync(join(root, ".github", "workflows", "automerge.yml"), "utf8");
  assert.match(wf, /workflow_run:\n\s+workflows: \[ci\]\n\s+types: \[completed\]\n\s+branches: \["dependabot\/github_actions\/\*\*"\]/);
  assert.match(wf, /group: automerge-\$\{\{ github\.event\.workflow_run\.head_branch \}\}\n\s+cancel-in-progress: false/);
  assert.match(wf, /if: vars\.AUTOMERGE == 'true' && github\.event\.workflow_run\.conclusion == 'success'/);
  assert.match(wf, /uses: actions\/checkout@[0-9a-f]{40} # .*\n\s+with:\n\s+ref: main\n\s+persist-credentials: false/);
  assert.match(wf, /node scripts\/ci\/automerge\.ts "\$HEAD_BRANCH" "\$HEAD_SHA" >> "\$GITHUB_OUTPUT"/);
  assert.match(wf, /if: steps\.merge\.outputs\.merged == 'true' && vars\.UPDATES == 'true'/);
  assert.match(wf, /gh workflow run update\.yml --repo "\$GITHUB_REPOSITORY" --ref main/);
  assert.ok(ALLOWED_ACTIONS.length === 4);
});
