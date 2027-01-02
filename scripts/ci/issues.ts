// Turn a run's observations into GitHub issues (the issues job: the only
// writer of issues besides health.yml's issue step and tooling.yml; they
// share a concurrency group).
//
//   node issues.ts OBSERVATIONS_JSON... [--run-ok] [--moved]
//
// Each problem has at most one open issue, found by label and by the key
// hidden in its body (kind/package/channel), never by search. Closed issues
// stay closed as history. The body also records the version and detail it's
// about, and for watcher issues a count of healthy checks.
//   new problem      open an issue
//   same again       nothing (a new version with the same detail updates the
//                    body and metadata quietly)
//   changed problem  a comment (different detail; names the version if it moved)
//   recovery         close with a comment, only on positive evidence that
//                    proves the fix; errors and skipped checks are "unknown"
//   recurrence       open a new issue, unless this run read upstream before
//                    the previous one was closed (meta.seen or closed_at)
//
// --run-ok: the run had no infrastructure failure (closes update-failed).
// --moved: main moved past the checkout this run tested; drop stale base
//   verdicts (BASE_VERDICTS) and skip the dropped-package sweep.
// Environment: RUN_URL, DRY_RUN, SEEN_AT, GITHUB_RUN_ATTEMPT.
//
// Update runs go one at a time, so their news arrives in the order they read
// upstream, except a re-run of an old run's failed jobs, which keeps its
// original reading (and checkout). Neither run IDs (dispatch order) nor
// version order (upstream can roll back) say which news is newer; when a run
// read upstream does. SEEN_AT is that time (the resolve job's, or now for a run
// that never resolved); each issue records the latest it was reported or
// closed with, and an earlier reading never changes it. Except a run's own
// failure (update-failed), which is about that run, not about upstream: it
// always counts, so it can't vanish behind a later-reading run's success.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { SYSTEMS } from "../lib/util.ts";
import { ALL, compareVersions, type Observation } from "../update.ts";
import { client, type Client, type Issue } from "./gh.ts";
import { inline, shown } from "./markdown.ts";

export const PROBLEMS = new Set(["test-failed", "combination-failed", "integrity", "no-match", "env-broken",
  "nondeterministic", "update-failed", "latest-mismatch", "resolve-failed", "tag-mismatch",
  "watcher-stalled", "watcher-auth", "update-lag", "bump-waiting",
  "stable-behind", "stable-broken", "stable-unfetchable", "electron-fallback", "downgrade",
  // The project's own CI tooling (tooling.ts, weekly).
  "tooling-outdated"]);

