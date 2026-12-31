// Fail-closed gate for automerge.yml: verifies a Dependabot GitHub Actions PR
// after `ci` passes, then rebase-merges it onto the exact base commit CI tested
// if and only if every changed line is a verified minor or patch bump of an
// action ci.yml exercises at the incoming SHA.
//
//   node automerge.ts <head-branch> <head-sha>
//
// Prints `merged=true` or `merged=false` to stdout (for GITHUB_OUTPUT) and
// explains refusals or merges on stderr. Refusals exit 0; API or merge errors
// exit non-zero and merge nothing.
//
// Environment: GH_TOKEN, GITHUB_REPOSITORY.
import { Failed, UA } from "../lib/util.ts";
import { REPO } from "./gh.ts";

/** Actions exercised by ci.yml whose minor/patch Dependabot bumps may merge
 * automatically. Keep in step with `.github/dependabot.yml`'s `tested` group
 * (tests/ci-workflows.test.ts checks both). */
export const ALLOWED_ACTIONS = [
  "actions/checkout",
  "actions/setup-node",
  "actions/upload-artifact",
  "actions/download-artifact",
] as const;

export const CI_WORKFLOW_PATH = ".github/workflows/ci.yml";
export const SETUP_ACTION_PATH = ".github/actions/setup/action.yml";

const ALLOWED_SET: ReadonlySet<string> = new Set(ALLOWED_ACTIONS);

