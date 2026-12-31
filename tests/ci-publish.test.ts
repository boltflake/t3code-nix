// CI publishing of tested trees, tags and statuses, including push retries.
import { test } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import * as candidate from "../scripts/ci/candidate.ts";
import { DryRun } from "../scripts/ci/gh.ts";
import { publish, latestChannelTag } from "../scripts/ci/publish.ts";
import { timing } from "../scripts/lib/util.ts";
import { Repo, env, git, pinText, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

useCiFixtures();

test("publish: exactly the tested tree, with status and tag", async () => {
  const repo = new Repo({ t3code: "0.1.9", grok: "1" });
  const dir = repo.candidate({ t3code: "0.2.0", grok: "2" });
  const tree = candidate.tree(dir, "t3code,grok");
  // The candidate's base, not the checkout's HEAD: a later commit doesn't move it.
  const head = repo.head();
  writeFileSync(join(repo.work, "README"), "later");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "later");
  assert.equal(candidate.tree(dir, "t3code,grok"), tree);
  git(repo.work, "reset", "-q", "--hard", head);
  const gh = new Fake();
  const o = await publish(dir, ["t3code", "grok"], tree, gh, env());
  const main = repo.originMain();
  assert.equal(git(repo.work, "rev-parse", `${main}^{tree}`), tree);
  assert.deepEqual(gh.statuses, [[main, "tested", "success"]]);
  assert.deepEqual(gh.statusUrls, ["https://run"], "the status links the run");
  assert.ok(git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.2.0"));
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42"), "");
  assert.deepEqual(o.map((x) => x.kind), ["published", "stable-behind"]); // the fixture has no snapshot
  // The status page rebuilds from the new main.
  assert.deepEqual(gh.dispatches, [["pages.yml", "main", {}]]);
});

test("publish: a failed pages.yml dispatch is only a warning", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const dir = repo.candidate({ t3code: "0.2.0" });
  const gh = new Fake();
  gh.dispatch = async () => { throw new Error("HTTP 404 workflow not found"); };
  const o = await publish(dir, ["t3code"], candidate.tree(dir, "t3code"), gh, env());
  assert.deepEqual(o.map((x) => x.kind), ["published", "stable-behind"]); // the fixture has no snapshot
});

test("publish: the run's candidate ref is removed even when posting the status fails", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const gh = new Fake();
  gh.createStatus = async () => { throw new Error("HTTP 502"); };
  await assert.rejects(publish(dir, ["grok"], candidate.tree(dir, "grok"), gh, env()), /HTTP 502/);
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42"), "");
});

test("publish: untracked files in the checkout don't change the tree", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const tested = candidate.tree(dir, "grok");
  writeFileSync(join(repo.work, "publish.json"), "{}"); // like a shell redirection
  mkdirSync(join(repo.work, "candidate"));
  writeFileSync(join(repo.work, "candidate", "inputs.json"), "{}");
  const o = await publish(dir, ["grok"], tested, new Fake(), env());
  assert.deepEqual(o.map((x) => x.kind), ["published", "stable-behind"]); // the fixture has no snapshot
  assert.equal(git(repo.work, "rev-parse", `${repo.originMain()}^{tree}`), tested);
});

test("publish: only the final inputs are published", async () => {
  const repo = new Repo({ grok: "1", codex: "1" });
  const dir = repo.candidate({ grok: "2", codex: "2" });
  await publish(dir, ["codex"], candidate.tree(dir, "codex"), new Fake(), env());
  const main = repo.originMain();
  assert.equal(JSON.parse(git(repo.work, "show", `${main}:versions/grok.json`)).version, "1");
  assert.equal(JSON.parse(git(repo.work, "show", `${main}:versions/codex.json`)).version, "2");
});

test("publish: an existing t3code-v tag is never moved", async () => {
  const repo = new Repo({ t3code: "0.2.0" });
  git(repo.work, "tag", "t3code-v0.1.9");
  git(repo.work, "push", "-q", "origin", "t3code-v0.1.9");
  const before = git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.1.9");
  const dir = repo.candidate({ t3code: "0.1.9" }); // a vendor downgrade
  await publish(dir, ["t3code"], candidate.tree(dir, "t3code"), new Fake(), env());
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.1.9"), before);
});