// Positive evidence: the problem kinds an observation closes, and the fields
// that must match. Evidence only closes what it proves. A resolver `pass`
// at V means upstream points at V and V's downloads are already pinned on
// main, which passed the suite: it closes the pin's source problems, and a
// test failure at V (main has it) or at another version (superseded).
// `on-main` is the same proof for an input without a resolver (nixpkgs: the
// revision main locks), and only for that exact version, since a newer held
// revision isn't superseded by an older one on main.
// Pin observations carry no channel (see update.ts), so a pin's `pass` only
// closes that pin's problems, never npm's or the release stream's.
// A bump-waiting issue records the revision main was stuck at; `on-main` at
// any other revision means a publish moved flake.lock since, which closes
// it. Routine `on-main` at the same revision doesn't.
// A downgrade issue tracks the version upstream pulled (its `version`) and
// the last move's destination (`to`): a pin's `pass` closes it at or above
// the tracked version, or at one compareVersions can't order against it but
// orders above the destination (a newer nightly of the pulled one's base).
interface Rule { kinds: Set<string>; match: ("package" | "channel")[]; sameVersion?: boolean; otherVersion?: boolean; caughtUp?: boolean }
export const CLOSES: Record<string, Rule | Rule[]> = {
  pass: [{ kinds: new Set(["integrity", "no-match", "resolve-failed"]), match: ["package", "channel"] },
    { kinds: new Set(["downgrade"]), match: ["package", "channel"], caughtUp: true }],
  "on-main": [{ kinds: new Set(["test-failed", "combination-failed"]), match: ["package"], sameVersion: true },
    { kinds: new Set(["bump-waiting"]), match: ["package"], otherVersion: true }],
  // The release stream (package "t3code-releases"), not the t3code pins.
  "releases-ok": { kinds: new Set(["no-match", "resolve-failed"]), match: ["package"] },
  "npm-ok": { kinds: new Set(["resolve-failed"]), match: ["package", "channel"] },
  // The nixpkgs bump declining a move read its source:
  // only that is proven, never a test failure at another revision.
  waiting: { kinds: new Set(["resolve-failed"]), match: ["package", "channel"] },
  "test-passed": { kinds: new Set(["test-failed", "combination-failed"]), match: ["package"] },
  "latest-match": { kinds: new Set(["latest-mismatch"]), match: ["package"] },
  "env-ok": { kinds: new Set(["env-broken"]), match: [] },
  // A held version emits `held`, not `pass`: the pin's source works.
  held: { kinds: new Set(["resolve-failed"]), match: ["package", "channel"] },
  // Infrastructure failures carry no channel; the cache job's (licence
  // checks, per system) close only on that system's cache-ok.
  "run-ok": { kinds: new Set(["update-failed"]), match: ["channel"] },
  "cache-ok": { kinds: new Set(["nondeterministic", "update-failed"]), match: ["channel"] },
  "tag-ok": { kinds: new Set(["tag-mismatch"]), match: [] },
  "watcher-healthy": { kinds: new Set(["watcher-stalled", "watcher-auth"]), match: [] },
  "lag-ok": { kinds: new Set(["update-lag"]), match: ["package"] },
  // NixOS stable: the snapshot equals main's pins (publish, or resolve's
  // file comparison); a complete pass of main's stable set on both systems;
  // every download the snapshot pins answered.
  "stable-current": { kinds: new Set(["stable-behind"]), match: [] },
  "stable-ok": { kinds: new Set(["stable-broken"]), match: [] },
  fetchable: { kinds: new Set(["stable-unfetchable"]), match: [] },
  // The desktop app's Electron: no active fallback for that channel (resolve,
  // from main's file), or a published set whose nixpkgs runtime passed.
  "electron-ok": { kinds: new Set(["electron-fallback"]), match: ["package"] },
  // The item (runner-image, nodejs, actionlint-labels) is current again.
  "tooling-ok": { kinds: new Set(["tooling-outdated"]), match: ["package"] },
};
// A resolver `pass` closes test failures of its package too (see above).
const CLOSED_BY_PASS = new Set(["test-failed", "combination-failed"]);
// Issue kinds about one package; only these close when the package is gone.
const PACKAGE_SCOPED = new Set(["test-failed", "combination-failed", "integrity", "latest-mismatch", "resolve-failed", "update-lag",
  "no-match", "bump-waiting", "downgrade"]);
// Retired issue kinds: never opened again, closed if any linger open.
export const RETIRED_KINDS = new Set(["browser-waiting", "browser-failed", "update-notice-off", "update-feed", "guard-review"]);
// Valid inputs that aren't packages in versions/.
const NON_PACKAGE_INPUTS = new Set(["nixpkgs", "t3code-releases"]);
const WATCHER = new Set(["watcher-stalled", "watcher-auth"]);
// About the run itself, not about what it read upstream.
const RUN_SCOPED = new Set(["update-failed"]);
export const WATCHER_CLEAN_CHECKS = 3;
const META = /<!-- t3code-nix: (\{.*?\}) -->/s;

interface Meta {
  key: string;
  version: string | null;
  detail: string;
  clean: number;
  /** When the latest run that reported or closed it read upstream, or null. */
  seen: string | null;
  /** A downgrade's last move (`version` is the tracked, pulled version). */
  from?: string;
  to?: string;
}

/** Problem kinds that hold the exact version they name: the updater skips
 * that version until a run with nothing else new retries it, or the issue
 * closes.
 * Only test failures: the others never name a version the updater would
 * propose again (an unverified integrity change keeps the old pin anyway). */
export const HOLD_KINDS = new Set(["test-failed", "combination-failed"]);

/** Problem kinds that only judge the base checkout a run tested (narrow.ts).
 * Dropped when main moved past that checkout during the run (--moved). */
export const BASE_VERDICTS = new Set(["test-failed", "combination-failed", "env-broken", "stable-broken"]);

