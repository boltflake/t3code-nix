// Shared fixtures for the CI job tests.
import { beforeEach, afterEach } from "node:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import * as candidate from "../scripts/ci/candidate.ts";
import { SYSTEMS } from "../scripts/lib/util.ts";
import type { Fake } from "./fake-gh.ts";

const GIT_ENV = { GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t",
  GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_SYSTEM: "/dev/null" };

export let tmp: string;

// Each test file registers these hooks in its own Node test process.
export function useCiFixtures() {
  Object.assign(process.env, GIT_ENV);
  const cwd = process.cwd();
  beforeEach(() => { tmp = mkdtempSync(join(tmpdir(), "ci-test-")); });
  afterEach(() => { process.chdir(cwd); rmSync(tmp, { recursive: true, force: true }); });
  return cwd;
}

export const git = (cwd: string, ...args: string[]) => execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] }).trim();
export const pinText = (name: string, version: string, extra: object = {}) => JSON.stringify({ name, version, assets: {}, ...extra }, null, 2) + "\n";

/** A working clone of a bare "origin", starting with pins on main. */
export class Repo {
  origin = join(tmp, "origin.git");
  work = join(tmp, "work");
  constructor(pins: Record<string, string>) {
    git(tmp, "init", "-q", "--bare", "-b", "main", this.origin);
    git(tmp, "init", "-q", "-b", "main", this.work);
    mkdirSync(join(this.work, "versions"));
    for (const [n, v] of Object.entries(pins)) writeFileSync(join(this.work, "versions", `${n}.json`), pinText(n, v));
    git(this.work, "add", "-A");
    git(this.work, "commit", "-q", "-m", "init");
    git(this.work, "remote", "add", "origin", this.origin);
    git(this.work, "push", "-q", "origin", "main");
    process.chdir(this.work);
  }
  head = () => git(this.work, "rev-parse", "HEAD");
  originMain = () => git(this.work, "ls-remote", "origin", "refs/heads/main").split(/\s/)[0];
  bump = (n: string, v: string) => writeFileSync(join(this.work, "versions", `${n}.json`), pinText(n, v));
  lock = (rev: string) => writeFileSync(join(this.work, "flake.lock"), JSON.stringify({ nodes: { nixpkgs: { locked: { rev } } } }));
  /** Someone else moves main while our run is testing. */
  otherCommitOnOrigin() {
    const other = join(tmp, "other");
    git(tmp, "clone", "-q", this.origin, other);
    writeFileSync(join(other, "README"), "x");
    git(other, "add", "-A");
    git(other, "commit", "-q", "-m", "someone else");
    git(other, "push", "-q", "origin", "main");
  }
  /** A candidate kept outside the checkout, as the workflow does. */
  candidate(bumps: Record<string, string>) {
    for (const [n, v] of Object.entries(bumps)) this.bump(n, v);
    const dir = join(tmp, "candidate");
    candidate.make(dir);
    git(this.work, "checkout", "-q", "--", ".");
    git(this.work, "clean", "-qfd");
    return dir;
  }
}

export const env = (extra: Record<string, string> = {}) => ({ RUN_ID: "42", RUN_URL: "https://run", ATTEMPT: "0", DRY_RUN: "false", ...extra });

export const inputs: candidate.Input[] = [{ name: "grok", files: [], from: "1", to: "2" }, { name: "codex", files: [], from: "2", to: "3" }];
export const TREE = "a".repeat(40);
export function result(dir: string, set: string, system: string, passed: boolean, tree = TREE) {
  writeFileSync(join(dir, `${set}-${system}.json`), JSON.stringify({ set, system, passed, failed: passed ? [] : ["t3-smoke"] }));
  writeFileSync(join(dir, `manifest-${set}-${system}.json`), JSON.stringify({ codex: { path: "/nix/store/x" } }));
  writeFileSync(join(dir, `tree-${set}-${system}.txt`), tree + "\n");
}
export const both = (dir: string, set: string, passed: boolean) => SYSTEMS.forEach((s) => result(dir, set, s, passed));

export const now = new Date(Date.UTC(2026, 10, 13, 12));
export const hours = (h: number) => new Date(now.getTime() + h * 3600_000);
export const states = async (gh: Fake) => gh.issueList.map((i) => i.state); // in creation order
