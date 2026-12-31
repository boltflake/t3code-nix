// CI issue lifecycle, observation metadata and holds.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as issues from "../scripts/ci/issues.ts";
import { obs } from "../scripts/update.ts";
import { hours, now, states, tmp, useCiFixtures } from "./ci-helpers.ts";
import { Fake } from "./fake-gh.ts";

useCiFixtures();

test("issues: a recurrence opens a new issue and leaves the closed one untouched", async () => {
  const gh = new Fake();
  await issues.apply([obs("resolve-failed", "grok", null, "a\nb"), obs("resolve-failed", "grok", null, "c")], gh, now, "https://run/1");
  await issues.apply([obs("pass", "grok", "4")], gh, hours(1));
  const closedComments = gh.issueList[0].comments!.length;
  await issues.apply([obs("resolve-failed", "grok", null, "c")], gh, hours(2), "https://run/2");
  assert.deepEqual(await states(gh), ["closed", "open"]);
  assert.equal(gh.issueList[0].comments!.length, closedComments, "closed issue gets no comment");
  assert.match(gh.issueList[1].body, /\n```\nc\n```\n[\s\S]*First seen in https:\/\/run\/2$/);
  await issues.apply([obs("pass", "grok", "4")], gh, hours(3));
  await issues.apply([obs("resolve-failed", "grok", null, "cc\nd")], gh, hours(4), "https://run/4");
  assert.deepEqual(await states(gh), ["closed", "closed", "open"]);
  assert.match(gh.issueList[2].body, /\n```\ncc\nd\n```\n/);
});

/** A downgrade as the updater reports it: upstream moved `pkg` back. */
const down = (pkg: string, from: string, to: string, detail = `upstream moved ${pkg} back from ${from} to ${to}.`) =>
  ({ ...obs("downgrade", pkg, to, detail), from, to });

test("issues: a downgrade opens one, titled with the pulled version, holding nothing", async () => {
  const gh = new Fake();
  await issues.apply([down("codex", "0.9.0", "0.8.0")], gh, now);
  assert.deepEqual(gh.issueList.map((i) => [i.title, i.state]), [["downgrade: codex (0.9.0 pulled)", "open"]]);
  const meta = issues.metaOf(gh.issueList[0])!;
  assert.deepEqual([meta.key, meta.version, meta.from, meta.to], ["downgrade/codex/-", "0.9.0", "0.9.0", "0.8.0"]);
  assert.match(gh.issueList[0].body, /moved it back from ` 0\.9\.0 ` to ` 0\.8\.0 `/);
  assert.match(gh.issueList[0].body, /closes once codex is back at ` 0\.9\.0 ` or higher/);
  assert.deepEqual(issues.heldVersions(gh.issueList), [], "holds nothing");
  // The same move again: no comment, even after a day.
  await issues.apply([down("codex", "0.9.0", "0.8.0")], gh, hours(2));
  assert.equal(gh.issueList[0].comments!.length, 0);
  await issues.apply([down("codex", "0.9.0", "0.8.0")], gh, hours(25));
  assert.equal(gh.issueList[0].comments!.length, 0);
});

test("issues: a further downgrade keeps the higher pulled version; a higher one retitles", async () => {
  const gh = new Fake();
  await issues.apply([down("t3code", "0.2.0", "0.1.9")], gh, now);
  // 0.1.9 pulled too: still tracks 0.2.0, one comment, same title.
  await issues.apply([down("t3code", "0.1.9", "0.1.8")], gh, hours(1));
  let meta = issues.metaOf(gh.issueList[0])!;
  assert.deepEqual([meta.version, meta.from, meta.to], ["0.2.0", "0.1.9", "0.1.8"]);
  assert.equal(gh.issueList[0].comments!.length, 1);
  assert.equal(gh.issueList[0].title, "downgrade: t3code (0.2.0 pulled)");
  assert.match(gh.issueList[0].body, /from ` 0\.1\.9 ` to ` 0\.1\.8 `/, "the body follows the move");
  await issues.apply([down("t3code", "0.1.9", "0.1.8")], gh, hours(2)); // reported again: nothing
  assert.equal(gh.issueList[0].comments!.length, 1);
  // Main got to 0.2.1 and that was pulled before the issue closed: it tracks
  // 0.2.1 now, and the title follows.
  await issues.apply([down("t3code", "0.2.1", "0.1.8")], gh, hours(3));
  meta = issues.metaOf(gh.issueList[0])!;
  assert.equal(meta.version, "0.2.1");
  assert.equal(gh.issueList[0].title, "downgrade: t3code (0.2.1 pulled)");
  // A pulled version that can't be ordered against the tracked one keeps it.
  const odd = new Fake();
  await issues.apply([down("muse", "1.4.15-R2", "1.4.15-R1")], odd, now);
  await issues.apply([down("muse", "1.4.15-R3", "1.4.14-R9")], odd, hours(1));
  assert.equal(issues.metaOf(odd.issueList[0])!.version, "1.4.15-R2");
});

test("issues: the same pulled version moving to a new destination is a change", async () => {
  // 2.0.0 pulled, upstream back to 1.9.0; 1.9.0 fails its tests, so main stays
  // on 2.0.0; then 1.9.0 is pulled too: the move is now 2.0.0 to 1.8.0.
  const gh = new Fake();
  await issues.apply([down("codex", "2.0.0", "1.9.0")], gh, now);
  await issues.apply([down("codex", "2.0.0", "1.8.0")], gh, hours(1));
  const meta = issues.metaOf(gh.issueList[0])!;
  assert.deepEqual([meta.version, meta.from, meta.to], ["2.0.0", "2.0.0", "1.8.0"]);
  assert.match(gh.issueList[0].body, /from ` 2\.0\.0 ` to ` 1\.8\.0 `/);
  assert.equal(gh.issueList[0].comments!.length, 1);
});

test("issues: a downgrade closes on a pass at or above the pulled version, not below, nor on held", async () => {
  const gh = new Fake();
  await issues.apply([down("codex", "0.9.0", "0.8.0")], gh, now);
  await issues.apply([obs("pass", "codex", "0.8.0")], gh, hours(1)); // main on the lower one: not back
  await issues.apply([obs("held", "codex", "0.9.0")], gh, hours(2)); // upstream back, main not yet
  assert.equal(gh.issueList[0].state, "open");
  await issues.apply([obs("pass", "codex", "0.9.0")], gh, hours(3));
  assert.equal(gh.issueList[0].state, "closed");
  assert.match(gh.issueList[0].comments!.at(-1)!, /^Closing: back at 0\.9\.0\./);
  // Above it closes too.
  const up = new Fake();
  await issues.apply([down("fx", "2.0.0", "1.9.0")], up, now);
  await issues.apply([obs("pass", "fx", "2.1.0")], up, hours(1));
  assert.equal(up.issueList[0].state, "closed");
  // A nightly of the pulled one's base: can't be ordered against 0.2.0-nightly.5,
  // but above the destination, so it's back.
  const night = new Fake();
  await issues.apply([down("t3code-nightly", "0.2.0-nightly.5", "0.1.10-nightly.9")], night, now);
  await issues.apply([obs("pass", "t3code-nightly", "0.1.10-nightly.9")], night, hours(1));
  assert.equal(night.issueList[0].state, "open");
  await issues.apply([obs("pass", "t3code-nightly", "0.2.0-nightly.6")], night, hours(2));
  assert.equal(night.issueList[0].state, "closed");
  // A release ordered against a prerelease of its own base: 0.2.0-nightly.6 is below 0.2.0.
  const ordered = new Fake();
  await issues.apply([down("t3code-nightly", "0.2.0", "0.1.10-nightly.9")], ordered, now);
  await issues.apply([obs("pass", "t3code-nightly", "0.2.0-nightly.6")], ordered, hours(1));
  assert.equal(ordered.issueList[0].state, "open", "waits for 0.2.0 or a higher base");
  await issues.apply([obs("pass", "t3code-nightly", "0.2.1-nightly.1")], ordered, hours(2));
  assert.equal(ordered.issueList[0].state, "closed");
});

