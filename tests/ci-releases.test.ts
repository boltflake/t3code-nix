// GitHub releases created and marked latest by CI reconciliation.
import { test } from "node:test";
import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { reconcile } from "../scripts/ci/reconcile.ts";
import { obs } from "../scripts/update.ts";
import { Repo, git, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

const cwd = useCiFixtures();

/** A main with latest-channel versions published in order, each commit also holding
 * a codex pin (bumped on the third) and a nightly. */
function releaseRepo(versions: string[]) {
  const repo = new Repo({ t3code: versions[0], codex: "1.0", "t3code-nightly": "n1" });
  const commits = [repo.head()];
  for (const [i, v] of versions.slice(1).entries()) {
    repo.bump("t3code", v);
    if (i === 1) repo.bump("codex", "1.1");
    repo.bump("t3code-nightly", `n${i + 2}`);
    git(repo.work, "commit", "-q", "-am", v);
    commits.push(repo.head());
  }
  return { repo, commits };
}

test("releases: each verified tag gets one, in history order, with its packages and what changed", async () => {
  const { repo, commits } = releaseRepo(["0.1.7", "0.1.8", "0.1.9"]);
  const gh = new Fake();
  // 0.1.8's tag points elsewhere (a mismatch): no release for it.
  gh.refMap = { "refs/tags/t3code-v0.1.8": "f".repeat(40) };
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.deepEqual(gh.releaseList.map((r) => [r.tag, r.target, r.name]), [
    ["t3code-v0.1.7", commits[0], "T3 Code 0.1.7"],
    ["t3code-v0.1.9", commits[2], "T3 Code 0.1.9"],
  ]);
  const first = gh.releaseList[0].body, last = gh.releaseList[1].body;
  assert.match(first, /\| t3code \| 0\.1\.7 \|/);
  assert.match(first, /## Release notes\n\n- T3 Code 0\.1\.7: \[release notes\]\(https:\/\/github\.com\/pingdotgg\/t3code\/releases\/tag\/v0\.1\.7\)\n$/);
  assert.match(last, /github:boltflake\/t3code-nix\/t3code-v0\.1\.9/);
  // The previous release is the highest verified one below: 0.1.7, not the
  // mismatched 0.1.8. codex changed since; the nightly isn't listed.
  assert.match(last, /## Changed since t3code-v0\.1\.7/);
  assert.match(last, /- codex 1\.0 → 1\.1\n/);
  assert.match(last, /\| t3code-nightly \| n3 \|/, "every package is listed");
  assert.doesNotMatch(last.slice(last.indexOf("## Changed")), /nightly/, "but nightlies aren't changes");
  assert.equal(gh.latest, "t3code-v0.1.9");
});

test("releases: a provider's upstream notes are linked, and a package new since the previous is marked", async () => {
  const repo = new Repo({ t3code: "0.1.8" });
  repo.bump("t3code", "0.1.9");
  writeFileSync(join(repo.work, "versions", "pi.json"), JSON.stringify({
    name: "pi", version: "2.0", tag: "v2.0",
    assets: { "x86_64-linux": { url: "https://github.com/o/pi/releases/download/v2.0/pi.tgz", hash: "h" } },
  }) + "\n");
  git(repo.work, "add", "-A");
  git(repo.work, "commit", "-q", "-m", "0.1.9");
  repo.bump("t3code", "0.2.0");
  writeFileSync(join(repo.work, "versions", "pi.json"), JSON.stringify({
    name: "pi", version: "2.1", tag: "v2.1",
    assets: { "x86_64-linux": { url: "https://github.com/o/pi/releases/download/v2.1/pi.tgz", hash: "h" } },
  }) + "\n");
  git(repo.work, "commit", "-q", "-am", "0.2.0");
  const gh = new Fake();
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  const body = (t: string) => gh.releaseList.find((r) => r.tag === t)!.body;
  assert.match(body("t3code-v0.1.9"), /\n- pi 2\.0 \(new\): \[release notes\]\(https:\/\/github\.com\/o\/pi\/releases\/tag\/v2\.0\)\n/);
  assert.match(body("t3code-v0.2.0"), /\n- pi 2\.0 → 2\.1: \[release notes\]\(https:\/\/github\.com\/o\/pi\/releases\/tag\/v2\.1\)\n/);
});

test("releases: an annotated tag (as publish makes them) counts; one off main gets none", async () => {
  const { repo, commits } = releaseRepo(["0.1.8", "0.1.9"]);
  git(repo.work, "tag", "-a", "t3code-v0.1.8", "-m", "T3 Code 0.1.8", commits[0]);
  const gh = new Fake();
  gh.refMap = {
    "refs/tags/t3code-v0.1.8": git(repo.work, "rev-parse", "refs/tags/t3code-v0.1.8"), // the tag object
    "refs/tags/t3code-v9.9.9": "e".repeat(40), // no such version on main
  };
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.deepEqual(gh.releaseList.map((r) => [r.tag, r.target]), [["t3code-v0.1.8", commits[0]], ["t3code-v0.1.9", commits[1]]]);
});

test("releases: a rollback to a version never published before isn't anyone's previous", async () => {
  // History 0.1.8, 0.2.0, then back to 0.1.9: 0.2.0's previous is 0.1.8,
  // made now or later, and 0.1.9's is 0.1.8 too.
  const { repo } = releaseRepo(["0.1.8", "0.2.0", "0.1.9"]);
  const gh = new Fake();
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  const body = (t: string) => gh.releaseList.find((r) => r.tag === t)!.body;
  assert.match(body("t3code-v0.2.0"), /## Changed since t3code-v0\.1\.8/);
  assert.match(body("t3code-v0.1.9"), /## Changed since t3code-v0\.1\.8/);
  assert.equal(gh.latest, "t3code-v0.1.9", "latest is what main pins, not the highest");
});

test("releases: existing ones are left alone", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  await reconcile(gh, wf);
  const before = JSON.stringify(gh.releaseList);
  await reconcile(gh, wf);
  assert.equal(JSON.stringify(gh.releaseList), before, "nothing re-created or edited");
});

test("releases: one made in between is fine", async () => {
  const { repo } = releaseRepo(["0.2.0"]);
  const gh = new Fake();
  gh.sneakIn = "t3code-v0.2.0";
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.deepEqual(gh.releaseList.map((r) => [r.tag, r.body]), [["t3code-v0.2.0", "someone else's"]]);
});

test("releases: any other error is raised, after the rest of reconcile's work", async () => {
  const { repo } = releaseRepo(["0.3.0"]);
  const gh = new Fake();
  gh.createRelease = async () => { throw new Error("POST releases: HTTP 500"); };
  const o: ReturnType<typeof obs>[] = [];
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", o), /HTTP 500/);
  assert.ok("refs/tags/t3code-v0.3.0" in gh.refMap, "the tag was still made");
  assert.deepEqual(o.map((x) => [x.kind, x.channel]), [["tag-created", "latest"], ["tag-ok", null]], "and its observations kept");
});

test("releases: latest follows main's pin, from none (a 404), back and forward, and leaves a hand-made one", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.1.9");
  // Someone marked 0.1.8; reconcile moves it to main's pin again.
  gh.latest = "t3code-v0.1.8";
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.1.9");
  // Upstream pulled 0.2.0 and main went back to 0.1.9: latest moves back.
  repo.bump("t3code", "0.2.0");
  git(repo.work, "commit", "-q", "-am", "0.2.0");
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.2.0");
  repo.bump("t3code", "0.1.9");
  git(repo.work, "commit", "-q", "-am", "back to 0.1.9");
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.1.9", "back with main");
  assert.ok(gh.releaseList.some((r) => r.tag === "t3code-v0.2.0"), "the pulled version's release stays");
  // Already the target: nothing written.
  let marks = 0;
  const mark = gh.markLatest.bind(gh);
  gh.markLatest = async (r) => { marks++; return mark(r); };
  await reconcile(gh, wf);
  assert.equal(marks, 0);
  // A hand-made latest (not a t3code-v* tag) is left, with a warning.
  gh.releaseList.push({ id: 51, tag: "manual", target: "x", name: "n", body: "b" });
  gh.latest = "manual";
  const logged: string[] = [];
  await reconcile(gh, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.latest, "manual");
  assert.match(logged.join("\n"), /Latest marker \(on manual\) was set by hand/);
});

test("releases: main's pin is read from the history ref, not the working tree", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  // The job checks out resolve's older head; main (the ref) is at 0.1.9.
  git(repo.work, "branch", "-q", "main-ref");
  git(repo.work, "checkout", "-q", "HEAD~1");
  await reconcile(gh, wf, "main-ref");
  assert.equal(gh.latest, "t3code-v0.1.9");
});

test("releases: no release for the pin falls back to the highest below; unreadable pins and prereleases", async () => {
  const { repo } = releaseRepo(["0.1.7", "0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  // 0.1.9's tag is mismatched: no release of its own, so 0.1.8 is latest.
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.1.9": "f".repeat(40) };
  gh.releaseList.push({ id: 60, tag: "t3code-v0.1.9", target: "x", name: "n", body: "on the mismatched tag" });
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.1.8", "a release on a mismatched tag is never chosen");
  // A latest on the mismatched tag's release is moved, too.
  gh.latest = "t3code-v0.1.9";
  await reconcile(gh, wf);
  assert.equal(gh.latest, "t3code-v0.1.8");

  // A prerelease at the pin's tag can't be latest: a warning, and the fallback.
  const pre = new Fake();
  pre.releaseList.push({ id: 61, tag: "t3code-v0.1.9", target: "x", name: "n", body: "b", prerelease: true });
  pre.releaseList.push({ id: 62, tag: "t3code-v0.1.8", target: "x", name: "n", body: "b", prerelease: true });
  const logged: string[] = [];
  await reconcile(pre, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(pre.latest, "t3code-v0.1.7", "and a prerelease among the candidates is skipped");
  assert.match(logged.join("\n"), /t3code-v0\.1\.9 is a prerelease/);
});

test("releases: no release for the pin and none below leaves latest, with a warning", async () => {
  const { repo } = releaseRepo(["0.1.9"]);
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.1.9": "f".repeat(40) };
  const said: string[] = [];
  await reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], (m) => said.push(m));
  assert.equal(gh.latest, null);
  assert.match(said.join("\n"), /no release for 0\.1\.9 or below it/);
});

test("releases: a pin file that can't be read leaves latest, with a warning (missing)", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  await reconcile(gh, wf);
  gh.latest = "t3code-v0.1.8";
  git(repo.work, "rm", "-q", "versions/t3code.json");
  git(repo.work, "commit", "-q", "-am", "broken pin");
  const logged: string[] = [];
  await reconcile(gh, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.latest, "t3code-v0.1.8");
  assert.match(logged.join("\n"), /versions\/t3code\.json can't be read/);
});

test("releases: a pin file that can't be read leaves latest, with a warning (not JSON)", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  await reconcile(gh, wf);
  gh.latest = "t3code-v0.1.8";
  writeFileSync(join(repo.work, "versions", "t3code.json"), "not json");
  git(repo.work, "commit", "-q", "-am", "broken pin");
  const logged: string[] = [];
  await reconcile(gh, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.latest, "t3code-v0.1.8");
  assert.match(logged.join("\n"), /versions\/t3code\.json can't be read/);
});

test("releases: a pin file that can't be read leaves latest, with a warning (no version)", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  await reconcile(gh, wf);
  gh.latest = "t3code-v0.1.8";
  writeFileSync(join(repo.work, "versions", "t3code.json"), JSON.stringify({ name: "t3code" }));
  git(repo.work, "commit", "-q", "-am", "broken pin");
  const logged: string[] = [];
  await reconcile(gh, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.latest, "t3code-v0.1.8");
  assert.match(logged.join("\n"), /versions\/t3code\.json can't be read/);
});

test("releases: a creation failing before the target stops there, sets latest below it, then raises", async () => {
  // 0.1.9 (main's pin) isn't made, so 0.1.7 is latest.
  const { repo } = releaseRepo(["0.1.7", "0.1.8", "0.1.9"]);
  const gh = new Fake();
  const create = gh.createRelease.bind(gh);
  gh.createRelease = async (r) => { if (r.tag === "t3code-v0.1.8") throw new Error("POST releases: HTTP 500"); return create(r); };
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows")), /HTTP 500/);
  assert.deepEqual(gh.releaseList.map((r) => r.tag), ["t3code-v0.1.7"], "creation stopped at the failure");
  assert.equal(gh.latest, "t3code-v0.1.7");
});

test("releases: a creation failing after the target still marks it, then raises", async () => {
  // History 0.1.8, 0.1.9, back to 0.1.8: 0.1.8 (main's pin) is made this run,
  // then creating 0.1.9's fails.
  const { repo } = releaseRepo(["0.1.8", "0.1.9", "0.1.8"]);
  const gh = new Fake();
  const create = gh.createRelease.bind(gh);
  gh.createRelease = async (r) => { if (r.tag === "t3code-v0.1.9") throw new Error("POST releases: HTTP 500"); return create(r); };
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows")), /HTTP 500/);
  assert.deepEqual(gh.releaseList.map((r) => r.tag), ["t3code-v0.1.8"]);
  assert.equal(gh.latest, "t3code-v0.1.8", "made this run, so it's latest");
});

test("releases: a creation and its re-read both failing raise the creation's error and log the re-read's", async () => {
  const { repo } = releaseRepo(["0.1.8"]);
  const gh = new Fake();
  gh.createRelease = async () => { throw new Error("POST releases: HTTP 500"); };
  gh.releaseByTag = async () => { throw new Error("GET releases/tags: HTTP 403"); };
  const logged: string[] = [];
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], (m) => logged.push(m)), /HTTP 500/);
  assert.match(logged.join("\n"), /couldn't re-read t3code-v0\.1\.8's release: GET releases\/tags: HTTP 403/);
});