/** Drop observations that only judge a superseded base checkout. */
export function dropStaleVerdicts(observations: Observation[], warn = console.warn): Observation[] {
  const kept: Observation[] = [];
  const dropped: string[] = [];
  for (const o of observations) {
    if (BASE_VERDICTS.has(o.kind)) dropped.push(keyOf(o));
    else kept.push(o);
  }
  if (dropped.length) warn(`issues: main moved; dropped stale base verdicts: ${dropped.join(", ")}`);
  return kept;
}

/** The versions held by open issues, as the updater reads them (HELD_JSON). */
export function heldVersions(issues: Issue[]): { package: string; version: string }[] {
  const held: { package: string; version: string }[] = [];
  for (const issue of issues) {
    if (issue.state !== "open") continue;
    const meta = metaOf(issue);
    if (!meta?.version) continue;
    const [kind, pkg] = meta.key.split("/");
    if (HOLD_KINDS.has(kind) && pkg !== "-") held.push({ package: pkg, version: meta.version });
  }
  return held;
}

const CACHE_ISSUE_KINDS = (CLOSES["cache-ok"] as Rule).kinds;

/** Open-issue flags `resolve` reads alongside holds: whether main's
 * NixOS-stable set has an open `stable-broken` issue (so the stable legs run
 * to verify recovery) and whether any system has an open cache failure
 * (`update-failed` or `nondeterministic` on a system channel, so the cache
 * job runs on the next publish even when no allowlisted package changed). */
export function openFlags(issues: Issue[]): { stableBroken: boolean; cacheRetry: boolean } {
  let stableBroken = false;
  let cacheRetry = false;
  for (const issue of issues) {
    if (issue.state !== "open") continue;
    const meta = metaOf(issue);
    if (!meta) continue;
    const [kind, , channel] = meta.key.split("/");
    if (kind === "stable-broken") stableBroken = true;
    if (CACHE_ISSUE_KINDS.has(kind) && (SYSTEMS as readonly string[]).includes(channel)) cacheRetry = true;
  }
  return { stableBroken, cacheRetry };
}

export const keyOf = (o: Observation) => `${o.kind}/${o.package ?? "-"}/${o.channel ?? "-"}`;
/** The metadata hidden in an issue body, or null if there's none or it's
 * malformed (issue bodies can be edited by hand). Malformed ones are skipped
 * with a warning; they never stop the run. */
export const metaOf = (i: Issue): Meta | null => {
  const m = META.exec(i.body ?? "");
  if (!m) return null;
  try {
    const raw = JSON.parse(m[1]);
    const str = (v: unknown) => typeof v === "string";
    const ok = str(raw?.key) && raw.key.split("/").length === 3
      && (raw.version === null || str(raw.version))
      && (raw.detail == null || str(raw.detail))
      && (raw.clean == null || (Number.isInteger(raw.clean) && raw.clean >= 0 && raw.clean <= WATCHER_CLEAN_CHECKS))
      && (raw.seen == null || (str(raw.seen) && !Number.isNaN(Date.parse(raw.seen))))
      && (raw.from == null || str(raw.from)) && (raw.to == null || str(raw.to));
    // Only known, checked fields are kept (a downgrade's move only when set;
    // legacy `reminded` keys in older issue bodies are ignored and dropped on
    // the next edit).
    if (ok) {
      return { key: raw.key, version: raw.version, detail: raw.detail ?? "", clean: raw.clean ?? 0, seen: raw.seen ?? null,
        ...(raw.from != null ? { from: raw.from } : {}), ...(raw.to != null ? { to: raw.to } : {}) };
    }
  } catch { /* fall through */ }
  console.warn(`issues: #${i.number} has malformed t3code-nix metadata; skipped`);
  return null;
};
// `<` and `>` escaped, so text from upstream can't end the comment early
// (JSON.parse reads the escapes back).
const sorted = (m: Meta) => JSON.stringify(Object.fromEntries(Object.entries(m).sort(([a], [b]) => a.localeCompare(b))))
  .replace(/</g, "\\u003c").replace(/>/g, "\\u003e");
/** How much of a detail (often upstream's text) is kept; a run's details
 * for one key, joined, three times that. */
export const DETAIL_MAX = 2000;
// A detail is shown in code (markdown.ts), so Markdown and @mentions in
// upstream's text do nothing.