test("issues: one pull on the latest channel opens an issue per pin it moved, each titled with the pull", async () => {
  // The latest channel's two pins; the nightly pins carry nightlies only.
  const gh = new Fake();
  await issues.apply(["t3code", "t3"].map((p) => down(p, "0.2.0", "0.1.9")), gh, now);
  assert.deepEqual(gh.issueList.map((i) => i.title), ["t3code", "t3"].map((p) => `downgrade: ${p} (0.2.0 pulled)`));
  await issues.apply([obs("pass", "t3code", "0.2.0"), obs("pass", "t3", "0.2.0")], gh, hours(1));
  assert.deepEqual(await states(gh), ["closed", "closed"]);
});

test("issues: a downgrade opens a new issue on a later move or after a hand close", async () => {
  const gh = new Fake();
  await issues.apply([down("grok", "2.0.0", "1.9.0")], gh, now);
  await issues.apply([obs("pass", "grok", "2.1.0")], gh, hours(1));
  assert.equal(gh.issueList[0].state, "closed");
  // Pulled again later, from a lower version: a new issue starts over with that move.
  await issues.apply([down("grok", "1.9.5", "1.9.0")], gh, hours(2));
  assert.deepEqual(await states(gh), ["closed", "open"]);
  assert.equal(issues.metaOf(gh.issueList[1])!.version, "1.9.5");
  assert.equal(gh.issueList[1].title, "downgrade: grok (1.9.5 pulled)");
  // Closed by hand while the move still stands: the next report opens a new issue.
  gh.issueList[1].state = "closed";
  await issues.apply([down("grok", "1.9.5", "1.9.0")], gh, hours(3));
  assert.deepEqual(await states(gh), ["closed", "closed", "open"]);
  assert.equal(gh.issueList[2].title, "downgrade: grok (1.9.5 pulled)");
});

test("issues: a downgrade from an earlier reading changes nothing; its package gone closes it", async () => {
  const t = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();
  const gh = new Fake();
  await issues.apply([down("pi", "3.0.0", "2.0.0")], gh, now, "", null, t(10));
  await issues.apply([down("pi", "4.0.0", "2.0.0")], gh, hours(1), "", null, t(5));
  assert.equal(issues.metaOf(gh.issueList[0])!.version, "3.0.0");
  await issues.apply([obs("pass", "pi", "3.0.0")], gh, hours(2), "", null, t(8));
  assert.equal(gh.issueList[0].state, "open", "an earlier reading's pass doesn't close it");
  await issues.apply([], gh, hours(3), "", new Set(["codex"]), t(20));
  assert.equal(gh.issueList[0].state, "closed");
});

test("issues: a downgrade's move fields are checked like the rest of the metadata", async () => {
  const body = (extra: object) => `<!-- t3code-nix: ${JSON.stringify({ key: "downgrade/fx/-", version: "2", ...extra })} -->`;
  assert.equal(issues.metaOf({ number: 1, title: "t", body: body({ from: 5 }), state: "open" }), null);
  assert.equal(issues.metaOf({ number: 1, title: "t", body: body({ to: ["x"] }), state: "open" }), null);
  const none = issues.metaOf({ number: 1, title: "t", body: body({}), state: "open" })!;
  assert.deepEqual([none.from, none.to], [undefined, undefined], "an issue without them has no last move");
  // Other kinds' metadata doesn't grow the fields.
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "d")], gh, now);
  assert.doesNotMatch(gh.issueList[0].body, /"from"|"to"/);
});

test("issues: several update-failed in one run: one issue, details joined in a fixed order", async () => {
  const a = obs("update-failed", null, null, "a job failed or was cancelled");
  const b = obs("update-failed", null, null, "no complete test result for grok (no result for aarch64-linux); not held, the next run retries");
  const one = new Fake(), two = new Fake();
  await issues.apply([a, b], one, now);
  await issues.apply([b, a], two, now);
  assert.equal(one.issueList.length, 1);
  assert.equal(one.issueList[0].body, two.issueList[0].body);
  assert.match(one.issueList[0].body, /no complete test result for grok/);
  assert.match(one.issueList[0].body, /a job failed or was cancelled/);
  await issues.apply([b, a], one, hours(1)); // the same again: no "Changed" comment
  assert.equal(one.issueList[0].comments!.length, 0);
  // Many long distinct details for one key: capped, whatever the order.
  const long = [0, 1, 2, 3, 4].map((i) => obs("update-failed", null, "x86_64-linux", `${i}`.repeat(issues.DETAIL_MAX)));
  const four = new Fake(), five = new Fake();
  await issues.apply(long, four, now);
  await issues.apply([...long].reverse(), five, now);
  assert.equal(issues.metaOf(four.issueList[0])!.detail.length, 3 * issues.DETAIL_MAX);
  assert.equal(four.issueList[0].body, five.issueList[0].body);
  // A lone detail, lines and all, is kept as it is.
  const html = 'GET https://x/y: Unexpected token \'<\', "\n<html>\n<head>\n<html>"... is not valid JSON';
  const three = new Fake();
  await issues.apply([obs("resolve-failed", "grok", null, html)], three, now);
  assert.ok(three.issueList[0].body.includes(html));
});

test("issues: upstream text can't break the metadata, ping anyone or run long", async () => {
  const gh = new Fake();
  const nasty = "GraphQL: {\"a\":1} --> <b>hi</b> ```x``` @someone " + "y".repeat(5000);
  const o = obs("resolve-failed", "grok", null, nasty);
  for (let i = 0; i < 3; i++) await issues.apply([o], gh, hours(i * 30), "https://run");
  // One open issue while active, never a duplicate.
  assert.equal(gh.issueList.length, 1);
  const issue = gh.issueList[0];
  const meta = issues.metaOf(issue)!;
  assert.equal(meta.detail, nasty.slice(0, issues.DETAIL_MAX));
  const hidden = /<!-- t3code-nix: (.*?) -->/s.exec(issue.body)![1];
  assert.ok(!hidden.includes("-->") && !hidden.includes("<"), "the metadata can't end early");
  // Shown in a code block longer than any backtick run inside it.
  assert.match(issue.body, /\n````\nGraphQL: .*@someone y+\n````\n/);
  await issues.apply([obs("pass", "grok", "4")], gh, hours(100));
  await issues.apply([o], gh, hours(101), "https://run"); // back: a new issue quotes it safely too
  assert.deepEqual(await states(gh), ["closed", "open"]);
  assert.match(gh.issueList[1].body, /\n````\nGraphQL: .*@someone y+\n````\n[\s\S]*First seen in https:\/\/run$/);
});

test("issues: a detail with $& survives a metadata update", async () => {
  const gh = new Fake();
  const stalled = obs("watcher-stalled", null, null, "/health: upstream said $& and $` and $'");
  await issues.apply([stalled], gh, now);
  await issues.apply([obs("watcher-healthy", null, null, "")], gh, hours(1)); // rewrites the metadata (clean count)
  const meta = issues.metaOf(gh.issueList[0]);
  assert.equal(meta?.detail, stalled.detail);
  await issues.apply([stalled], gh, hours(2));
  assert.equal(gh.issueList.length, 1);
});