test("publish: a same-version t3code change never makes the t3code-v tag", async () => {
  // Details only (the version stays): that version's tag belongs on the
  // commit that first published it, which reconcile tags.
  const repo = new Repo({ t3code: "0.1.9" });
  writeFileSync(join(repo.work, "versions", "t3code.json"), pinText("t3code", "0.1.9", { tag: "v0.1.9" }));
  const dir = join(tmp, "candidate");
  candidate.make(dir);
  git(repo.work, "checkout", "-q", "--", ".");
  assert.deepEqual(candidate.load(dir).inputs.map((i) => [i.name, i.from, i.to]), [["t3code", "0.1.9", "0.1.9"]]);
  const o = await publish(dir, ["t3code"], candidate.tree(dir, "t3code"), new Fake(), env());
  assert.equal(o[0].kind, "published");
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.1.9"), "");
  assert.equal(latestChannelTag([{ name: "t3code", files: [], from: "0.1.9", to: "0.1.9" }], ["t3code"]), null);
  assert.equal(latestChannelTag([{ name: "t3code", files: [], from: "0.1.9", to: "0.2.0" }], ["t3code"]), "t3code-v0.2.0");
  assert.equal(latestChannelTag([{ name: "t3code", files: [], from: null, to: "0.2.0" }], ["t3code"]), "t3code-v0.2.0");
});

test("publish: a real run on a branch is refused (a dry run isn't)", async () => {
  const repo = new Repo({ grok: "1" });
  const main0 = repo.originMain();
  const dir = repo.candidate({ grok: "2" });
  await assert.rejects(publish(dir, ["grok"], candidate.tree(dir, "grok"), new Fake(), env({ GITHUB_REF: "refs/heads/wip" })), /only from main/);
  assert.equal(repo.originMain(), main0);
  const dry = new Fake();
  await publish(dir, ["grok"], candidate.tree(dir, "grok"), dry, env({ GITHUB_REF: "refs/heads/wip", DRY_RUN: "true" }));
  await publish(dir, ["grok"], candidate.tree(dir, "grok"), new Fake(), env({ GITHUB_REF: "refs/heads/main" }));
  assert.notEqual(repo.originMain(), main0);
});

test("publish: a re-run after a killed attempt replaces its own leftover candidate ref", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const tree = candidate.tree(dir, "grok");
  // The killed attempt pushed its candidate ref (another commit time) and died.
  const leftover = git(repo.work, "commit-tree", tree, "-p", repo.head(), "-m", "leftover");
  git(repo.work, "push", "-q", "origin", `${leftover}:refs/heads/bot/candidate/42`);
  const o = await publish(dir, ["grok"], tree, new Fake(), env());
  assert.equal(o[0].kind, "published");
  assert.equal(git(repo.work, "rev-parse", `${repo.originMain()}^{tree}`), tree);
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42"), "");
});

test("publish: main and the t3code-v tag go in one atomic push", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  // The remote turns down main (a ruleset, say) but would take the tag.
  const hook = join(repo.origin, "hooks", "update");
  writeFileSync(hook, '#!/bin/sh\n[ "$1" = refs/heads/main ] && { echo "main is protected"; exit 1; }\nexit 0\n');
  chmodSync(hook, 0o755);
  const dir = repo.candidate({ t3code: "0.2.0" });
  await assert.rejects(publish(dir, ["t3code"], candidate.tree(dir, "t3code"), new Fake(), env()), /main didn't move/);
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.2.0"), "", "no tag without main");
});

test("publish: an untested tree is refused", async () => {
  const repo = new Repo({ grok: "1" });
  const before = repo.originMain();
  const dir = repo.candidate({ grok: "2" });
  await assert.rejects(publish(dir, ["grok"], "0".repeat(40), new Fake(), env()), /not the tested tree/);
  assert.equal(repo.originMain(), before);
});