/** An issue's body. */
function render(o: Observation, meta: Meta): string {
  if (o.kind === "downgrade") return renderDowngrade(o, meta);
  let who = o.package ?? "all packages";
  if (o.channel) who += ` (${o.channel})`;
  return [`<!-- t3code-nix: ${sorted(meta)} -->`,
    `**${o.kind}** for ${who}${o.version ? `, version ${inline(o.version)}` : ""}`, "", shown(o.detail ?? ""), "",
    o.kind === "tooling-outdated" ? "Opened and closed by t3code-nix's weekly tooling check."
      : "Opened and closed by t3code-nix's update workflow."].join("\n");
}
/** A downgrade's body: the move, the version it waits for, what to expect. */
function renderDowngrade(o: Observation, meta: Meta): string {
  const pkg = o.package ?? "-";
  return [`<!-- t3code-nix: ${sorted(meta)} -->`,
    `**downgrade** for ${pkg}: upstream moved it back from ${inline(meta.from ?? "?")} to ${inline(meta.to ?? o.version ?? "?")}.`,
    "", shown(o.detail ?? ""), "",
    `\`main\` follows once ${inline(meta.to ?? o.version ?? "?")} passes the tests (or has it already); nothing is held back. `
      + `This closes once ${pkg} is back at ${inline(meta.version ?? "?")} or higher.`, "",
    "Opened and closed by t3code-nix's update workflow."].join("\n");
}
const title = (o: Observation, meta?: Meta) => o.kind === "downgrade"
  ? `downgrade: ${o.package ?? "all"} (${meta?.version ?? o.from ?? o.version} pulled)`
  : `${o.kind}: ${o.package ?? "all"}${o.channel ? ` (${o.channel})` : ""}`;
/** Whether a pin at `at` (its `pass`) is back from a downgrade: at or above
 * the tracked version, or not orderable against it but above the last
 * move's destination. */
const caughtUp = (at: string | null, meta: Meta) => {
  if (!at || !meta.version) return false;
  const order = compareVersions(at, meta.version);
  return order === null ? !!meta.to && compareVersions(at, meta.to) === 1 : order >= 0;
};
/** The version a downgrade issue tracks after this move: the higher of the
 * old tracked one and the pulled one; a pair that can't be ordered keeps
 * the old. */
const tracked = (old: string | null, pulled: string) => old === null || compareVersions(old, pulled) === -1 ? pulled : old;
// A function, not a replacement string: `$&` and the like in a detail stay.
const withMeta = (body: string, meta: Meta) => body.replace(META, () => `<!-- t3code-nix: ${sorted(meta)} -->`);
const RUN_TRAILER = /\n\n(?:First seen in ([^\n]+)(?:\nLatest seen in ([^\n]+))?|Latest seen in ([^\n]+))$/;
/** Keep an issue's original run link on re-render, and add the latest run's
 * link when it differs so silent version bumps still point to a run. */
const withRunTrailer = (rendered: string, oldBody: string, runUrl: string) => {
  const m = RUN_TRAILER.exec(oldBody);
  const first = m?.[1] ?? "";
  const latest = runUrl || m?.[2] || m?.[3] || "";
  if (first) return `${rendered}\n\nFirst seen in ${first}${latest && latest !== first ? `\nLatest seen in ${latest}` : ""}`;
  return latest ? `${rendered}\n\nLatest seen in ${latest}` : rendered;
};