test("issues: an empty observations file (a crashed script's) is skipped, the rest read", () => {
  const dir = mkdtempSync(join(tmpdir(), "obs-"));
  try {
    writeFileSync(join(dir, "a.json"), "");
    writeFileSync(join(dir, "b.json"), JSON.stringify({ observations: [obs("pass", "grok", "1")] }));
    writeFileSync(join(dir, "c.json"), JSON.stringify([obs("pass", "fx", "2")]));
    const warned: string[] = [];
    const got = issues.readObservations(["a.json", "b.json", "c.json"].map((f) => join(dir, f)), (m) => warned.push(m));
    assert.deepEqual(got.map((o) => o.package), ["grok", "fx"]);
    assert.match(warned[0], /a\.json is empty; skipped/);
    writeFileSync(join(dir, "d.json"), "{not json");
    assert.throws(() => issues.readObservations([join(dir, "d.json")]));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("issues: lifecycle", async () => {
  const gh = new Fake();
  const fail = obs("test-failed", "grok", "2", "d");
  await issues.apply([fail], gh, now);
  assert.deepEqual(await states(gh), ["open"]);
  await issues.apply([fail], gh, hours(2)); // same: nothing
  assert.equal(gh.issueList[0].comments!.length, 0);
  await issues.apply([fail], gh, hours(25)); // a day later: still no reminder comment
  assert.equal(gh.issueList[0].comments!.length, 0);
  await issues.apply([obs("test-failed", "grok", "3", "d")], gh, hours(26)); // version-only bump: updates body/hold quietly
  assert.deepEqual([gh.issueList.length, gh.issueList[0].comments!.length], [1, 0]);
  assert.deepEqual(issues.heldVersions(gh.issueList), [{ package: "grok", version: "3" }]);
  await issues.apply([obs("test-failed", "grok", "3", "e")], gh, hours(26.5)); // detail changed: comment, not a new issue
  assert.deepEqual([gh.issueList.length, gh.issueList[0].comments!.length], [1, 1]);
  assert.equal(gh.issueList[0].comments!.at(-1), "Changed:\n\n```\ne\n```");
  await issues.apply([obs("resolve-failed", "grok")], gh, hours(27)); // an error isn't recovery
  assert.equal(gh.issueList[0].state, "open");
  await issues.apply([obs("pass", "grok", "4")], gh, hours(28)); // pass for a newer version: superseded
  assert.equal(gh.issueList[0].state, "closed");
  assert.match(gh.issueList[0].comments!.at(-1)!, /superseded/);
  await issues.apply([obs("test-failed", "grok", "5", "d")], gh, hours(29)); // recurrence opens a new issue
  assert.deepEqual(gh.issueList.filter((i) => i.title.startsWith("test-failed")).map((i) => i.state), ["closed", "open"]);
});

test("issues: version-only bumps update body and metadata quietly, with no daily reminders", async () => {
  const gh = new Fake();
  const detail = "fails on its own on top of main: t3-nightly-smoke";
  await issues.apply([obs("test-failed", "t3code-nightly", "0.1.17-nightly.20261214.6195", detail)], gh, now, "https://run/1");
  assert.equal(gh.issueList[0].comments!.length, 0);
  // Consecutive nightly bumps with the exact same detail: body and meta move,
  // First seen is preserved, Latest seen tracks the run, and no comment posts.
  for (const [h, v, r] of [[4, "0.1.17-nightly.20261214.6214", "https://run/2"],
    [8, "0.1.17-nightly.20261214.6233", "https://run/3"],
    [12, "0.1.17-nightly.20261214.6235", "https://run/4"]] as const) {
    await issues.apply([obs("test-failed", "t3code-nightly", v, detail)], gh, hours(h), r);
  }
  assert.equal(gh.issueList[0].comments!.length, 0);
  assert.equal(issues.metaOf(gh.issueList[0])!.version, "0.1.17-nightly.20261214.6235");
  assert.match(gh.issueList[0].body, /version ` 0\.1\.17-nightly\.20261214\.6235 `/);
  assert.match(gh.issueList[0].body, /First seen in https:\/\/run\/1\nLatest seen in https:\/\/run\/4$/);
  // At 24h, a version-only bump still posts no reminder comment.
  await issues.apply([obs("test-failed", "t3code-nightly", "0.1.17-nightly.20261214.6240", detail)], gh, hours(24), "https://run/5");
  assert.equal(gh.issueList[0].comments!.length, 0);
  assert.equal(issues.metaOf(gh.issueList[0])!.version, "0.1.17-nightly.20261214.6240");
  assert.match(gh.issueList[0].body, /First seen in https:\/\/run\/1\nLatest seen in https:\/\/run\/5$/);
  // When both detail and version change, the Changed comment names the new version.
  const other = "fails on its own on top of main: desktop-smoke-nightly";
  await issues.apply([obs("test-failed", "t3code-nightly", "0.1.17-nightly.20261214.6241", other)], gh, hours(25), "https://run/6");
  assert.equal(gh.issueList[0].comments!.at(-1),
    "Changed at ` 0.1.17-nightly.20261214.6241 `:\n\n```\n" + other + "\n```\n\nhttps://run/6");
  // When only detail changes (same version), no version prefix is added.
  await issues.apply([obs("test-failed", "t3code-nightly", "0.1.17-nightly.20261214.6241", "fails on its own on top of main: other")], gh, hours(26), "https://run/7");
  assert.equal(gh.issueList[0].comments!.at(-1), "Changed:\n\n```\nfails on its own on top of main: other\n```\n\nhttps://run/7");
  // Detail cleared with a new version: no empty code block or dangling colon;
  // unsafe version text stays inside its code span.
  await issues.apply([obs("test-failed", "t3code-nightly", "`@someone`", "")], gh, hours(27), "https://run/8");
  assert.equal(gh.issueList[0].comments!.at(-1), "Changed at `` `@someone` ``. https://run/8");
  // A body without a First seen trailer still gains Latest seen on re-render.
  const legacy = new Fake();
  await issues.apply([obs("test-failed", "t3code", "1.0.0", detail)], legacy, now);
  assert.doesNotMatch(legacy.issueList[0].body, /seen in/);
  await issues.apply([obs("test-failed", "t3code", "1.0.1", detail)], legacy, hours(2), "https://run/9");
  assert.equal(legacy.issueList[0].comments!.length, 0);
  assert.match(legacy.issueList[0].body, /\n\nLatest seen in https:\/\/run\/9$/);
});

test("issues: an earlier reading of upstream never moves, closes or resurrects a problem", async () => {
  // A re-run of an old run's failed jobs keeps its reading, so its issues job
  // can come after a newer run's; run IDs follow dispatch order, and upstream
  // can roll back: only when each run read upstream orders their news.
  const t = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();
  const held = (gh: Fake) => issues.heldVersions(gh.issueList);
  // An earlier reading's failure doesn't move the hold, whatever the version.
  let gh = new Fake();
  await issues.apply([obs("test-failed", "codex", "3.0", "fails")], gh, now, "", null, t(10));
  await issues.apply([obs("test-failed", "codex", "2.0", "fails")], gh, hours(1), "", null, t(5));
  assert.deepEqual(held(gh), [{ package: "codex", version: "3.0" }]);
  // An earlier reading's pass never closes a later failure (a run that
  // waited in the queue read upstream first, though dispatched later).
  gh = new Fake();
  await issues.apply([obs("test-failed", "codex", "2.0", "fails")], gh, now, "", null, t(10));
  await issues.apply([obs("pass", "codex", "1.0")], gh, hours(1), "", null, t(5));
  assert.equal(gh.issueList[0].state, "open");
  // Upstream rolls back from 3.0 to 2.0: the later reading wins, the old
  // failure closes, and a failure of 2.0 then holds 2.0.
  gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "3.0.0", "fails")], gh, now, "", null, t(10));
  await issues.apply([obs("pass", "grok", "2.0.0")], gh, hours(1), "", null, t(20));
  assert.equal(gh.issueList[0].state, "closed");
  await issues.apply([obs("test-failed", "grok", "2.0.0", "fails")], gh, hours(2), "", null, t(30));
  assert.deepEqual(held(gh), [{ package: "grok", version: "2.0.0" }]);
  // A late failure from an earlier reading doesn't open a new issue after a
  // later one closed it, even about a newer version.
  gh = new Fake();
  await issues.apply([obs("test-failed", "fx", "1.0.0", "fails")], gh, now, "", null, t(10));
  await issues.apply([obs("pass", "fx", "2.0.0")], gh, hours(1), "", null, t(20));
  assert.equal(gh.issueList[0].state, "closed");
  assert.equal(issues.metaOf(gh.issueList[0])!.seen, t(20), "the close is recorded");
  await issues.apply([obs("test-failed", "fx", "2.0.0", "fails")], gh, hours(2), "", null, t(15));
  assert.deepEqual(await states(gh), ["closed"]);
  await issues.apply([obs("test-failed", "fx", "2.0.0", "fails")], gh, hours(3), "", null, t(25));
  assert.deepEqual(await states(gh), ["closed", "open"], "a later reading opens a new issue");
  // The same version: an earlier reading changes nothing; a later one is
  // recorded even with nothing else new.
  gh = new Fake();
  await issues.apply([obs("test-failed", "pi", "3", "d")], gh, now, "", null, t(10));
  await issues.apply([obs("test-passed", "pi", "3")], gh, hours(1), "", null, t(5));
  assert.equal(gh.issueList[0].state, "open");
  await issues.apply([obs("test-failed", "pi", "3", "e")], gh, hours(2), "", null, t(8));
  assert.deepEqual([issues.metaOf(gh.issueList[0])!.seen, issues.metaOf(gh.issueList[0])!.detail], [t(10), "d"]);
  await issues.apply([obs("test-failed", "pi", "3", "d")], gh, hours(3), "", null, t(40));
  assert.equal(issues.metaOf(gh.issueList[0])!.seen, t(40));
  await issues.apply([obs("test-passed", "pi", "3")], gh, hours(4), "", null, t(30));
  assert.equal(gh.issueList[0].state, "open", "30 is earlier than 40");
  await issues.apply([obs("test-passed", "pi", "3")], gh, hours(5), "", null, t(50));
  assert.equal(gh.issueList[0].state, "closed");
  // Without a reading time (an issue from before, or local use): as before.
  const old = new Fake();
  await issues.apply([obs("test-failed", "kiro-cli", "2", "d")], old, now);
  assert.equal(issues.metaOf(old.issueList[0])!.seen, null);
  await issues.apply([obs("test-passed", "kiro-cli", "2")], old, hours(1), "", null, t(1));
  assert.equal(old.issueList[0].state, "closed");
  // An unreadable reading time turns ordering off for that run, nothing worse.
  const odd = new Fake();
  await issues.apply([obs("test-failed", "kiro-cli", "2", "d")], odd, now, "", null, "not a time");
  assert.equal(issues.metaOf(odd.issueList[0])!.seen, null);
  // A reading time that isn't a date makes the metadata malformed.
  for (const seen of [5, "yesterday", ""]) {
    const body = `<!-- t3code-nix: ${JSON.stringify({ key: "test-failed/fx/-", version: "2", seen })} -->`;
    assert.equal(issues.metaOf({ number: 1, title: "t", body, state: "open" }), null, String(seen));
  }
});