test("publish: main moved, so re-dispatch and never rebase", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const tree = candidate.tree(dir, "grok");
  repo.otherCommitOnOrigin();
  const before = repo.originMain();
  const gh = new Fake();
  const o = await publish(dir, ["grok"], tree, gh, env());
  assert.equal(repo.originMain(), before);
  assert.deepEqual(gh.dispatches, [["update.yml", "main", { attempt: "1" }]]);
  assert.deepEqual(o.map((x) => x.kind), ["redispatched"]);
});

test("publish: a refused candidate ref re-dispatches if main moved, else fails", async () => {
  const repo = new Repo({ grok: "1" });
  // As GitHub does when main's workflow files changed since the base.
  const hook = join(repo.origin, "hooks", "pre-receive");
  writeFileSync(hook, `#!/bin/sh
while read old new ref; do
  case "$ref" in refs/heads/bot/candidate/*) echo "refusing to allow a GitHub App to create or update workflow" >&2; exit 1 ;; esac
done
exit 0
`);
  chmodSync(hook, 0o755);
  const dir = repo.candidate({ grok: "2" });
  const tree = candidate.tree(dir, "grok");
  const still = new Fake();
  await assert.rejects(publish(dir, ["grok"], tree, still, env()), /main didn't move:\n[^]*refusing to allow a GitHub App/);
  assert.deepEqual([still.dispatches, still.statuses], [[], []]);
  repo.otherCommitOnOrigin();
  const before = repo.originMain();
  const gh = new Fake();
  const o = await publish(dir, ["grok"], tree, gh, env());
  assert.equal(repo.originMain(), before);
  assert.deepEqual(gh.dispatches, [["update.yml", "main", { attempt: "1" }]]);
  assert.deepEqual([o.map((x) => x.kind), gh.statuses], [["redispatched"], []]);
});

test("publish: gives up after three attempts", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  const tree = candidate.tree(dir, "grok");
  repo.otherCommitOnOrigin();
  const gh = new Fake();
  const o = await publish(dir, ["grok"], tree, gh, env({ ATTEMPT: "2" }));
  assert.deepEqual([gh.dispatches, o.map((x) => x.kind)], [[], ["update-failed"]]);
});

test("publish: rejected although main didn't move is a failure", async () => {
  const repo = new Repo({ grok: "1" });
  const hook = join(repo.origin, "hooks", "pre-receive");
  writeFileSync(hook, '#!/bin/sh\nwhile read old new ref; do [ "$ref" = refs/heads/main ] && exit 1; done\nexit 0\n');
  chmodSync(hook, 0o755);
  const dir = repo.candidate({ grok: "2" });
  await assert.rejects(publish(dir, ["grok"], candidate.tree(dir, "grok"), new Fake(), env()), /didn't move/);
});

// The ruleset turns down the first `n` pushes to main as GitHub does when it
// doesn't see the `tested` status yet (any push to main counts, and the
// hook runs in the bare repository); returns how many pushes it has seen.
function statusLag(repo: Repo, n: number) {
  const hook = join(repo.origin, "hooks", "pre-receive");
  writeFileSync(hook, `#!/bin/sh
while read old new ref; do
  [ "$ref" = refs/heads/main ] || continue
  echo x >> tries
  [ $(wc -l < tries) -le ${n} ] && { echo '- Required status check "tested" is expected.' >&2; exit 1; }
done
exit 0
`);
  chmodSync(hook, 0o755);
  const tries = join(repo.origin, "tries");
  return () => existsSync(tries) ? readFileSync(tries, "utf8").split("\n").filter(Boolean).length : 0;
}

/** Runs f with timing.sleep recording its waits (and calling onSleep) instead of sleeping. */
async function withoutSleep<T>(f: (waits: number[]) => Promise<T>, onSleep = () => {}): Promise<T> {
  const real = timing.sleep, waits: number[] = [];
  timing.sleep = async (ms) => { waits.push(ms); onSleep(); };
  try { return await f(waits); } finally { timing.sleep = real; }
}

const tagged = (repo: Repo, tag: string) => git(repo.work, "ls-remote", "origin", `refs/tags/${tag}^{}`).split("\t")[0];

test("publish: a push turned down before GitHub sees `tested` is tried again", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const tries = statusLag(repo, 2);
  const dir = repo.candidate({ t3code: "0.2.0" });
  const tree = candidate.tree(dir, "t3code");
  const gh = new Fake();
  const candidateRef = () => git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42");
  const [o, waits] = await withoutSleep(async (w) => [await publish(dir, ["t3code"], tree, gh, env()), w] as const,
    () => assert.ok(candidateRef(), "the candidate ref outlives the waits"));
  assert.equal(tries(), 3);
  assert.deepEqual(waits, [5000, 10000]);
  const main = repo.originMain();
  assert.equal(git(repo.work, "rev-parse", `${main}^{tree}`), tree);
  assert.equal(tagged(repo, "t3code-v0.2.0"), main, "the tag goes with it");
  assert.equal(gh.statuses.length, 1, "the status is posted once");
  assert.equal(o[0].kind, "published");
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42"), "");
});