export async function apply(observations: Observation[], gh: Client, _now: Date, runUrl = "", packages: Set<string> | null = null,
  seenAt: string | null = null) {
  // When this run read upstream; an earlier reading never changes an issue
  // (see the top).
  const seen = seenAt !== null && Number.isFinite(Date.parse(seenAt)) ? new Date(Date.parse(seenAt)).toISOString() : null;
  const counts = (meta: Meta) => seen === null || meta.seen === null || Date.parse(seen) >= Date.parse(meta.seen);
  const newest = (meta: Meta) => (seen !== null && counts(meta) ? seen : meta.seen);
  observations = observations.map((o) => ({ ...o, detail: (o.detail ?? "").slice(0, DETAIL_MAX) }));
  // At most one open issue per key; closed ones stay closed as history (the
  // newest closed one still guards against stale runs). Should two open ones
  // share a key (a hand-edited body fixed after a replacement was opened), the
  // newer open one counts and the older open one is closed as a duplicate.
  const byKey = new Map<string, { issue: Issue; meta: Meta }>();
  // Latest closed_at seen across every closed issue for a key (so even if an
  // older closed issue was reopened and closed again later, a run that read
  // upstream before that close won't file a new issue).
  const latestClosed = new Map<string, number>();
  const duplicates: Issue[] = [];
  const better = (a: Issue, b: Issue) => (a.state === "open") !== (b.state === "open") ? a.state === "open" : a.number > b.number;
  for (const issue of await gh.issues()) {
    const meta = metaOf(issue);
    if (!meta) continue;
    if (issue.state === "closed" && Number.isFinite(Date.parse(issue.closed_at ?? ""))) {
      const ts = Date.parse(issue.closed_at!);
      latestClosed.set(meta.key, Math.max(latestClosed.get(meta.key) ?? -Infinity, ts));
    }
    const had = byKey.get(meta.key);
    if (!had || better(issue, had.issue)) {
      if (had) duplicates.push(had.issue);
      byKey.set(meta.key, { issue, meta });
    } else {
      duplicates.push(issue);
    }
  }
  const closedSince = (key: string) => seen !== null && Date.parse(seen) < (latestClosed.get(key) ?? -Infinity);
  for (const issue of duplicates) {
    if (issue.state !== "open") continue;
    const kept = byKey.get(metaOf(issue)!.key)!.issue;
    await gh.comment(issue.number, `Closing: a duplicate of #${kept.number}, which tracks this now.`);
    await gh.editIssue(issue.number, { state: "closed" });
  }
  // The run's link after the note; on its own line after a code block.
  const say = (text: string) => (runUrl ? `${text}${text.includes("\n") ? "\n\n" : " "}${runUrl}` : text);
  const close = async (key: string, reason: string) => {
    const { issue, meta } = byKey.get(key)!;
    // The closing reading is recorded too, so an earlier run's late report
    // can't open a new issue for it.
    const closed = { ...meta, seen: newest(meta) };
    const body = withMeta(issue.body, closed);
    await gh.comment(issue.number, say(`Closing: ${reason}.`));
    await gh.editIssue(issue.number, body === issue.body ? { state: "closed" } : { body, state: "closed" });
    byKey.set(key, { issue: { ...issue, body, state: "closed" }, meta: closed });
  };

  if (packages) {
    for (const [key, { issue, meta }] of byKey) {
      const [kind, pkg] = key.split("/");
      // `packages` is this run's checkout: an issue from a later reading may
      // be about a package added since.
      if (issue.state !== "open" || !counts(meta)) continue;
      if (RETIRED_KINDS.has(kind)) {
        await close(key, "this check has been removed");
      } else if (PACKAGE_SCOPED.has(kind) && pkg !== "-" && !NON_PACKAGE_INPUTS.has(pkg) && !packages.has(pkg)) {
        await close(key, `${pkg} is no longer packaged`);
      }
    }
  }

  // One observation per problem key: if a run reports the same key more
  // than once (update-failed from several jobs), the last one's version
  // stands and the distinct details are joined, sorted, so the issue's detail
  // doesn't depend on the order the files were read in, and a specific one
  // isn't lost. A lone detail is kept as it is.
  const problems = new Map<string, Observation>();
  const details = new Map<string, Set<string>>();
  for (const o of observations) {
    if (!PROBLEMS.has(o.kind)) continue;
    const key = keyOf(o);
    if (!details.has(key)) details.set(key, new Set());
    if (o.detail) details.get(key)!.add(o.detail);
    const all = [...details.get(key)!];
    problems.set(key, { ...o, detail: all.length > 1 ? all.sort().join("\n\n").slice(0, 3 * DETAIL_MAX) : all[0] ?? "" });
  }

  for (const [key, o] of problems) {
    // A downgrade tracks the version upstream pulled, and its last move.
    const down = o.kind === "downgrade";
    const to = o.to ?? o.version ?? undefined;
    const fresh: Meta = down
      ? { key, version: o.from ?? o.version, detail: o.detail, clean: 0, seen, ...(o.from ? { from: o.from } : {}), ...(to ? { to } : {}) }
      : { key, version: o.version, detail: o.detail, clean: 0, seen };
    const found = byKey.get(key);
    // An earlier reading: nothing changes. A run's own failure (no channel)
    // ignores reading order (see the top); the cache job's verdicts (a system
    // as channel) are about the published tree at that reading, so a re-run's
    // replay can't file a new issue after a newer fix.
    const own = RUN_SCOPED.has(o.kind) && o.channel === null;
    if (found && !own && !counts(found.meta)) continue;
    if (!found || found.issue.state === "closed") {
      if (found && !own && closedSince(key)) continue;
      // Carry the latest known reading forward so an earlier run's late
      // recovery can't close the newly opened issue.
      const meta = found ? { ...fresh, seen: newest(found.meta) } : fresh;
      const body = render(o, meta) + (runUrl ? `\n\nFirst seen in ${runUrl}` : "");
      const created = await gh.createIssue(title(o, meta), body);
      byKey.set(key, { issue: { ...created, state: "open", body }, meta });
      continue;
    }
    const { issue, meta: old } = found;
    // A downgrade changes only with a different move (its detail follows
    // the move); then it keeps the higher pulled version.
    const detailChanged = down ? old.from !== fresh.from || old.to !== fresh.to : old.detail !== o.detail;
    const versionChanged = !down && old.version !== o.version;
    const nextVersion = versionChanged ? o.version : old.version;
    let meta: Meta | null = null;
    let note: string | null = null;
    if (detailChanged) {
      const at = !down && versionChanged && o.version ? ` at ${inline(o.version)}` : "";
      [meta, note] = [down ? { ...fresh, version: tracked(old.version, fresh.version!) } : fresh,
        o.detail ? `Changed${at}:\n\n${shown(o.detail)}` : `Changed${at}.`];
    } else if (versionChanged || old.clean) {
      meta = { ...old, version: nextVersion, clean: 0 };
    }
    // The latest reading is recorded, so earlier evidence can't close it.
    if (meta) meta = { ...meta, seen: newest(old) };
    else if (newest(old) !== old.seen) meta = { ...old, seen: newest(old) };
    if (meta) {
      // Re-rendered when what it's about or its version changed; otherwise
      // only its hidden metadata moves.
      const body = detailChanged || versionChanged
        ? withRunTrailer(render(o, meta), issue.body, runUrl)
        : withMeta(issue.body, meta);
      // A downgrade's title names the version it tracks.
      const retitle = down && meta.version !== old.version ? { title: title(o, meta) } : {};
      await gh.editIssue(issue.number, { ...retitle, body });
      if (note) await gh.comment(issue.number, say(note));
      byKey.set(key, { issue: { ...issue, ...retitle, body }, meta });
    }
  }
  const seenProblems = new Set(problems.keys());

  // Watcher issues close after WATCHER_CLEAN_CHECKS healthy checks in a
  // row: any watcher problem in this run starts every open one's count over.
  if ([...problems.values()].some((o) => WATCHER.has(o.kind))) {
    for (const [key, { issue, meta }] of [...byKey]) {
      // An earlier reading's problem doesn't undo newer healthy checks; a
      // newer one starts the count over and records its reading, so healthy
      // checks from before the interruption can't close it later.
      if (issue.state !== "open" || !WATCHER.has(key.split("/")[0]) || seenProblems.has(key) || !counts(meta)) continue;
      const next = { ...meta, clean: 0, seen: newest(meta) };
      if (next.clean === meta.clean && next.seen === meta.seen) continue;
      const body = withMeta(issue.body, next);
      await gh.editIssue(issue.number, { body });
      byKey.set(key, { issue: { ...issue, body }, meta: next });
    }
  }

  for (const o of observations) for (const rule of [CLOSES[o.kind] ?? []].flat()) {
    const kinds = new Set(rule.kinds);
    if (o.kind === "pass" && !rule.caughtUp) for (const k of CLOSED_BY_PASS) kinds.add(k);
    for (const [key, { issue, meta }] of [...byKey]) {
      const [kind, pkg, channel] = key.split("/");
      if (issue.state !== "open" || !kinds.has(kind) || seenProblems.has(key)) continue;
      if (rule.match.includes("package") && pkg !== (o.package ?? "-")) continue;
      if (rule.match.includes("channel") && channel !== (o.channel ?? "-")) continue;
      if (rule.sameVersion && meta.version !== o.version) continue;
      // A bump-waiting with no version was stuck at no pin at all: any
      // revision on main is a move.
      if (rule.otherVersion && (!o.version || meta.version === o.version)) continue;
      if (rule.caughtUp && !caughtUp(o.version, meta)) continue;
      // Evidence from an earlier reading (see the top).
      if (!counts(meta)) continue;
      if (WATCHER.has(kind)) {
        // A healthy check counts once: only a strictly newer reading.
        if (seen !== null && meta.seen !== null && Date.parse(seen) <= Date.parse(meta.seen)) continue;
        const clean = (meta.clean ?? 0) + 1;
        if (clean < WATCHER_CLEAN_CHECKS) {
          // The healthy reading is recorded, so an earlier one's late
          // problem can't reset the count.
          const next = { ...meta, clean, seen: newest(meta) };
          await gh.editIssue(issue.number, { body: withMeta(issue.body, next) });
          byKey.set(key, { issue: { ...issue, body: withMeta(issue.body, next) }, meta: next });
          continue;
        }
      }
      const superseded = (o.kind === "pass" || o.kind === "test-passed") && meta.version && o.version && meta.version !== o.version;
      const reason = rule.caughtUp ? `back at ${o.version}` : superseded ? `superseded by ${o.version}` : rule.otherVersion ? `${pkg} moved on to ${o.version}` : "fixed";
      await close(key, reason);
    }
  }
}