test("releases: a creation and the mark both failing raise the creation's error and log the mark's", async () => {
  const { repo } = releaseRepo(["0.1.7", "0.1.8"]);
  const gh = new Fake();
  gh.releaseList.push({ id: 71, tag: "t3code-v0.1.8", target: "x", name: "n", body: "b" });
  gh.releaseList.push({ id: 72, tag: "t3code-v0.1.5", target: "x", name: "n", body: "an older set" });
  gh.latest = "t3code-v0.1.5"; // so 0.1.8 has to be marked
  gh.createRelease = async () => { throw new Error("POST releases: HTTP 500"); };
  gh.markLatest = async () => { throw new Error("PATCH releases: HTTP 502"); };
  const logged: string[] = [];
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], (m) => logged.push(m)), /HTTP 500/);
  assert.match(logged.join("\n"), /couldn't move GitHub's Latest marker: PATCH releases: HTTP 502/);
});

test("releases: a failing mark alone fails reconcile (so the run reports it)", async () => {
  const { repo } = releaseRepo(["0.1.7", "0.1.8"]);
  const gh = new Fake();
  gh.releaseList.push({ id: 73, tag: "t3code-v0.1.5", target: "x", name: "n", body: "an older set" });
  gh.latest = "t3code-v0.1.5"; // so 0.1.8 has to be marked
  gh.markLatest = async () => { throw new Error("PATCH releases: HTTP 502"); };
  await assert.rejects(reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], () => {}), /HTTP 502/);
  assert.ok(gh.releaseList.some((r) => r.tag === "t3code-v0.1.8"), "the creations still happened");
});