const WORKFLOW_OR_ACTION = /^(?:\.github\/workflows\/[^/]+\.ya?ml|\.github\/actions\/(?:.+\/)?action\.ya?ml)$/;
const SHA_RE = /^[0-9a-f]{40}$/;
const BRANCH_RE = /^dependabot\/github_actions\/.+$/;
const USES_LINE = /^(\s*(?:- )?uses: )([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)@([0-9a-f]{40}) # v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const ANY_ACTION_USES = /^\s*(?:- )?uses:\s*(["']?)([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)@([^\s"']+)\1(?:\s*(?:#.*)?)?$/;

export interface Semver {
  major: number;
  minor: number;
  patch: number;
}

export interface Bump {
  action: string;
  oldSha: string;
  newSha: string;
  oldVersion: string;
  newVersion: string;
}

export interface TreeEntry {
  path: string;
  mode: string;
  type: string;
  sha: string;
}

export interface Tree {
  truncated: boolean;
  entries: TreeEntry[];
}

export interface PullSummary {
  number: number;
}

export interface PullRequest {
  number: number;
  state: string;
  draft: boolean;
  commits: number;
  user: { login: string; type: string } | null;
  base: { ref: string; repoFullName: string | null };
  head: { ref: string; sha: string; repoFullName: string | null };
}

export interface CommitInfo {
  sha: string;
  parents: string[];
  authorLogin: string | null;
  committerLogin: string | null;
  verified: boolean;
}

export interface StatusInfo {
  context: string;
  state: string;
}

export interface BranchRule {
  type: string;
  strictRequiredStatusChecks?: boolean;
  requiredStatusChecks?: string[];
}

export interface AutomergeApi {
  readonly repo: string;
  openPullsByHead(ownerAndBranch: string, base: string): Promise<PullSummary[]>;
  pull(number: number): Promise<PullRequest>;
  commit(sha: string): Promise<CommitInfo>;
  statuses(sha: string): Promise<StatusInfo[]>;
  /** Current commit SHA of a branch (e.g. "main"). */
  branchHeadSha(branch: string): Promise<string>;
  /** Active branch rules on `branch` (GET rules/branches/<branch>). */
  branchRules(branch: string): Promise<BranchRule[]>;
  tree(ref: string, recursive: boolean): Promise<Tree>;
  blobText(sha: string): Promise<string | null>;
  /** Commit SHA for `tags/v<version>` in `action` (`owner/repo`), or null on 404. */
  tagCommitSha(action: string, version: string): Promise<string | null>;
  mergeRebase(number: number, sha: string): Promise<void>;
}

const compareSemver = (a: Semver, b: Semver): number =>
  a.major - b.major || a.minor - b.minor || a.patch - b.patch;

/** Parse every changed line between `oldText` and `newText`, failing closed on
 * anything other than a minor/patch bump of an allowlisted pinned action. */
export function bumpsOf(
  oldText: string,
  newText: string,
  allowed: ReadonlySet<string> = ALLOWED_SET,
): { ok: true; bumps: Bump[] } | { ok: false; reason: string } {
  const oldLines = oldText.split("\n");
  const newLines = newText.split("\n");
  if (oldLines.length !== newLines.length) {
    return { ok: false, reason: `line count changed (${oldLines.length} -> ${newLines.length})` };
  }
  const bumps: Bump[] = [];
  for (let i = 0; i < oldLines.length; i++) {
    if (oldLines[i] === newLines[i]) continue;
    const oldMatch = USES_LINE.exec(oldLines[i]);
    const newMatch = USES_LINE.exec(newLines[i]);
    if (!oldMatch || !newMatch) {
      return { ok: false, reason: `line ${i + 1} is not a pinned action bump with # vX.Y.Z` };
    }
    const [, oldPrefix, oldAction, oldSha, oldMaj, oldMin, oldPat] = oldMatch;
    const [, newPrefix, newAction, newSha, newMaj, newMin, newPat] = newMatch;
    if (oldPrefix !== newPrefix) {
      return { ok: false, reason: `line ${i + 1} changed indentation or list prefix` };
    }
    if (oldAction !== newAction) {
      return { ok: false, reason: `line ${i + 1} changed action (${oldAction} -> ${newAction})` };
    }
    if (!allowed.has(newAction)) {
      return { ok: false, reason: `line ${i + 1}: action ${newAction} is not allowlisted` };
    }
    if (oldSha === newSha) {
      return { ok: false, reason: `line ${i + 1}: SHA did not change for ${newAction}` };
    }
    const oldV: Semver = { major: Number(oldMaj), minor: Number(oldMin), patch: Number(oldPat) };
    const newV: Semver = { major: Number(newMaj), minor: Number(newMin), patch: Number(newPat) };
    if (oldV.major !== newV.major) {
      return { ok: false, reason: `line ${i + 1}: major version bump for ${newAction} (v${oldMaj}.${oldMin}.${oldPat} -> v${newMaj}.${newMin}.${newPat})` };
    }
    if (compareSemver(newV, oldV) <= 0) {
      return { ok: false, reason: `line ${i + 1}: version did not advance for ${newAction} (v${oldMaj}.${oldMin}.${oldPat} -> v${newMaj}.${newMin}.${newPat})` };
    }
    bumps.push({
      action: newAction,
      oldSha,
      newSha,
      oldVersion: `${oldMaj}.${oldMin}.${oldPat}`,
      newVersion: `${newMaj}.${newMin}.${newPat}`,
    });
  }
  if (bumps.length === 0) return { ok: false, reason: "file content is identical" };
  return { ok: true, bumps };
}

/** Compare two recursive trees, returning changed blob paths only when every
 * change is an in-place 100644 blob edit under .github/workflows/ or
 * .github/actions/.../action.y(a)ml. */
export function diffTrees(
  parent: Tree,
  head: Tree,
): { ok: true; changed: { path: string; oldSha: string; newSha: string }[] } | { ok: false; reason: string } {
  if (parent.truncated || head.truncated) {
    return { ok: false, reason: "git tree listing was truncated" };
  }
  const byPath = (entries: TreeEntry[]) =>
    new Map(entries.filter((e) => e.type !== "tree").map((e) => [e.path, e]));
  const oldMap = byPath(parent.entries);
  const newMap = byPath(head.entries);
  const paths = [...new Set([...oldMap.keys(), ...newMap.keys()])].sort();
  const changed: { path: string; oldSha: string; newSha: string }[] = [];
  for (const path of paths) {
    const o = oldMap.get(path);
    const n = newMap.get(path);
    if (o && n && o.sha === n.sha && o.mode === n.mode && o.type === n.type) continue;
    if (!WORKFLOW_OR_ACTION.test(path)) {
      return { ok: false, reason: `disallowed path changed: ${path}` };
    }
    if (!o || !n) {
      return { ok: false, reason: `path added or deleted: ${path}` };
    }
    if (o.type !== "blob" || n.type !== "blob" || o.mode !== "100644" || n.mode !== "100644") {
      return { ok: false, reason: `non-regular file or mode change: ${path}` };
    }
    changed.push({ path, oldSha: o.sha, newSha: n.sha });
  }
  if (changed.length === 0) return { ok: false, reason: "no file changes between parent and head" };
  return { ok: true, changed };
}

/** Return all pinned refs used for `action` in a workflow or composite action
 * YAML file (ignoring comment lines). */
export function actionRefsIn(text: string, action: string): string[] {
  const refs: string[] = [];
  for (const line of text.split("\n")) {
    const m = ANY_ACTION_USES.exec(line);
    if (m && m[2] === action) refs.push(m[3]);
  }
  return refs;
}

/** Verify that branch CI at `head` actually exercised every incoming target
 * SHA (so a bump confined to another workflow cannot land untested). */
export function verifyCiExercisesTargets(
  ciText: string,
  setupText: string,
  targets: ReadonlyMap<string, { sha: string; version: string }>,
): { ok: true } | { ok: false; reason: string } {
  for (const [action, { sha }] of targets) {
    if (action === "actions/setup-node") {
      const oneCommitStart = ciText.indexOf("\n  one-commit:\n");
      const oneCommit = oneCommitStart === -1 ? "" : ciText.slice(oneCommitStart + 1).split(/\n\n  (?=[#a-z])/)[0];
      const steps = oneCommit.split(/\n(?=      - )/);
      const setupStep = steps.find((s) => /^      - uses:\s*\.\/\.github\/actions\/setup\n/.test(s));
      const setupBody = setupStep?.split("\n").map((l) => l.replace(/#.*$/, "").trim()).filter(Boolean) ?? [];
      const exactSetup =
        setupBody.length === 3 &&
        setupBody[0] === "- uses: ./.github/actions/setup" &&
        setupBody[1] === "with:" &&
        setupBody[2] === "nix: false";
      if (!exactSetup) {
        return { ok: false, reason: `${CI_WORKFLOW_PATH} one-commit does not unconditionally exercise ./.github/actions/setup with nix: false` };
      }
      const refs = actionRefsIn(setupText, action);
      if (refs.length === 0) return { ok: false, reason: `${SETUP_ACTION_PATH} does not invoke ${action}` };
      if (refs.some((r) => r !== sha)) {
        return { ok: false, reason: `${SETUP_ACTION_PATH} invokes ${action} at another ref than ${sha}` };
      }
    } else {
      const refs = actionRefsIn(ciText, action);
      if (refs.length === 0) return { ok: false, reason: `${CI_WORKFLOW_PATH} does not invoke ${action}` };
      if (refs.some((r) => r !== sha)) {
        return { ok: false, reason: `${CI_WORKFLOW_PATH} invokes ${action} at another ref than ${sha}` };
      }
    }
  }
  return { ok: true };
}

function checkPull(pr: PullRequest, repo: string, headBranch: string, headSha: string): string | null {
  if (pr.state !== "open") return `PR #${pr.number} is ${pr.state}`;
  if (pr.draft) return `PR #${pr.number} is a draft`;
  if (pr.commits !== 1) return `PR #${pr.number} has ${pr.commits} commits (expected 1)`;
  if (pr.user?.login !== "dependabot[bot]" || pr.user?.type !== "Bot") {
    return `PR #${pr.number} author is ${pr.user?.login ?? "unknown"} (${pr.user?.type ?? "unknown"})`;
  }
  if (pr.base.ref !== "main" || pr.base.repoFullName !== repo) {
    return `PR #${pr.number} base is ${pr.base.repoFullName}:${pr.base.ref}`;
  }
  if (pr.head.repoFullName !== repo || pr.head.ref !== headBranch) {
    return `PR #${pr.number} head is ${pr.head.repoFullName}:${pr.head.ref}`;
  }
  if (pr.head.sha !== headSha) {
    return `PR #${pr.number} head moved (${pr.head.sha} !== ${headSha})`;
  }
  return null;
}

const hasStrictTestedRule = (rules: BranchRule[]): boolean =>
  rules.some(
    (r) =>
      r.type === "required_status_checks" &&
      r.strictRequiredStatusChecks === true &&
      Array.isArray(r.requiredStatusChecks) &&
      r.requiredStatusChecks.includes("tested"),
  );

export interface Outcome {
  merged: boolean;
  reason: string;
  pr?: number;
  bumps?: Bump[];
}

/** Verify every precondition and rebase-merge the PR onto the exact tested
 * parent (enforced atomically by main's strict ruleset). */
export async function automerge(
  headBranch: string,
  headSha: string,
  api: AutomergeApi,
  allowed: ReadonlySet<string> = ALLOWED_SET,
): Promise<Outcome> {
  const refuse = (reason: string, pr?: number): Outcome => ({ merged: false, reason, ...(pr !== undefined ? { pr } : {}) });

  if (!BRANCH_RE.test(headBranch)) return refuse(`branch ${headBranch} is not a dependabot github_actions branch`);
  if (!SHA_RE.test(headSha)) return refuse(`invalid head SHA: ${headSha}`);

  const slash = api.repo.indexOf("/");
  if (slash <= 0 || slash === api.repo.length - 1) throw new Failed(`invalid repository: ${api.repo}`);
  const owner = api.repo.slice(0, slash);

  const open = await api.openPullsByHead(`${owner}:${headBranch}`, "main");
  if (open.length !== 1) return refuse(`expected 1 open PR to main for ${owner}:${headBranch}, found ${open.length}`);

  const pr = await api.pull(open[0].number);
  const prErr = checkPull(pr, api.repo, headBranch, headSha);
  if (prErr) return refuse(prErr, pr.number);

  const commit = await api.commit(headSha);
  if (commit.parents.length !== 1) {
    return refuse(`commit ${headSha} has ${commit.parents.length} parents (expected 1)`, pr.number);
  }
  if (commit.authorLogin !== "dependabot[bot]") {
    return refuse(`commit author is ${commit.authorLogin ?? "unknown"}`, pr.number);
  }
  if (commit.committerLogin !== "web-flow") {
    return refuse(`commit committer is ${commit.committerLogin ?? "unknown"}`, pr.number);
  }
  if (!commit.verified) {
    return refuse(`commit ${headSha} signature is not verified`, pr.number);
  }

  const statuses = await api.statuses(headSha);
  if (!statuses.some((s) => s.context === "tested" && s.state === "success")) {
    return refuse(`commit ${headSha} does not have a passing tested status`, pr.number);
  }

  const parentSha = commit.parents[0];
  const [parentTree, headTree] = await Promise.all([api.tree(parentSha, true), api.tree(headSha, true)]);
  const diff = diffTrees(parentTree, headTree);
  if (!diff.ok) return refuse(diff.reason, pr.number);

  const headBlobTexts = new Map<string, string>();
  const allBumps: Bump[] = [];
  for (const { path, oldSha, newSha } of diff.changed) {
    const [oldText, newText] = await Promise.all([api.blobText(oldSha), api.blobText(newSha)]);
    if (oldText === null || newText === null) {
      return refuse(`could not decode UTF-8 blob for ${path}`, pr.number);
    }
    headBlobTexts.set(path, newText);
    const parsed = bumpsOf(oldText, newText, allowed);
    if (!parsed.ok) return refuse(`${path}: ${parsed.reason}`, pr.number);
    allBumps.push(...parsed.bumps);
  }

  // Every bump of the same action across all files must target one SHA and version.
  const targets = new Map<string, { sha: string; version: string }>();
  for (const b of allBumps) {
    const prev = targets.get(b.action);
    if (prev && (prev.sha !== b.newSha || prev.version !== b.newVersion)) {
      return refuse(
        `inconsistent target for ${b.action}: v${prev.version}@${prev.sha} vs v${b.newVersion}@${b.newSha}`,
        pr.number,
      );
    }
    targets.set(b.action, { sha: b.newSha, version: b.newVersion });
  }

  // Verify branch CI at headSha actually exercised every incoming target SHA.
  const headTextFor = async (path: string): Promise<string | null> => {
    if (headBlobTexts.has(path)) return headBlobTexts.get(path)!;
    const entry = headTree.entries.find((e) => e.path === path && e.type === "blob");
    if (!entry) return null;
    return api.blobText(entry.sha);
  };
  const [ciText, setupText] = await Promise.all([headTextFor(CI_WORKFLOW_PATH), headTextFor(SETUP_ACTION_PATH)]);
  if (ciText === null || setupText === null) {
    return refuse(`missing ${CI_WORKFLOW_PATH} or ${SETUP_ACTION_PATH} in ${headSha}`, pr.number);
  }
  const exercised = verifyCiExercisesTargets(ciText, setupText, targets);
  if (!exercised.ok) return refuse(exercised.reason, pr.number);

  for (const [action, { sha, version }] of targets) {
    const tagSha = await api.tagCommitSha(action, version);
    if (tagSha === null) return refuse(`upstream tag ${action}@v${version} not found`, pr.number);
    if (tagSha !== sha) {
      return refuse(`upstream tag ${action}@v${version} resolves to ${tagSha}, not ${sha}`, pr.number);
    }
  }

  // Final freshness and server-enforced base binding right before merge:
  // 1. main's ruleset must require branches to be up to date (`strict_required_status_checks_policy`)
  //    for `tested`, so GitHub atomically rejects the merge if main moves.
  // 2. main must still be at `parentSha` and the PR must still target `main` at `headSha`.
  // Note: GITHUB_TOKEN lacks the `workflows` scope so `PATCH git/refs/heads/main`
  // cannot land `.github/workflows/*` edits; `PUT pulls/N/merge` is required and
  // pins `sha` only (only write-access maintainers can retarget a Dependabot PR).
  const [rules, mainSha, freshPr] = await Promise.all([
    api.branchRules("main"),
    api.branchHeadSha("main"),
    api.pull(pr.number),
  ]);
  if (!hasStrictTestedRule(rules)) {
    return refuse("main ruleset does not enforce up-to-date `tested` status checks", pr.number);
  }
  if (mainSha !== parentSha) {
    return refuse(`main moved past ${parentSha} (now ${mainSha}); rebase onto main first`, pr.number);
  }
  const freshErr = checkPull(freshPr, api.repo, headBranch, headSha);
  if (freshErr) return refuse(freshErr, pr.number);

  await api.mergeRebase(pr.number, headSha);
  const summary = [...targets.entries()].map(([a, t]) => `${a}@v${t.version}`).join(", ");
  return { merged: true, reason: `merged PR #${pr.number} (${summary})`, pr: pr.number, bumps: allBumps };
}

export class GitHubAutomerge implements AutomergeApi {
  readonly repo: string;
  readonly token: string;

  constructor(repo = REPO, token = process.env.GH_TOKEN ?? "") {
    this.repo = repo;
    this.token = token;
  }

  private async request(url: string, init: { method?: string; accept?: string; body?: unknown } = {}): Promise<Response> {
    const method = init.method ?? "GET";
    return fetch(url, {
      method,
      headers: {
        "User-Agent": UA,
        Accept: init.accept ?? "application/vnd.github+json",
        ...(this.token ? { Authorization: `Bearer ${this.token}` } : {}),
        ...(init.body !== undefined ? { "Content-Type": "application/json" } : {}),
      },
      body: init.body !== undefined ? JSON.stringify(init.body) : undefined,
      signal: AbortSignal.timeout(60_000),
    });
  }

  private async apiJson(method: string, path: string, body?: unknown): Promise<any> {
    const res = await this.request(`https://api.github.com/repos/${this.repo}/${path}`, { method, body });
    if (!res.ok) throw new Failed(`${method} ${path}: HTTP ${res.status} ${await res.text()}`);
    return res.status === 204 ? null : res.json();
  }

  async openPullsByHead(ownerAndBranch: string, base: string): Promise<PullSummary[]> {
    const q = new URLSearchParams({ head: ownerAndBranch, state: "open", base, per_page: "10" });
    const list: any[] = await this.apiJson("GET", `pulls?${q}`);
    return list.map((p) => ({ number: p.number }));
  }

  async pull(number: number): Promise<PullRequest> {
    const p = await this.apiJson("GET", `pulls/${number}`);
    return {
      number: p.number,
      state: p.state,
      draft: p.draft === true,
      commits: Number(p.commits),
      user: p.user ? { login: p.user.login, type: p.user.type } : null,
      base: { ref: p.base?.ref ?? "", repoFullName: p.base?.repo?.full_name ?? null },
      head: { ref: p.head?.ref ?? "", sha: p.head?.sha ?? "", repoFullName: p.head?.repo?.full_name ?? null },
    };
  }

  async commit(sha: string): Promise<CommitInfo> {
    const c = await this.apiJson("GET", `commits/${encodeURIComponent(sha)}`);
    return {
      sha: c.sha,
      parents: Array.isArray(c.parents) ? c.parents.map((p: any) => String(p.sha)) : [],
      authorLogin: c.author?.login ?? null,
      committerLogin: c.committer?.login ?? null,
      verified: c.commit?.verification?.verified === true,
    };
  }

  async statuses(sha: string): Promise<StatusInfo[]> {
    const s = await this.apiJson("GET", `commits/${encodeURIComponent(sha)}/status`);
    return Array.isArray(s.statuses) ? s.statuses.map((x: any) => ({ context: String(x.context), state: String(x.state) })) : [];
  }

  async branchHeadSha(branch: string): Promise<string> {
    const r = await this.apiJson("GET", `git/ref/heads/${encodeURIComponent(branch)}`);
    const sha = String(r?.object?.sha ?? "");
    if (!SHA_RE.test(sha)) throw new Failed(`unexpected SHA for refs/heads/${branch}: ${sha}`);
    return sha;
  }

  async branchRules(branch: string): Promise<BranchRule[]> {
    const list: any[] = await this.apiJson("GET", `rules/branches/${encodeURIComponent(branch)}`);
    return Array.isArray(list)
      ? list.map((r: any) => ({
          type: String(r?.type ?? ""),
          strictRequiredStatusChecks: r?.parameters?.strict_required_status_checks_policy === true,
          requiredStatusChecks: Array.isArray(r?.parameters?.required_status_checks)
            ? r.parameters.required_status_checks.map((c: any) => String(c?.context ?? ""))
            : [],
        }))
      : [];
  }

  async tree(ref: string, recursive: boolean): Promise<Tree> {
    const suffix = recursive ? "?recursive=1" : "";
    const t = await this.apiJson("GET", `git/trees/${encodeURIComponent(ref)}${suffix}`);
    return {
      truncated: t.truncated === true,
      entries: Array.isArray(t.tree)
        ? t.tree.map((e: any) => ({ path: String(e.path), mode: String(e.mode), type: String(e.type), sha: String(e.sha) }))
        : [],
    };
  }

  async blobText(sha: string): Promise<string | null> {
    const b = await this.apiJson("GET", `git/blobs/${encodeURIComponent(sha)}`);
    if (b.encoding !== "base64" || typeof b.content !== "string") return null;
    try {
      return new TextDecoder("utf-8", { fatal: true }).decode(Buffer.from(b.content.replace(/\s+/g, ""), "base64"));
    } catch {
      return null;
    }
  }

  async tagCommitSha(action: string, version: string): Promise<string | null> {
    const res = await this.request(
      `https://api.github.com/repos/${action}/commits/tags/${encodeURIComponent(`v${version}`)}`,
      { accept: "application/vnd.github.sha" },
    );
    if (res.status === 404) return null;
    if (!res.ok) throw new Failed(`GET ${action} tags/v${version}: HTTP ${res.status} ${await res.text()}`);
    const sha = (await res.text()).trim();
    return SHA_RE.test(sha) ? sha : null;
  }

  async mergeRebase(number: number, sha: string): Promise<void> {
    await this.apiJson("PUT", `pulls/${number}/merge`, { merge_method: "rebase", sha });
  }
}

if (import.meta.main) {
  const [headBranch, headSha] = process.argv.slice(2);
  if (!headBranch || !headSha) {
    console.error("usage: automerge.ts <head-branch> <head-sha>");
    process.exit(2);
  }
  const outcome = await automerge(headBranch, headSha, new GitHubAutomerge());
  console.error(`automerge: ${outcome.reason}`);
  console.log(`merged=${outcome.merged}`);
}