/** When this run read upstream: SEEN_AT (update.yml's resolve job), or
 * now for a run that never did (health.yml, a resolve that failed early). */
export const seenAt = (env: NodeJS.ProcessEnv, now: Date) => {
  if (env.SEEN_AT && !Number.isFinite(Date.parse(env.SEEN_AT))) {
    console.warn(`issues: SEEN_AT ${JSON.stringify(env.SEEN_AT)} isn't a time; news isn't ordered this run`);
  }
  return env.SEEN_AT || now.toISOString();
};

/** The packages in this run's checkout (its pins, and the updater's list,
 * which names a new package before its first pin lands), for closing issues
 * about packages gone; null (no such closing) unless the run read upstream
 * (SEEN_AT), and never in a re-run (GITHUB_RUN_ATTEMPT above 1, not the
 * `attempt` input): either may have checked out a main from before a
 * package was added. */
export function packagesFor(env: NodeJS.ProcessEnv, dir = "versions", known: string[] = ALL, moved = false): Set<string> | null {
  if (moved || !env.SEEN_AT || Number(env.GITHUB_RUN_ATTEMPT ?? "1") > 1 || !existsSync(dir)) return null;
  return new Set([...readdirSync(dir).filter((f) => f.endsWith(".json")).map((f) => f.slice(0, -5)), ...known]);
}