test("issues: repeated failing runs open one issue and post no daily reminders", async () => {
  const gh = new Fake();
  const failed = { kind: "update-failed", package: null, channel: null, version: null, detail: "a job failed or was cancelled" };
  for (let run = 1; run <= 5; run++) {
    const at = new Date(now.getTime() + run * 60_000);
    await issues.apply([failed], gh, at, `https://github.com/o/r/actions/runs/${run}`, null, at.toISOString());
  }
  assert.equal(gh.issueList.length, 1);
  assert.equal(gh.issueList[0].comments!.length, 0);
  assert.match(gh.issueList[0].body, /First seen in https:\/\/github\.com\/o\/r\/actions\/runs\/1$/);
  // A day later the same report posts no reminder, and still records its reading.
  const later = hours(25);
  await issues.apply([failed], gh, later, "https://github.com/o/r/actions/runs/9", null, later.toISOString());
  assert.equal(gh.issueList[0].comments!.length, 0);
  assert.equal(issues.metaOf(gh.issueList[0])!.seen, later.toISOString());
});

test("issues: a package dropped in an earlier checkout doesn't close a later reading's hold", async () => {
  // A run read upstream before a provider was added (its issues job re-run
  // later); a later run then held that provider's failing version.
  const t = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();
  const gh = new Fake();
  await issues.apply([obs("test-failed", "newp", "2.0", "fails")], gh, now, "", new Set(["newp"]), t(6));
  await issues.apply([], gh, hours(1), "", new Set(["codex"]), t(0));
  assert.equal(gh.issueList[0].state, "open");
  assert.deepEqual(issues.heldVersions(gh.issueList), [{ package: "newp", version: "2.0" }]);
  // A later reading without the package does close it.
  await issues.apply([], gh, hours(2), "", new Set(["codex"]), t(10));
  assert.equal(gh.issueList[0].state, "closed");
  assert.match(gh.issueList[0].comments!.at(-1)!, /no longer packaged/);
});

test("issues: a run's own failure counts whenever it arrives", async () => {
  // A run that read upstream earlier fails after a later-reading run's
  // success closed update-failed: its failure is still reported.
  const t = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();
  const failed = { kind: "update-failed", package: null, channel: null, version: null, detail: "a job failed or was cancelled" };
  const ok = { kind: "run-ok", package: null, channel: null, version: null, detail: "" };
  const gh = new Fake();
  await issues.apply([failed], gh, now, "", null, t(0));
  await issues.apply([ok], gh, hours(1), "", null, t(20));
  assert.equal(gh.issueList[0].state, "closed");
  await issues.apply([failed], gh, hours(2), "", null, t(10));
  assert.deepEqual(await states(gh), ["closed", "open"]);
  // The same reading time (a re-run of the issues job) counts.
  await issues.apply([ok], gh, hours(3), "", null, t(20));
  assert.deepEqual(await states(gh), ["closed", "closed"]);
  // An earlier reading's own failure opens a new issue, but doesn't drag its
  // recorded reading back: a still-earlier success arriving late can't close it.
  await issues.apply([failed], gh, hours(4), "", null, t(12));
  assert.deepEqual([await states(gh), issues.metaOf(gh.issueList[2])!.seen], [["closed", "closed", "open"], t(20)]);
  await issues.apply([ok], gh, hours(5), "", null, t(15));
  assert.equal(gh.issueList[2].state, "open");
});