test("releases: a prerelease found by the re-read after a duplicate create isn't chosen", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const gh = new Fake();
  const create = gh.createRelease.bind(gh);
  gh.createRelease = async (r) => {
    if (r.tag === "t3code-v0.1.9") {
      gh.releaseList.push({ id: 80, ...r, body: "someone's prerelease", prerelease: true });
      throw new Error("POST releases: HTTP 422 already_exists");
    }
    return create(r);
  };
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.latest, "t3code-v0.1.8");
});

test("releases: versions compareVersions can't order", async () => {
  // One it can't read at all doesn't block latest moving to 0.1.9. With a
  // pair it can't order, the previous release is the one before in history.
  const { repo } = releaseRepo(["custom", "0.1.8", "0.1.9"]);
  const gh = new Fake();
  gh.releaseList.push({ id: 40, tag: "t3code-v0.1.8", target: "x", name: "n", body: "b" });
  gh.latest = "t3code-v0.1.8";
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.latest, "t3code-v0.1.9");
  assert.match(gh.releaseList.find((r) => r.tag === "t3code-vcustom")!.body, /## Release notes/);
  assert.match(gh.releaseList.find((r) => r.tag === "t3code-v0.1.9")!.body, /## Changed since t3code-v0\.1\.8/);
});

test("releases: a pin compareVersions can't read still gets its own release", async () => {
  // Main pins "custom", an exact match: no ordering needed.
  const { repo } = releaseRepo(["0.1.9", "custom"]);
  const gh = new Fake();
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.latest, "t3code-vcustom");
});