/** The observations in these files. An empty one is what a script that
 * crashed leaves behind: skipped with a warning (its job failed, which the
 * workflow reports as update-failed), so the rest still apply. */
export function readObservations(files: string[], warn = console.warn): Observation[] {
  const observations: Observation[] = [];
  for (const f of files) {
    const text = readFileSync(f, "utf8");
    if (!text.trim()) {
      warn(`issues: ${f} is empty; skipped`);
      continue;
    }
    const data = JSON.parse(text);
    observations.push(...(Array.isArray(data) ? data : data.observations ?? []));
  }
  return observations;
}

export async function runCli(argv: string[], gh: Client, env: NodeJS.ProcessEnv = process.env, at = new Date(),
  dir = "versions", known: string[] = ALL, warn = console.warn) {
  const moved = argv.includes("--moved");
  const files = argv.filter((a) => !a.startsWith("--"));
  let observations = readObservations(files, warn);
  if (moved) observations = dropStaleVerdicts(observations, warn);
  if (argv.includes("--run-ok")) observations.push({ kind: "run-ok", package: null, channel: null, version: null, detail: "" });
  await apply(observations, gh, at, env.RUN_URL ?? "", packagesFor(env, dir, known, moved), seenAt(env, at));
}

if (import.meta.main) {
  const gh = client();
  await runCli(process.argv.slice(2), gh, process.env, new Date());
  console.log(JSON.stringify({ dryRun: gh.actions ?? null }, null, 2));
}