test("issues: a hand or PR close blocks stale runs read before closed_at, but not later readings", async () => {
  const t = (m: number) => new Date(now.getTime() + m * 60_000).toISOString();
  const gh = new Fake();
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], gh, now, "", null, t(10));
  // Closed by a PR merge at t(20): meta.seen is still t(10), closed_at is t(20).
  gh.issueList[0].state = "closed";
  gh.issueList[0].closed_at = t(20);
  // A run that read upstream at t(15) (after t(10), before t(20)) does not file a new issue.
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], gh, hours(1), "", null, t(15));
  assert.deepEqual(await states(gh), ["closed"]);
  // A run that read upstream at or after t(20) does open a fresh issue.
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], gh, hours(2), "", null, t(20));
  assert.deepEqual(await states(gh), ["closed", "open"]);
  // Missing closed_at falls back to meta.seen ordering.
  const noClosedAt = new Fake();
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], noClosedAt, now, "", null, t(10));
  noClosedAt.issueList[0].state = "closed";
  noClosedAt.issueList[0].closed_at = null;
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], noClosedAt, hours(1), "", null, t(5));
  assert.deepEqual(await states(noClosedAt), ["closed"]);
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], noClosedAt, hours(2), "", null, t(15));
  assert.deepEqual(await states(noClosedAt), ["closed", "open"]);
  // Bot-closed issue with Fake.clock: both meta.seen and closed_at are set,
  // and an older closed issue re-closed later also guards against stale runs.
  const timed = new Fake();
  let clock = now;
  timed.clock = () => clock;
  await issues.apply([obs("test-failed", "t3-nightly", "1.0", "fails")], timed, now, "", null, t(10));
  clock = new Date(now.getTime() + 30 * 60_000);
  await issues.apply([obs("pass", "t3-nightly", "1.0")], timed, clock, "", null, t(20));
  assert.equal(timed.issueList[0].closed_at, t(30));
  // Seen at t(25): newer than meta.seen (t(20)) but earlier than closed_at (t(30)).
  await issues.apply([obs("test-failed", "t3-nightly", "1.1", "fails")], timed, hours(1), "", null, t(25));
  assert.deepEqual(await states(timed), ["closed"]);
  // Newer than both meta.seen and closed_at opens a new issue.
  await issues.apply([obs("test-failed", "t3-nightly", "1.1", "fails")], timed, hours(2), "", null, t(35));
  assert.deepEqual(await states(timed), ["closed", "open"]);
});

test("issues: --moved drops base verdicts and disables the dropped-package sweep end to end", async () => {
  const all = [
    obs("test-failed", "t3-nightly", "1", "d"),
    obs("combination-failed", "t3-nightly", "1", "d"),
    obs("env-broken", null, null, "d"),
    obs("stable-broken", null, null, "d"),
    obs("test-passed", "t3-nightly", "1"),
    obs("env-ok", null, null),
    obs("stable-ok", null, null),
    obs("resolve-failed", "grok", null, "net"),
    obs("redispatched", null, null, "main moved"),
    obs("update-failed", null, null, "cap"),
    obs("tag-mismatch", null, "1", "tag"),
  ];
  const warned: string[] = [];
  const kept = issues.dropStaleVerdicts(all, (m) => warned.push(m));
  assert.deepEqual(kept.map((o) => o.kind), ["test-passed", "env-ok", "stable-ok", "resolve-failed", "redispatched", "update-failed", "tag-mismatch"]);
  assert.equal(warned.length, 1);
  assert.match(warned[0], /test-failed\/t3-nightly\/-/);
  assert.match(warned[0], /stable-broken\/-\/-/);
  assert.equal(issues.packagesFor({ SEEN_AT: now.toISOString() }, join(import.meta.dirname, "..", "versions"), ["grok"], true), null);
  // End-to-end runCli check: --moved drops test-failed, keeps resolve-failed,
  // and skips the dropped-package sweep so a newer package's issue stays open.
  const gh = new Fake();
  await issues.apply([obs("resolve-failed", "newer-pkg", null, "net")], gh, now, "", new Set(["newer-pkg"]), now.toISOString());
  const obsPath = join(tmp, "obs.json");
  writeFileSync(obsPath, JSON.stringify({ observations: [obs("test-failed", "t3-nightly", "1", "d"), obs("resolve-failed", "grok", null, "net")] }));
  const cliWarned: string[] = [];
  await issues.runCli([obsPath, "--moved"], gh, { SEEN_AT: hours(1).toISOString() }, hours(1),
    join(import.meta.dirname, "..", "versions"), ["grok"], (m) => cliWarned.push(m));
  assert.deepEqual(gh.issueList.map((i) => [i.title, i.state]), [
    ["resolve-failed: newer-pkg", "open"],
    ["resolve-failed: grok", "open"],
  ]);
  assert.equal(cliWarned.length, 1);
  assert.match(cliWarned[0], /test-failed\/t3-nightly\/-/);
});

test("issues: no daily reminders, and legacy reminded metadata is accepted and dropped on edit", async () => {
  const gh = new Fake();
  const fail = obs("test-failed", "grok", "2", "d");
  await issues.apply([fail], gh, now);
  assert.ok(!gh.issueList[0].body.includes('"reminded"'), "new issues don't write reminded");
  for (const h of [24, 48, 168]) {
    await issues.apply([fail], gh, hours(h));
    assert.equal(gh.issueList[0].comments!.length, 0, `no reminder after ${h}h`);
  }
  // Existing issues with legacy `reminded` (ISO timestamp, null, or anything)
  // are still accepted by metaOf and lose the key on the next edit.
  const legacy = new Fake();
  legacy.issueList.push({
    number: 1, title: "test-failed: grok", state: "open", comments: [],
    body: `<!-- t3code-nix: ${JSON.stringify({ clean: 0, detail: "d", key: "test-failed/grok/-", reminded: "2026-11-01T00:00:00Z", seen: null, version: "2" })} -->\nold`,
  });
  assert.equal(issues.metaOf(legacy.issueList[0])?.key, "test-failed/grok/-");
  await issues.apply([obs("test-failed", "grok", "3", "d")], legacy, hours(48));
  assert.equal(legacy.issueList[0].comments!.length, 0);
  assert.ok(!legacy.issueList[0].body.includes('"reminded"'), "dropped on edit");
  assert.equal(issues.metaOf(legacy.issueList[0])?.version, "3");
});