test("publish: a status that never shows up fails after four pushes", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const before = repo.originMain();
  const tries = statusLag(repo, 99);
  const dir = repo.candidate({ t3code: "0.2.0" });
  await withoutSleep(async (waits) => {
    await assert.rejects(publish(dir, ["t3code"], candidate.tree(dir, "t3code"), new Fake(), env()), /didn't move/);
    assert.deepEqual(waits, [5000, 10000, 15000]);
  });
  assert.equal(tries(), 4);
  assert.equal(repo.originMain(), before);
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/tags/t3code-v0.2.0"), "", "no tag without main");
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/heads/bot/candidate/42"), "");
});

test("publish: main moving during a wait re-dispatches, as before", async () => {
  const repo = new Repo({ grok: "1" });
  statusLag(repo, 1);
  const dir = repo.candidate({ grok: "2" });
  const gh = new Fake();
  const o = await withoutSleep(() => publish(dir, ["grok"], candidate.tree(dir, "grok"), gh, env()), () => repo.otherCommitOnOrigin());
  assert.equal(git(repo.work, "log", "-1", "--format=%s", repo.originMain()), "someone else");
  assert.deepEqual(gh.dispatches, [["update.yml", "main", { attempt: "1" }]]);
  assert.deepEqual(o.map((x) => x.kind), ["redispatched"]);
});

test("publish: any other rejection isn't tried again", async () => {
  const repo = new Repo({ grok: "1" });
  const hook = join(repo.origin, "hooks", "pre-receive");
  writeFileSync(hook, '#!/bin/sh\nwhile read old new ref; do [ "$ref" = refs/heads/main ] && { echo x >> tries; echo "main is protected" >&2; exit 1; }; done\nexit 0\n');
  chmodSync(hook, 0o755);
  const dir = repo.candidate({ grok: "2" });
  await withoutSleep(async (waits) => {
    await assert.rejects(publish(dir, ["grok"], candidate.tree(dir, "grok"), new Fake(), env()), /didn't move/);
    assert.deepEqual(waits, []);
  });
  assert.equal(readFileSync(join(repo.origin, "tries"), "utf8"), "x\n");
});

test("publish: a dry run writes nothing", async () => {
  const repo = new Repo({ t3code: "0.1.9" });
  const before = repo.originMain();
  const dir = repo.candidate({ t3code: "0.2.0" });
  const gh = new DryRun();
  await publish(dir, ["t3code"], candidate.tree(dir, "t3code"), gh, env({ DRY_RUN: "true" }));
  assert.equal(repo.originMain(), before);
  assert.equal(git(repo.work, "ls-remote", "origin", "refs/tags/*"), "");
  assert.deepEqual(gh.actions.map((a) => a.action), ["create_ref", "create_status", "create_ref", "create_ref", "delete_ref", "dispatch"]);
  assert.equal(gh.actions.find((a) => a.action === "create_status")?.target_url, "https://run", "the recorded status links the run");
});

test("publish: only from the candidate's base", async () => {
  const repo = new Repo({ grok: "1" });
  const dir = repo.candidate({ grok: "2" });
  writeFileSync(join(repo.work, "extra"), "x");
  git(repo.work, "add", "extra");
  git(repo.work, "commit", "-q", "-m", "moved");
  await assert.rejects(publish(dir, ["grok"], candidate.tree(dir, "grok"), new Fake(), env()), /not the candidate's base/);
});