test("releases: a candidate that can't be ordered against the pin is skipped, not blocking", async () => {
  // No release for 0.2.0-bar; 0.2.0-foo can't be ordered against it; 0.1.9 is below.
  const { repo } = releaseRepo(["0.1.9", "0.2.0-foo", "0.2.0-bar"]);
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.2.0-bar": "f".repeat(40) };
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.latest, "t3code-v0.1.9");
});

test("releases: an unreadable candidate below the pin is skipped, not blocking a readable one", async () => {
  // No release for 0.2.0 (its tag is mismatched); "custom" can't be read; 0.1.9 can.
  const { repo } = releaseRepo(["custom", "0.1.9", "0.2.0"]);
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.2.0": "f".repeat(40) };
  await reconcile(gh, join(repo.work, ".github", "workflows"));
  assert.equal(gh.latest, "t3code-v0.1.9");
});

test("releases: an unreadable pin without its own release has nothing orderable below it: latest left, with a warning", async () => {
  const { repo } = releaseRepo(["0.1.9", "custom"]);
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-vcustom": "f".repeat(40) };
  const logged: string[] = [];
  await reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.marked, null, "nothing marked");
  assert.match(logged.join("\n"), /no release for custom or below it/);
});

test("releases: two below the pin that can't be ordered against each other leave latest, with a warning", async () => {
  const { repo } = releaseRepo(["0.1.9-a", "0.1.9-b", "0.2.0"]);
  const gh = new Fake();
  gh.refMap = { "refs/tags/t3code-v0.2.0": "f".repeat(40) };
  const logged: string[] = [];
  await reconcile(gh, join(repo.work, ".github", "workflows"), "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.marked, null, "nothing marked");
  assert.match(logged.join("\n"), /can't tell which of 0\.1\.9-a, 0\.1\.9-b below it is highest/);
});

test("releases: with none marked, GitHub's latest is the newest release; a hand-made one there is left", async () => {
  const { repo } = releaseRepo(["0.1.8", "0.1.9"]);
  const wf = join(repo.work, ".github", "workflows");
  const gh = new Fake();
  // The pin's release is already the newest, unmarked: GitHub calls it latest, so nothing is written.
  gh.releaseList.push({ id: 90, tag: "t3code-v0.1.8", target: "x", name: "n", body: "b" }, { id: 91, tag: "t3code-v0.1.9", target: "x", name: "n", body: "b" });
  await reconcile(gh, wf);
  assert.equal(gh.marked, null);
  assert.equal(gh.latest, "t3code-v0.1.9");
  // A release made by hand later, unmarked, is GitHub's latest now: left, with a warning.
  gh.releaseList.push({ id: 92, tag: "notes-2026", target: "x", name: "n", body: "b" });
  const logged: string[] = [];
  await reconcile(gh, wf, "HEAD", [], (m) => logged.push(m));
  assert.equal(gh.latest, "notes-2026");
  assert.match(logged.join("\n"), /Latest marker \(on notes-2026\) was set by hand/);
});

test("releases: the CLI writes its observations and fails when a release write fails", () => {
  const { repo } = releaseRepo(["0.1.9"]);
  /** Run reconcile.ts as the workflow does, with GitHub's API faked by a
   * fetch loaded first (`fail` makes creating a release answer 500). */
  const cli = (env: Record<string, string>, fail: boolean) => {
    const stub = join(tmp, `fetch-${fail}.mjs`);
    writeFileSync(stub, `
      globalThis.fetch = async (url, init) => {
        const u = new URL(String(url));
        if (${fail} && init?.method === "POST" && u.pathname.endsWith("/releases")) return new Response("boom", { status: 500 });
        if (u.pathname.endsWith("/releases/latest") || u.pathname.includes("/releases/tags/")) return new Response("not found", { status: 404 });
        if (u.pathname.endsWith("/releases")) return init?.method === "POST" ? Response.json({ id: 1, tag_name: "t3code-v0.1.9" }) : Response.json([]);
        if (u.pathname.includes("/matching-refs/tags")) return Response.json(${JSON.stringify([{ ref: "refs/tags/t3code-v0.1.9", object: { sha: repo.head() } }])});
        if (u.pathname.includes("/matching-refs/")) return Response.json([]);
        if (u.pathname.includes("/actions/workflows/")) return Response.json({ state: "active" });
        return Response.json({});
      };`);
    try {
      return { status: 0, stdout: execFileSync(process.execPath, ["--import", stub, join(cwd, "scripts", "ci", "reconcile.ts")],
        { cwd: repo.work, env: { ...process.env, GH_TOKEN: "t", GITHUB_REF: "", ...env }, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }) };
    } catch (e: any) {
      return { status: e.status, stdout: e.stdout };
    }
  };
  const dry = cli({ DRY_RUN: "true" }, false);
  assert.equal(dry.status, 0);
  assert.deepEqual(JSON.parse(dry.stdout).observations.map((o: any) => o.kind), ["tag-ok"]);
  assert.deepEqual(JSON.parse(dry.stdout).dryRun.map((a: any) => a.action), ["create_release", "mark_latest"]);
  const failed = cli({ DRY_RUN: "false" }, true);
  assert.equal(failed.status, 1);
  assert.deepEqual(JSON.parse(failed.stdout).observations.map((o: any) => o.kind), ["tag-ok"], "observations still written");
});