test("issues: SEEN_AT reaches the issues job (update.yml), else now", () => {
  const at = new Date("2026-11-13T12:00:00Z");
  assert.equal(issues.seenAt({ SEEN_AT: "2026-11-13T11:00:00.123Z" }, at), "2026-11-13T11:00:00.123Z");
  assert.equal(issues.seenAt({}, at), at.toISOString());
  assert.equal(issues.seenAt({ SEEN_AT: "" }, at), at.toISOString(), "a run that never resolved");
  const wf = readFileSync(join(import.meta.dirname, "..", ".github", "workflows", "update.yml"), "utf8");
  assert.ok(wf.includes('echo "seen-at=$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)" >> "$GITHUB_OUTPUT"'), "resolve records it");
  assert.ok(wf.includes("seen-at: ${{ steps.resolve.outputs.seen-at }}"), "as a job output");
  assert.ok(wf.includes("SEEN_AT: ${{ needs.resolve.outputs.seen-at }}"), "and hands it to issues.ts");
  assert.ok(wf.indexOf('echo "seen-at=') < wf.indexOf("node scripts/update.ts"), "stamped before the read");
  // The package sweep only for a run that read upstream.
  const dir = join(tmp, "versions");
  mkdirSync(dir);
  writeFileSync(join(dir, "codex.json"), "{}");
  assert.deepEqual(issues.packagesFor({ SEEN_AT: "2026-11-13T11:00:00Z" }, dir, []), new Set(["codex"]));
  // The updater's list too: a package new on main before its first pin.
  assert.deepEqual(issues.packagesFor({ SEEN_AT: "2026-11-13T11:00:00Z" }, dir, ["newp"]), new Set(["codex", "newp"]));
  assert.ok(issues.packagesFor({ SEEN_AT: "2026-11-13T11:00:00Z" }, dir)!.has("grok"), "by default, update.ts's packages");
  assert.equal(issues.packagesFor({}, dir), null);
  assert.equal(issues.packagesFor({ SEEN_AT: "" }, dir), null);
  // Never in a re-run, whose checkout may predate a package.
  assert.deepEqual(issues.packagesFor({ SEEN_AT: "2026-11-13T11:00:00Z", GITHUB_RUN_ATTEMPT: "1" }, dir, []), new Set(["codex"]));
  assert.equal(issues.packagesFor({ SEEN_AT: "2026-11-13T11:00:00Z", GITHUB_RUN_ATTEMPT: "2" }, dir), null);
});

test("issues: evidence closes only the kinds it proves, and never comments on a closed issue", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "d"), obs("update-lag", "grok", "2", "late")], gh, now);
  await issues.apply([obs("test-passed", "grok", "2")], gh, hours(1));
  const byTitle = Object.fromEntries(gh.issueList.map((i) => [i.title, i]));
  assert.equal(byTitle["test-failed: grok"].state, "closed");
  assert.equal(byTitle["update-lag: grok"].state, "open", "test-passed doesn't prove the lag is over");
  const comments = byTitle["test-failed: grok"].comments!.length;
  await issues.apply([obs("test-passed", "grok", "2")], gh, hours(2));
  assert.equal(byTitle["test-failed: grok"].comments!.length, comments, "a closed issue isn't closed again");
});

test("issues: a version with backticks, HTML or @mentions stays inside its code span", async () => {
  const gh = new Fake();
  await issues.apply([obs("no-match", "t3code-releases", "x`@octocat<b>hi</b>`", "fits no channel rule")], gh, now);
  const line = gh.issueList[0].body.split("\n")[1];
  assert.equal(line, "**no-match** for t3code-releases, version `` x`@octocat<b>hi</b>` ``");
  assert.equal(issues.metaOf(gh.issueList[0])!.version, "x`@octocat<b>hi</b>`");
});

test("issues: a test failure closes on test-passed, or on a pass (the pin is then on main)", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "d")], gh, now);
  await issues.apply([obs("test-passed", "grok", "2")], gh, now);
  assert.deepEqual(await states(gh), ["closed"]);
  await issues.apply([obs("test-failed", "codex", "3", "d")], gh, now);
  await issues.apply([obs("pass", "codex", "3")], gh, now); // a lost test-passed, healed
  assert.deepEqual(await states(gh), ["closed", "closed"]);
});

test("issues: cache success on one system doesn't close the other", async () => {
  const gh = new Fake();
  await issues.apply([obs("nondeterministic", "codex", null, "d", "aarch64-linux")], gh, now);
  await issues.apply([obs("cache-ok", null, null, "", "x86_64-linux")], gh, now);
  assert.deepEqual(await states(gh), ["open"]);
  await issues.apply([obs("cache-ok", null, null, "", "aarch64-linux")], gh, now);
  assert.deepEqual(await states(gh), ["closed"]);
});

test("issues: a removed package closes; non-package issues survive", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "oldtool", "1"), obs("test-failed", "nixpkgs", "abc"), obs("update-failed", "issues-job")], gh, now);
  await issues.apply([], gh, now, "", new Set(["codex"]));
  assert.deepEqual(await states(gh), ["closed", "open", "open"]);
  await issues.apply([obs("run-ok")], gh, now);
  assert.deepEqual(await states(gh), ["closed", "open", "closed"]);
});

test("issues: a watcher issue closes after three healthy checks", async () => {
  const gh = new Fake();
  await issues.apply([obs("watcher-stalled")], gh, now);
  for (const h of [1, 2]) {
    await issues.apply([obs("watcher-healthy")], gh, hours(h));
    assert.deepEqual(await states(gh), ["open"]);
  }
  await issues.apply([obs("watcher-healthy")], gh, hours(3));
  assert.deepEqual(await states(gh), ["closed"]);
});

test("issues: a problem and its evidence in one run keep it open", async () => {
  const gh = new Fake();
  await issues.apply([obs("latest-mismatch", "codex", "1")], gh, now);
  await issues.apply([obs("latest-mismatch", "codex", "1"), obs("latest-match", "codex", "1")], gh, hours(1));
  assert.deepEqual(await states(gh), ["open"]);
});

test("issues: held versions come from open hold issues only", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "d"), obs("combination-failed", "muse", "1.4", "d"),
    obs("integrity", "codex", "1.0", "d"), obs("no-match", "t3code-releases", "v9", "d"),
    obs("latest-mismatch", "codex", "0.1", "d"), obs("env-broken", null, null, "d")], gh, now);
  await issues.apply([obs("test-passed", "grok", "2")], gh, now); // grok's hold closes
  assert.deepEqual(issues.heldVersions(await gh.issues()), [{ package: "muse", version: "1.4" }]);
});

test("issues: releases-ok closes the release stream's problems, never a t3code pin's", async () => {
  const gh = new Fake();
  await issues.apply([obs("no-match", "t3code-releases", "v9", "d", "nightly"), obs("resolve-failed", "t3code-releases", null, "d"),
    obs("resolve-failed", "t3code", "v1", "d"), obs("integrity", "t3code-nightly", "v9", "d")], gh, now);
  await issues.apply([obs("releases-ok", "t3code-releases", null, "")], gh, hours(1), "", new Set(["t3code", "t3code-nightly"]));
  assert.deepEqual(await states(gh), ["closed", "closed", "open", "open"]);
});

test("issues: npm-ok closes npm's resolve failure only", async () => {
  const gh = new Fake();
  await issues.apply([obs("resolve-failed", "codex", null, "d", "npm"), obs("resolve-failed", "codex", null, "d")], gh, now);
  await issues.apply([obs("npm-ok", "codex", null, "", "npm")], gh, hours(1));
  assert.deepEqual(await states(gh), ["closed", "open"]);
  await issues.apply([obs("pass", "codex", "1")], gh, hours(2));
  assert.deepEqual(await states(gh), ["closed", "closed"]);
});

test("issues: the same problem twice in one run is one issue, and the last one stands", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "grok", "2", "a"), obs("test-failed", "grok", "3", "b")], gh, now);
  assert.equal(gh.issueList.length, 1);
  assert.deepEqual(issues.heldVersions(await gh.issues()), [{ package: "grok", version: "3" }]);
});

test("issues: malformed metadata is skipped, never fatal", async () => {
  const gh = new Fake();
  await gh.createIssue("hand-edited", "<!-- t3code-nix: {not json} -->");
  await gh.createIssue("wrong shape", '<!-- t3code-nix: {"key":"x"} -->');
  for (const bad of ['"clean":-1', '"clean":"x"']) {
    await gh.createIssue("bad field", `<!-- t3code-nix: {"key":"test-failed/grok/-","version":"2",${bad}} -->`);
  }
  await issues.apply([obs("test-failed", "grok", "2", "d")], gh, hours(30));
  assert.equal(gh.issueList.length, 5);
  assert.deepEqual(issues.heldVersions(await gh.issues()), [{ package: "grok", version: "2" }]);
});

test("issues: the cache job's failure closes only on that system's cache-ok, not run-ok", async () => {
  const gh = new Fake();
  await issues.apply([obs("update-failed", "fx", null, "not free", "aarch64-linux"), obs("update-failed", null, null, "infra")], gh, now);
  await issues.apply([obs("run-ok")], gh, hours(1));
  assert.deepEqual(await states(gh), ["open", "closed"]);
  await issues.apply([obs("cache-ok", null, null, "", "x86_64-linux")], gh, hours(2));
  assert.deepEqual(await states(gh), ["open", "closed"]);
  await issues.apply([obs("cache-ok", null, null, "", "aarch64-linux")], gh, hours(3));
  assert.deepEqual(await states(gh), ["closed", "closed"]);
});

test("issues: two issues with one key: the open one counts, an older open one closes as a duplicate", async () => {
  const meta = (version: string) => `<!-- t3code-nix: {"key":"test-failed/codex/-","version":"${version}","detail":"d"} -->`;
  // A closed issue and a newer open one (a hand-edited body fixed later).
  const gh = new Fake();
  await gh.createIssue("test-failed: codex", meta("1"));
  await gh.editIssue(1, { state: "closed" });
  await gh.createIssue("test-failed: codex", meta("2"));
  await issues.apply([obs("test-passed", "codex", "2")], gh, now);
  assert.deepEqual(await states(gh), ["closed", "closed"], "the open one was closed by the evidence");
  assert.deepEqual(issues.heldVersions(await gh.issues()), []);
  // An open one and a newer closed one: still the open one.
  const gh2 = new Fake();
  await gh2.createIssue("test-failed: codex", meta("2"));
  await gh2.createIssue("test-failed: codex", meta("1"));
  await gh2.editIssue(2, { state: "closed" });
  await issues.apply([], gh2, now);
  assert.deepEqual(await states(gh2), ["open", "closed"], "the open one is kept, not closed as a duplicate");
  assert.equal(gh2.issueList[1].comments!.length, 0, "a closed duplicate is left alone");
  // Two open: the newer counts, the older closes as its duplicate.
  const gh3 = new Fake();
  await gh3.createIssue("test-failed: codex", meta("2"));
  await gh3.createIssue("test-failed: codex", meta("2"));
  await issues.apply([], gh3, now);
  assert.deepEqual(await states(gh3), ["closed", "open"]);
  assert.match(gh3.issueList[0].comments!.at(-1)!, /duplicate of #2/);
  assert.deepEqual(issues.heldVersions(await gh3.issues()), [{ package: "codex", version: "2" }]);
});

test("issues: a held version proves its source resolves", async () => {
  const gh = new Fake();
  await issues.apply([obs("resolve-failed", "grok", null, "d"), obs("resolve-failed", "codex", null, "d", "npm")], gh, now);
  await issues.apply([obs("held", "grok", "2"), obs("held", "codex", "3")], gh, hours(1));
  assert.deepEqual(await states(gh), ["closed", "open"]);
});

test("issues: watcher issues need three healthy checks in a row, whatever interrupts them", async () => {
  const gh = new Fake();
  await issues.apply([obs("watcher-stalled")], gh, now);
  await issues.apply([obs("watcher-healthy")], gh, hours(1));
  await issues.apply([obs("watcher-healthy")], gh, hours(2));
  await issues.apply([obs("watcher-auth", null, null, "HTTP 401")], gh, hours(3)); // another watcher problem
  await issues.apply([obs("watcher-healthy")], gh, hours(4));
  assert.deepEqual(await states(gh), ["open", "open"], "the stalled count started over");
  await issues.apply([obs("watcher-healthy")], gh, hours(5));
  await issues.apply([obs("watcher-healthy")], gh, hours(6));
  assert.deepEqual(await states(gh), ["closed", "closed"]);
});

test("issues: on-main closes a test failure at exactly the version main has", async () => {
  const gh = new Fake();
  await issues.apply([obs("test-failed", "nixpkgs", "r2", "d")], gh, now);
  await issues.apply([obs("on-main", "nixpkgs", "r1")], gh, now); // an older revision: still held
  assert.deepEqual(await states(gh), ["open"]);
  await issues.apply([obs("on-main", "nixpkgs", "r2")], gh, now); // r2 got published; its test-passed was lost
  assert.deepEqual(await states(gh), ["closed"]);
});

test("issues: bump-waiting closes only when flake.lock moves on main, never on the same revision", async () => {
  const gh = new Fake();
  const waiting = obs("bump-waiting", "nixpkgs", "r1", "not on cache.nixos.org yet: x86_64-linux: gtk+3");
  await issues.apply([waiting, obs("on-main", "nixpkgs", "r1")], gh, now);
  assert.deepEqual(await states(gh), ["open"], "opened, and main's routine on-main doesn't close it");
  await issues.apply([obs("on-main", "nixpkgs", "r1")], gh, now);
  assert.deepEqual(await states(gh), ["open"], "still stuck at r1");
  await issues.apply([waiting, obs("on-main", "nixpkgs", "r2")], gh, now);
  assert.deepEqual(await states(gh), ["open"], "reported again in the same run: stays open");
  await issues.apply([obs("on-main", "nixpkgs", "r2")], gh, now);
  assert.deepEqual(await states(gh), ["closed"], "a publish moved flake.lock to r2");
  const [issue] = await gh.issues();
  assert.match(issue.comments?.at(-1) ?? "", /nixpkgs moved on to r2/);
  // A test failure held at r2 is untouched by the other rule.
  const gh2 = new Fake();
  await issues.apply([obs("test-failed", "nixpkgs", "r3", "d")], gh2, now);
  await issues.apply([obs("on-main", "nixpkgs", "r2")], gh2, now);
  assert.deepEqual(await states(gh2), ["open"]);
});

test("issues: channel pins at one revision are separate inputs; waiting keeps a hold; publishing closes bump-waiting", async () => {
  const X = "x".repeat(40), Y = "y".repeat(40);
  const gh = new Fake();
  await issues.apply([obs("test-failed", "nixpkgs-stable", X, "d")], gh, now);
  await issues.apply([obs("pass", "nixpkgs", X)], gh, now);
  assert.deepEqual(await states(gh), ["open"], "another input's success at the same revision closes nothing");
  await issues.apply([obs("waiting", "nixpkgs-stable", Y, "not cached yet")], gh, now);
  assert.deepEqual(await states(gh), ["open"], "a held revision followed by an uncached one: still held");
  const gh2 = new Fake();
  await issues.apply([obs("bump-waiting", "nixpkgs-stable", X, "not on cache.nixos.org yet"), obs("on-main", "nixpkgs-stable", X)], gh2, now);
  await issues.apply([obs("on-main", "nixpkgs-stable", X)], gh2, now);
  assert.deepEqual(await states(gh2), ["open"]);
  await issues.apply([obs("on-main", "nixpkgs-stable", Y)], gh2, now);
  assert.deepEqual(await states(gh2), ["closed"], "the pin's file moved on main");
  const gh3 = new Fake();
  await issues.apply([obs("resolve-failed", "nixpkgs-stable", null, "nix eval failed")], gh3, now);
  await issues.apply([obs("waiting", "nixpkgs-stable", Y, "not cached yet")], gh3, now);
  assert.deepEqual(await states(gh3), ["closed"], "waiting proves the source resolves");
});

test("issues: a late watcher problem from an earlier reading doesn't undo newer healthy checks", async () => {
  const gh = new Fake();
  const at = (h: number) => new Date(Date.UTC(2026, 10, 14, h)).toISOString();
  await issues.apply([obs("watcher-stalled")], gh, hours(1), "", null, at(1));
  await issues.apply([obs("watcher-healthy")], gh, hours(3), "", null, at(3));
  await issues.apply([obs("watcher-healthy")], gh, hours(4), "", null, at(4));
  // Delivered late: read at 02:00, before both healthy checks.
  await issues.apply([obs("watcher-stalled")], gh, hours(4.5), "", null, at(2));
  assert.deepEqual(await states(gh), ["open"]);
  await issues.apply([obs("watcher-healthy")], gh, hours(5), "", null, at(5));
  assert.deepEqual(await states(gh), ["closed"], "three newer healthy checks in a row");
});

test("issues: a no-match issue closes when its package is gone; the release stream's never does that way", async () => {
  const gh = new Fake();
  await issues.apply([obs("no-match", "removed-provider", null, "no complete release found on the latest channel"), obs("no-match", "t3code-releases", "v9", "fits no channel")], gh, now);
  await issues.apply([], gh, hours(1), "", new Set(["codex"]), hours(1).toISOString());
  assert.deepEqual(await states(gh), ["closed", "open"]);
});

test("issues: another watcher problem restarts a recovery from its reading, and one reading counts once", async () => {
  const at = (h: number) => new Date(Date.UTC(2026, 10, 14, h)).toISOString();
  let gh = new Fake();
  await issues.apply([obs("watcher-auth")], gh, hours(0), "", null, at(0));
  await issues.apply([obs("watcher-healthy")], gh, hours(1), "", null, at(1));
  await issues.apply([obs("watcher-stalled")], gh, hours(5), "", null, at(5));
  for (const h of [2, 3, 4]) await issues.apply([obs("watcher-healthy")], gh, hours(5.5), "", null, at(h)); // late, from before 05:00
  assert.deepEqual(await states(gh), ["open", "open"], "healthy checks from before the interruption don't close it");
  // The same reading replayed counts once.
  gh = new Fake();
  await issues.apply([obs("watcher-stalled")], gh, hours(0), "", null, at(0));
  for (let i = 0; i < 3; i++) await issues.apply([obs("watcher-healthy")], gh, hours(1), "", null, at(1));
  assert.deepEqual(await states(gh), ["open"]);
});

test("issues: a bump-waiting issue closes when its pin is gone", async () => {
  const gh = new Fake();
  await issues.apply([obs("bump-waiting", "nixpkgs-stable", "abc", "waiting 14 days"), obs("bump-waiting", "nixpkgs", "def", "waiting")], gh, now);
  await issues.apply([], gh, hours(1), "", new Set(["codex"]), hours(1).toISOString());
  assert.deepEqual(await states(gh), ["closed", "open"], "nixpkgs isn't a package that can disappear");
});

test("issues: a bump-waiting opened before the pin existed (no version) closes once a revision is on main", async () => {
  const gh = new Fake();
  await issues.apply([obs("bump-waiting", "nixpkgs-stable", null, "versions/nixpkgs-stable.json isn't on main yet")], gh, now);
  await issues.apply([obs("on-main", "nixpkgs-stable", "R1"), obs("pass", "nixpkgs-stable", "R1")], gh, hours(1));
  assert.deepEqual(await states(gh), ["closed"]);
});

test("issues: a re-run's replayed cache verdict doesn't open a new issue after a newer publish fixed it; the run's own failure still counts", async () => {
  const gh = new Fake();
  const at = (h: number) => new Date(Date.UTC(2026, 10, 14, h)).toISOString();
  const licence = obs("update-failed", null, null, "on the cache allowlist but not free: fx; nothing pushed", "x86_64-linux");
  await issues.apply([licence], gh, hours(1), "", null, at(1));
  await issues.apply([obs("cache-ok", null, null, "", "x86_64-linux")], gh, hours(2), "", null, at(2));
  await issues.apply([licence], gh, hours(3), "", null, at(1)); // R1 re-run, read at 01:00
  assert.deepEqual(await states(gh), ["closed"], "an earlier reading's verdict");
  await issues.apply([obs("update-failed", null, null, "a job failed or was cancelled")], gh, hours(4), "", null, at(1));
  assert.deepEqual(await states(gh), ["closed", "open"], "the run's own failure always counts");
});

test("issues: the same watcher key reporting again restarts its recovery", async () => {
  const gh = new Fake();
  await issues.apply([obs("watcher-stalled", null, null, "x")], gh, hours(0));
  await issues.apply([obs("watcher-healthy")], gh, hours(1));
  await issues.apply([obs("watcher-healthy")], gh, hours(2));
  await issues.apply([obs("watcher-stalled", null, null, "x")], gh, hours(3)); // same detail, within a day
  await issues.apply([obs("watcher-healthy")], gh, hours(4));
  assert.deepEqual(await states(gh), ["open"], "two healthy checks before the problem don't count");
  await issues.apply([obs("watcher-healthy")], gh, hours(5));
  await issues.apply([obs("watcher-healthy")], gh, hours(6));
  assert.deepEqual(await states(gh), ["closed"]);
});

test("issues: a late problem of another watcher key from an earlier reading doesn't reset a recovery", async () => {
  const gh = new Fake();
  const at = (h: number) => new Date(Date.UTC(2026, 10, 14, h)).toISOString();
  await issues.apply([obs("watcher-stalled")], gh, hours(0), "", null, at(0));
  await issues.apply([obs("watcher-healthy")], gh, hours(2), "", null, at(2));
  await issues.apply([obs("watcher-healthy")], gh, hours(3), "", null, at(3));
  await issues.apply([obs("watcher-auth")], gh, hours(3.5), "", null, at(1)); // read before both healthy checks
  await issues.apply([obs("watcher-healthy")], gh, hours(4), "", null, at(4));
  assert.equal(gh.issueList[0].state, "closed", "the stalled issue's three newer healthy checks still close it");
});

test("issues: retired issues close on reconcile", async () => {
  const gh = new Fake();
  const seed = (key: string, seen: string | null) => {
    const meta = { key, version: "158.0.8127.88", detail: "old", clean: 0, reminded: null, seen };
    gh.issueList.push({ number: gh.issueList.length + 1, title: key, state: "open", body: `old\n\n<!-- t3code-nix: ${JSON.stringify(meta)} -->`, comments: [] });
  };
  seed("browser-waiting/browser-unstable/-", hours(-2).toISOString());
  seed("browser-failed/browser-unstable/chromium", hours(-2).toISOString());
  seed("browser-failed/stable-browser-stable/google-chrome", hours(-2).toISOString());
  seed("update-notice-off/t3code-nightly/-", hours(-2).toISOString());
  seed("update-feed/t3code/stable", hours(-2).toISOString());
  seed("guard-review/codex/-", hours(-2).toISOString());
  // A newer reading's issue is still protected by `counts(meta)`.
  seed("browser-waiting/browser-stable/-", hours(2).toISOString());
  await issues.apply([], gh, now, "", new Set(["t3code", "t3code-nightly", "codex"]), now.toISOString());
  assert.deepEqual(gh.issueList.map((i) => i.state), ["closed", "closed", "closed", "closed", "closed", "closed", "open"]);
  for (let i = 0; i < 6; i++) assert.match(gh.issueList[i].comments!.at(-1)!, /this check has been removed/);
});
