// Pin construction against canned vendor and GitHub responses: no network.
// Run: node --test tests/*.test.ts
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { buildGithubPin, clearVerified, io as ghIo, verifyRelease } from "../scripts/lib/pin-github.ts";
import { feedEntryFor, parseUpdateFeed } from "../scripts/lib/update-feed.ts";
import { buildVendorPin, gcsHead, io, prefetch, Skip } from "../scripts/lib/vendors.ts";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Report, resolveT3code, resolveVendor } from "../scripts/update.ts";
import { sourceUrl } from "../scripts/lib/browser.ts";
import { catalogUrl } from "../scripts/lib/speech.ts";
import { clearFetched, releaseNotes, settleReleased, sha256Hex, sri, timing, type Pin } from "../scripts/lib/util.ts";

const realFetch = globalThis.fetch;
const realPrefetch = io.prefetch;
const realGh = ghIo.gh;
const realSleep = timing.sleep;
let routes: Record<string, string | object | [number, string, Record<string, string>?]> = {};
let fetched: string[] = [];
let heads: string[] = [];
let prefetched: string[] = [];
let ghCalls: string[][] = [];
// Requests that must run together: each waits for the rest of its group. One
// that waits in vain (they were made one after another) is noted in `alone`
// and goes on.
let groups: { urls: string[]; seen: Set<string>; release: () => void; done: Promise<void> }[] = [];
let alone: string[] = [];
function together(...urls: string[]) {
  let release!: () => void;
  const done = new Promise<void>((r) => (release = r));
  groups.push({ urls, seen: new Set(), release, done });
}
async function arrive(url: string) {
  const g = groups.find((x) => x.urls.includes(url));
  if (!g) return;
  g.seen.add(url);
  if (g.seen.size === g.urls.length) g.release();
  const late = await Promise.race([g.done.then(() => false), new Promise<boolean>((r) => setTimeout(() => r(true), 300))]);
  if (late) alone.push(url);
}

/** Serve routes by exact URL; anything else is a 404. */
beforeEach(() => {
  routes = {};
  fetched = [];
  heads = [];
  prefetched = [];
  ghCalls = [];
  groups = [];
  alone = [];
  clearFetched();
  clearVerified();
  timing.sleep = async () => {};
  ghIo.gh = async (args: string[]) => {
    ghCalls.push(args);
    throw new Error(`unexpected gh call in test: ${args.join(" ")}`);
  };
  globalThis.fetch = (async (url: string, init?: RequestInit) => {
    fetched.push(String(url));
    if (init?.method === "HEAD") heads.push(String(url));
    await arrive(String(url));
    const r = routes[String(url)];
    if (r === undefined) return new Response("not found", { status: 404 });
    if (Array.isArray(r)) return new Response(r[1], { status: r[0], headers: r[2] });
    return new Response(typeof r === "string" ? r : JSON.stringify(r), { status: 200 });
  }) as typeof fetch;
  io.prefetch = async (url: string) => {
    prefetched.push(url);
    await arrive(`download:${url}`);
    return sri("sha256", sha256Hex(url));
  };
});
afterEach(() => {
  globalThis.fetch = realFetch;
  io.prefetch = realPrefetch;
  ghIo.gh = realGh;
  timing.sleep = realSleep;
});

const hex = (c: string) => c.repeat(64);

// ---- vendors ----------------------------------------------------------------

const CLAUDE = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases";

test("claude: hashes come from the version's manifest", async () => {
  routes[`${CLAUDE}/latest`] = "2.1.5\n";
  routes[`${CLAUDE}/2.1.5/manifest.json`] = { version: "2.1.5", platforms: { "linux-x64": { checksum: hex("a") }, "linux-arm64": { checksum: hex("b") } } };
  const pin = await buildVendorPin("claude-code", null, null);
  assert.equal(pin.version, "2.1.5");
  assert.deepEqual(pin.assets["x86_64-linux"], { url: `${CLAUDE}/2.1.5/linux-x64/claude`, hash: sri("sha256", hex("a")), checksumSource: `${CLAUDE}/2.1.5/manifest.json` });
  assert.equal(pin.assets["aarch64-linux"].hash, sri("sha256", hex("b")));
});

test("claude: `latest` is read once per run, with its Last-Modified", async () => {
  routes[`${CLAUDE}/2.1.5/manifest.json`] = { version: "2.1.5", platforms: { "linux-x64": { checksum: hex("a") }, "linux-arm64": { checksum: hex("b") } } };
  routes[`${CLAUDE}/latest`] = [200, "2.1.5\n", { "last-modified": "Fri, 13 Nov 2026 12:30:00 GMT" }];
  await buildVendorPin("claude-code", null, null);
  // A retry in the same run: the same answer, without asking again.
  routes[`${CLAUDE}/latest`] = [503, "down"];
  assert.deepEqual((await buildVendorPin("claude-code", null, null)).released, { at: "2026-11-13T12:30:00.000Z", kind: "published" });
  assert.equal(fetched.filter((u) => u === `${CLAUDE}/latest`).length, 1);
});

test("claude: the release time is when `latest` moved, else the manifest's buildDate", async () => {
  const manifest = { version: "2.1.5", buildDate: "2026-11-13T09:00:00Z", platforms: { "linux-x64": { checksum: hex("a") }, "linux-arm64": { checksum: hex("b") } } };
  routes[`${CLAUDE}/2.1.5/manifest.json`] = manifest;
  routes[`${CLAUDE}/latest`] = [200, "2.1.5\n", { "last-modified": "Fri, 13 Nov 2026 12:30:00 GMT" }];
  assert.deepEqual((await buildVendorPin("claude-code", null, null)).released, { at: "2026-11-13T12:30:00.000Z", kind: "published" });
  // Pinned by name: `latest` isn't read. An empty name is refused.
  clearFetched();
  fetched = [];
  assert.deepEqual((await buildVendorPin("claude-code", "2.1.5", null)).released, { at: "2026-11-13T09:00:00Z", kind: "built" });
  assert.ok(!fetched.includes(`${CLAUDE}/latest`));
  await assert.rejects(buildVendorPin("claude-code", "", null), /unexpected version string/);
  // A Last-Modified that is missing or isn't an HTTP date: buildDate.
  for (const headers of [{}, { "last-modified": "yesterday-ish" }, { "last-modified": "2026-11-13" },
    { "last-modified": "Fri, 31 Feb 2026 12:30:00 GMT" }]) {
    clearFetched();
    routes[`${CLAUDE}/latest`] = [200, "2.1.5\n", headers];
    assert.deepEqual((await buildVendorPin("claude-code", null, null)).released, { at: "2026-11-13T09:00:00Z", kind: "built" });
  }
});

test("claude: a manifest for another version is refused", async () => {
  routes[`${CLAUDE}/2.1.5/manifest.json`] = { version: "2.1.4", platforms: {} };
  await assert.rejects(buildVendorPin("claude-code", "2.1.5", null), /manifest is for 2.1.4/);
});

test("claude: a missing platform checksum is refused", async () => {
  routes[`${CLAUDE}/2.1.5/manifest.json`] = { version: "2.1.5", platforms: { "linux-x64": { checksum: hex("a") } } };
  await assert.rejects(buildVendorPin("claude-code", "2.1.5", null), /not a sha256 checksum/);
});

const GROK = "https://storage.googleapis.com/grok-build-public-artifacts/cli";
const grokPin = (version: string, md5: string): Pin => ({
  name: "grok", version,
  assets: Object.fromEntries([["x86_64-linux", "linux-x86_64"], ["aarch64-linux", "linux-aarch64"]].map(([s, p]) =>
    [s, { url: `${GROK}/grok-${version}-${p}`, hash: `sha256-old-${s}`, md5, checksumSource: "none (downloaded)" }])),
});
const grokMd5 = (version: string, md5: string) => {
  for (const p of ["linux-x86_64", "linux-aarch64"]) routes[`${GROK}/grok-${version}-${p}`] = [200, "", { "x-goog-hash": `crc32c=AAAA==,md5=${md5}` }];
};

test("grok: same version and MD5 reuses the hash without downloading", async () => {
  routes[`${GROK}/stable`] = "1.0.7\n";
  grokMd5("1.0.7", "m1==");
  const pin = await buildVendorPin("grok", null, grokPin("1.0.7", "m1=="));
  assert.equal(pin.assets["x86_64-linux"].hash, "sha256-old-x86_64-linux");
  assert.deepEqual(prefetched, []);
});

test("grok: the release time is when `stable` moved, else the file's upload time", async () => {
  const grokFiles = (v: string, upload = "Thu, 17 Dec 2026 18:10:24 GMT") => {
    for (const p of ["linux-x86_64", "linux-aarch64"]) {
      routes[`${GROK}/grok-${v}-${p}`] = [200, "", { "x-goog-hash": "md5=m1==", "last-modified": upload }];
    }
  };
  grokFiles("1.0.116");
  routes[`${GROK}/stable`] = [200, "1.0.116\n", { "last-modified": "Fri, 18 Dec 2026 17:36:52 GMT" }];
  assert.deepEqual((await buildVendorPin("grok", null, null)).released, { at: "2026-12-18T17:36:52.000Z", kind: "published" });
  assert.equal(fetched.filter((u) => u === `${GROK}/stable`).length, 1);
  // Pinned by name: `stable` isn't read, falls back to upload time. An empty name is refused.
  clearFetched();
  fetched = [];
  assert.deepEqual((await buildVendorPin("grok", "1.0.116", null)).released, { at: "2026-12-17T18:10:24.000Z", kind: "uploaded" });
  assert.ok(!fetched.includes(`${GROK}/stable`));
  await assert.rejects(buildVendorPin("grok", "", null), /unexpected version string/);
  // A Last-Modified on `stable` that is missing or isn't an HTTP date: upload time.
  for (const headers of [{}, { "last-modified": "yesterday-ish" }, { "last-modified": "2026-12-18" },
    { "last-modified": "Fri, 31 Feb 2026 12:30:00 GMT" }]) {
    clearFetched();
    routes[`${GROK}/stable`] = [200, "1.0.116\n", headers];
    assert.deepEqual((await buildVendorPin("grok", null, null)).released, { at: "2026-12-17T18:10:24.000Z", kind: "uploaded" });
  }
});

test("grok: a changed MD5 or version downloads again", async () => {
  grokMd5("1.0.7", "m2==");
  const pin = await buildVendorPin("grok", "1.0.7", grokPin("1.0.7", "m1=="));
  assert.equal(prefetched.length, 2);
  assert.equal(pin.assets["x86_64-linux"].md5, "m2==");
  grokMd5("1.0.8", "m1==");
  prefetched = [];
  await buildVendorPin("grok", "1.0.8", grokPin("1.0.7", "m1=="));
  assert.equal(prefetched.length, 2);
});

test("grok (updater): a held new version is skipped before any download or HEAD", async () => {
  routes[`${GROK}/stable`] = "1.0.8\n";
  const err = await buildVendorPin("grok", null, grokPin("1.0.7", "m1=="), { held: (v) => v === "1.0.8" }).catch((e) => e);
  assert.ok(err instanceof Skip && err.kind === "held" && err.version === "1.0.8");
  assert.deepEqual([prefetched, fetched], [[], [`${GROK}/stable`]]);
});

test("grok (updater): a changed MD5 at the same version is an integrity skip, without downloading", async () => {
  grokMd5("1.0.7", "m2==");
  const err = await buildVendorPin("grok", "1.0.7", grokPin("1.0.7", "m1=="), { held: () => false }).catch((e) => e);
  assert.ok(err instanceof Skip && err.kind === "integrity");
  assert.deepEqual(prefetched, []);
});

const grokUrls = (v: string) => [`${GROK}/grok-${v}-linux-x86_64`, `${GROK}/grok-${v}-linux-aarch64`];

test("grok: both systems' HEADs run together, then both downloads; the assets keep their order", async () => {
  grokMd5("1.0.8", "m1==");
  const urls = grokUrls("1.0.8");
  together(...urls); // the HEADs
  together(...urls.map((u) => `download:${u}`));
  const pin = await buildVendorPin("grok", "1.0.8", grokPin("1.0.7", "m1=="));
  assert.deepEqual(alone, []);
  assert.deepEqual(prefetched, urls);
  assert.deepEqual(Object.keys(pin.assets), ["x86_64-linux", "aarch64-linux"]);
});

test("grok (updater): an integrity problem on either system stops it before any download", async () => {
  // x86_64's MD5 is unknown (it would be downloaded); aarch64's changed.
  const [x86, arm] = grokUrls("1.0.7");
  routes[x86] = [200, "", {}];
  routes[arm] = [200, "", { "x-goog-hash": "md5=m2==" }];
  const err = await buildVendorPin("grok", "1.0.7", grokPin("1.0.7", "m1=="), { held: () => false }).catch((e) => e);
  assert.ok(err instanceof Skip && err.kind === "integrity");
  assert.deepEqual(prefetched, []);
});

test("grok (updater): x86_64's integrity problem wins over aarch64's failed HEAD, as one after another", async () => {
  const [x86] = grokUrls("1.0.7");
  routes[x86] = [200, "", { "x-goog-hash": "md5=m2==" }]; // changed; aarch64's HEAD is a 404
  const err = await buildVendorPin("grok", "1.0.7", grokPin("1.0.7", "m1=="), { held: () => false }).catch((e) => e);
  assert.ok(err instanceof Skip && err.kind === "integrity", String(err));
  assert.deepEqual(prefetched, []);
});

test("grok: with both HEADs failing, the error is x86_64's, as one after another", async () => {
  const err = await buildVendorPin("grok", "1.0.7", null).catch((e) => e);
  assert.match(String(err?.message), /linux-x86_64/);
});

test("update: a resolver's skip becomes that package's observation", async () => {
  const dir = mkdtempSync(join(tmpdir(), "pins-test-"));
  try {
    writeFileSync(join(dir, "grok.json"), JSON.stringify(grokPin("1.0.7", "m1==")));
    routes[`${GROK}/stable`] = "1.0.8\n";
    const r = new Report(dir);
    await resolveVendor(r, "grok", new Set(["grok\u00001.0.8"]), false);
    assert.deepEqual(r.observations.map((o) => [o.kind, o.package, o.version]), [["held", "grok", "1.0.8"]]);
    assert.deepEqual(r.changed, []);
    // What upstream points at is still known, for the npm comparison.
    assert.equal(r.resolved.get("grok"), "1.0.8");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("gcsHead: HEAD is retried like any read", async () => {
  let n = 0;
  globalThis.fetch = (async (_url: string, init: RequestInit) => {
    assert.equal(init.method, "HEAD");
    return ++n === 1 ? new Response(null, { status: 503 }) : new Response(null, { status: 200, headers: { "x-goog-hash": "crc32c=x==,md5=abc==", "last-modified": "Tue, 10 Nov 2026 08:00:00 GMT" } });
  }) as typeof fetch;
  assert.deepEqual(await gcsHead("https://x/grok"), { md5: "abc==", lastModified: "Tue, 10 Nov 2026 08:00:00 GMT" });
  assert.equal(n, 2);
});

const CURSOR_LAB = "https://downloads.cursor.com/lab";
/** cursor's x86_64 file, which the resolver HEADs for its upload time. */
const cursorFile = (v: string, headers: Record<string, string> = { "last-modified": "Fri, 13 Nov 2026 08:00:00 GMT" }) => {
  routes[`${CURSOR_LAB}/${v}/linux/x64/agent-cli-package.tar.gz`] = [200, "", headers];
};

test("cursor: version from the install script, hash from each sidecar", async () => {
  routes["https://cursor.com/install"] = 'curl -fsSL "https://downloads.cursor.com/lab/2026.11.01-abc/linux/x64/agent-cli-package.tar.gz"';
  for (const [arch, c] of [["x64", "c"], ["arm64", "d"]]) {
    routes[`https://downloads.cursor.com/lab/2026.11.01-abc/linux/${arch}/agent-cli-package.tar.gz.sha256`] = `${hex(c)}  agent-cli-package.tar.gz\n`;
  }
  cursorFile("2026.11.01-abc");
  const pin = await buildVendorPin("cursor-agent", null, null);
  assert.equal(pin.version, "2026.11.01-abc");
  assert.equal(pin.assets["aarch64-linux"].hash, sri("sha256", hex("d")));
});

test("cursor: the release time is the x86_64 file's upload time, read with the sidecars", async () => {
  const side = (arch: string) => `${CURSOR_LAB}/1/linux/${arch}/agent-cli-package.tar.gz.sha256`;
  routes[side("x64")] = `${hex("c")}  agent-cli-package.tar.gz\n`;
  routes[side("arm64")] = `${hex("d")}  agent-cli-package.tar.gz\n`;
  cursorFile("1");
  together(side("x64"), side("arm64"), `${CURSOR_LAB}/1/linux/x64/agent-cli-package.tar.gz`);
  const pin = await buildVendorPin("cursor-agent", "1", null);
  assert.deepEqual(alone, []);
  assert.deepEqual(pin.released, { at: "2026-11-13T08:00:00.000Z", kind: "uploaded" });
  assert.deepEqual(heads, [`${CURSOR_LAB}/1/linux/x64/agent-cli-package.tar.gz`]);
  // No Last-Modified, or one that isn't an HTTP date: "seen", or unknown.
  const settle = (p: Pin) => settleReleased(p, null, new Date("2026-11-13T12:00:00Z"), false).released;
  for (const [headers, want] of [[{}, { at: "2026-11-13T12:00:00.000Z", kind: "seen" }], [{ "last-modified": "2026-11-13" }, undefined],
    [{ "last-modified": "Fri, 31 Feb 2026 12:30:00 GMT" }, undefined], [{ "last-modified": "" }, undefined]] as const) {
    clearFetched();
    cursorFile("1", headers);
    assert.deepEqual(settle(await buildVendorPin("cursor-agent", "1", null)), want, JSON.stringify(headers));
  }
  // The HEAD fails (the file is missing, or the server keeps failing): the
  // pin still resolves, with no time.
  for (const r of [[404, "gone"], [503, "down"]] as const) {
    clearFetched();
    routes[`${CURSOR_LAB}/1/linux/x64/agent-cli-package.tar.gz`] = [...r];
    const p = await buildVendorPin("cursor-agent", "1", null);
    assert.equal(p.version, "1");
    assert.equal(p.released, undefined);
  }
  // One 20 s deadline shared by every attempt and the waits between them:
  // a Retry-After past it ends the HEAD at once, rather than waiting and
  // asking again.
  clearFetched();
  heads = [];
  routes[`${CURSOR_LAB}/1/linux/x64/agent-cli-package.tar.gz`] = [429, "", { "retry-after": "25" }];
  assert.equal((await buildVendorPin("cursor-agent", "1", null)).released, undefined);
  assert.equal(heads.length, 1);
  // A version already pinned keeps its time: no HEAD.
  clearFetched();
  heads = [];
  cursorFile("1");
  assert.equal((await buildVendorPin("cursor-agent", "1", { name: "cursor-agent", version: "1", assets: {} })).released, undefined);
  assert.deepEqual(heads, []);
});

test("cursor: both sidecars are fetched together; a problem with x86_64's is the one reported", async () => {
  const side = (arch: string) => `https://downloads.cursor.com/lab/1/linux/${arch}/agent-cli-package.tar.gz.sha256`;
  routes[side("x64")] = `${hex("c")}  agent-cli-package.tar.gz\n`;
  routes[side("arm64")] = `${hex("d")}  agent-cli-package.tar.gz\n`;
  cursorFile("1");
  together(side("x64"), side("arm64"));
  const pin = await buildVendorPin("cursor-agent", "1", null);
  assert.deepEqual(alone, []);
  assert.deepEqual(Object.keys(pin.assets), ["x86_64-linux", "aarch64-linux"]);
  // x86_64's sidecar names another file and aarch64's is missing: the first.
  clearFetched();
  routes[side("x64")] = `${hex("c")}  other.tar.gz\n`;
  delete routes[side("arm64")];
  await assert.rejects(buildVendorPin("cursor-agent", "1", null), /no entries for agent-cli-package/);
});

test("cursor: a sidecar for another file is refused", async () => {
  for (const arch of ["x64", "arm64"]) {
    routes[`https://downloads.cursor.com/lab/1/linux/${arch}/agent-cli-package.tar.gz.sha256`] = `${hex("c")}  other.tar.gz\n`;
  }
  await assert.rejects(buildVendorPin("cursor-agent", "1", null), /no entries/);
});

test("github: an unprefixed tag with licenses: [] fetches no license and keeps releaseNotes", async () => {
  const repo = "google-antigravity/antigravity-cli", tag = "1.6.4";
  const dl = `https://github.com/${repo}/releases/download/${tag}`;
  routes[`https://api.github.com/repos/${repo}/releases/tags/${tag}`] = {
    tag_name: tag, draft: false, prerelease: false, published_at: "2026-12-24T04:25:48Z",
    assets: [
      { id: 1, name: "agy_cli_linux_x64.tar.gz", digest: `sha256:${hex("e")}`, browser_download_url: `${dl}/agy_cli_linux_x64.tar.gz` },
      { id: 2, name: "agy_cli_linux_arm64.tar.gz", digest: `sha256:${hex("f")}`, browser_download_url: `${dl}/agy_cli_linux_arm64.tar.gz` },
    ],
  };
  routes[`https://api.github.com/repos/${repo}/git/ref/tags/${tag}`] = { object: { type: "commit", sha: COMMIT } };
  const pin = await buildGithubPin("antigravity", repo, tag, {
    "x86_64-linux": "agy_cli_linux_x64.tar.gz",
    "aarch64-linux": "agy_cli_linux_arm64.tar.gz",
  }, { licenses: [] });
  assert.equal(pin.version, "1.6.4");
  assert.equal(pin.tag, "1.6.4");
  assert.deepEqual(pin.licenses, {});
  assert.deepEqual(pin.released, { at: "2026-12-24T04:25:48Z", kind: "published" });
  assert.equal(releaseNotes(pin), `https://github.com/${repo}/releases/tag/${tag}`);
  assert.ok(!fetched.some((u) => new URL(u).hostname === "raw.githubusercontent.com"));
});

const KIRO = "https://desktop-release.q.us-east-1.amazonaws.com";

test("pin vendor: the CLI writes the exact version requested", () => {
  const dir = mkdtempSync(join(tmpdir(), "manual-pin-"));
  try {
    for (const src of ["scripts", "shared"]) cpSync(join(import.meta.dirname, "..", src), join(dir, src), { recursive: true });
    mkdirSync(join(dir, "versions"));
    const manifest = (version: string) => ({
      version,
      packages: ["x86_64", "aarch64"].map((arch) => ({
        os: "linux", download: `${version}/kirocli-${arch}-linux.tar.gz`, sha256: hex("a"),
      })),
    });
    const responses = {
      [`${KIRO}/1.2.3/manifest.json`]: manifest("1.2.3"),
      [`${KIRO}/latest/manifest.json`]: manifest("2.0.0"),
    };
    writeFileSync(join(dir, "fetch.mjs"), `
      const responses = ${JSON.stringify(responses)};
      globalThis.fetch = async (url) => Object.hasOwn(responses, String(url))
        ? Response.json(responses[String(url)])
        : new Response("unexpected URL", { status: 404 });
    `);
    const run = spawnSync(process.execPath, ["--import", "./fetch.mjs", "scripts/pin.ts", "vendor", "kiro-cli", "1.2.3"],
      { cwd: dir, encoding: "utf8", timeout: 30_000, env: { HOME: dir, PATH: process.env.PATH } });
    assert.equal(run.status, 0, `pin vendor failed: ${run.error ?? run.stderr}`);
    const written = JSON.parse(readFileSync(join(dir, "versions", "kiro-cli.json"), "utf8"));
    assert.equal(written.version, "1.2.3", "pin vendor must write the requested Kiro version");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("kiro: one manifest entry per architecture", async () => {
  routes[`${KIRO}/latest/manifest.json`] = { version: "1.20.0", packages: [
    { os: "linux", download: "1.20.0/kirocli-x86_64-linux.tar.gz", sha256: hex("1") },
    { os: "linux", download: "1.20.0/kirocli-aarch64-linux.tar.gz", sha256: hex("2") },
    { os: "macos", download: "1.20.0/kirocli-aarch64-linux.tar.gz", sha256: hex("3") },
  ] };
  const pin = await buildVendorPin("kiro-cli", null, null);
  assert.equal(pin.assets["aarch64-linux"].hash, sri("sha256", hex("2")));
  assert.equal(pin.released, undefined, "no Last-Modified: no time");

  routes[`${KIRO}/1.20.0/manifest.json`] = { version: "1.19.0", packages: [] };
  await assert.rejects(buildVendorPin("kiro-cli", "1.20.0", null), /names version 1.19.0/);
});

test("kiro: the release time is when `latest` was written, read only for `latest`", async () => {
  const manifest = { version: "1.20.0", packages: [
    { os: "linux", download: "1.20.0/kirocli-x86_64-linux.tar.gz", sha256: hex("1") },
    { os: "linux", download: "1.20.0/kirocli-aarch64-linux.tar.gz", sha256: hex("2") },
  ] };
  routes[`${KIRO}/latest/manifest.json`] = [200, JSON.stringify(manifest), { "last-modified": "Thu, 26 Nov 2026 00:11:33 GMT" }];
  assert.deepEqual((await buildVendorPin("kiro-cli", null, null)).released, { at: "2026-11-26T00:11:33.000Z", kind: "published" });
  // Pinned by name: the version's own manifest says nothing about the release.
  routes[`${KIRO}/1.20.0/manifest.json`] = [200, JSON.stringify(manifest), { "last-modified": "Thu, 26 Nov 2026 00:11:33 GMT" }];
  assert.equal((await buildVendorPin("kiro-cli", "1.20.0", null)).released, undefined);
  // A Last-Modified that isn't an HTTP date: no time.
  for (const headers of [{ "last-modified": "yesterday-ish" }, { "last-modified": "Fri, 31 Feb 2026 12:30:00 GMT" }]) {
    clearFetched();
    routes[`${KIRO}/latest/manifest.json`] = [200, JSON.stringify(manifest), headers];
    assert.equal((await buildVendorPin("kiro-cli", null, null)).released, undefined);
  }
});

const MUSE = "https://lookaside.facebook.com/lookaside/muse/download/";
const museUrl = (file: string) => `${MUSE}?${new URLSearchParams({ channel: "muse", version: "1.4", file })}`;

test("muse: artifact URLs must be the expected lookaside ones", async () => {
  routes["https://api.meta.ai/muse-code/channels/muse-stable"] = { version: "1.4" };
  routes[museUrl("manifest.json")] = { version: "1.4", checksum_algorithm: "sha256", artifacts: {
    x86_linux: { url: museUrl("muse-x86-linux"), checksum: hex("4") },
    aarch64_linux: { url: museUrl("muse-aarch64-linux"), checksum: hex("5") },
  } };
  const pin = await buildVendorPin("muse", null, null);
  assert.equal(pin.assets["x86_64-linux"].url, museUrl("muse-x86-linux"));

  clearFetched();
  routes[museUrl("manifest.json")] = { version: "1.4", checksum_algorithm: "sha256", artifacts: {
    x86_linux: { url: "https://evil.example/muse", checksum: hex("4") },
  } };
  await assert.rejects(buildVendorPin("muse", null, null), /unexpected muse URL/);
});

test("vendor: an unknown name or a strange version is refused", async () => {
  await assert.rejects(buildVendorPin("nope", null, null), /unknown vendor/);
  await assert.rejects(buildVendorPin("claude-code", "../x", null), /unexpected version string/);
});

// ---- GitHub -------------------------------------------------------------------

const API = "https://api.github.com/repos/o/r";
const COMMIT = "c".repeat(40);
const DL = "https://github.com/o/r/releases/download/v1.2.3";

function release(extra: Record<string, unknown> = {}, sums?: string) {
  const assets: any[] = [
    { id: 1, name: "tool-1.2.3-x64.tar.gz", digest: `sha256:${hex("a")}`, browser_download_url: `${DL}/tool-1.2.3-x64.tar.gz` },
    { id: 2, name: "tool-1.2.3-arm64.tar.gz", digest: `sha256:${hex("b")}`, browser_download_url: `${DL}/tool-1.2.3-arm64.tar.gz` },
  ];
  if (sums !== undefined) {
    assets.push({ id: 3, name: "SHA256SUMS", digest: null, browser_download_url: `${DL}/SHA256SUMS` });
    routes[`${DL}/SHA256SUMS`] = sums;
  }
  routes[`${API}/releases/tags/v1.2.3`] = { tag_name: "v1.2.3", draft: false, prerelease: false, assets, ...extra };
}
const wanted = { "x86_64-linux": "tool-{version}-x64.tar.gz", "aarch64-linux": "tool-{version}-arm64.tar.gz" };
const lightweightTag = () => { routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "commit", sha: COMMIT } }; };

test("github: digests, a nested annotated tag and the license at that commit", async () => {
  release({}, `${hex("a")}  tool-1.2.3-x64.tar.gz\n${hex("b")}  tool-1.2.3-arm64.tar.gz\n`);
  routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "tag", sha: "t1" } };
  routes[`${API}/git/tags/t1`] = { object: { type: "tag", sha: "t2" } };
  routes[`${API}/git/tags/t2`] = { object: { type: "commit", sha: COMMIT } };
  routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted);
  assert.equal(pin.version, "1.2.3");
  assert.deepEqual(pin.assets["x86_64-linux"], { url: `${DL}/tool-1.2.3-x64.tar.gz`, hash: sri("sha256", hex("a")), assetId: 1, digest: `sha256:${hex("a")}` });
  assert.deepEqual(pin.licenses, { LICENSE: { url: `https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`, hash: sri("sha256", sha256Hex("MIT")) } });
});

test("github: license hashes are reused only while the tag's commit is unchanged", async () => {
  release();
  lightweightTag();
  const url = `https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`;
  const previous: Pin = { name: "tool", version: "1.2.2", assets: {}, licenses: { LICENSE: { url, hash: "sha256-kept" } } };
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { previous });
  assert.equal(pin.licenses!.LICENSE.hash, "sha256-kept");
  assert.ok(!fetched.includes(url));

  clearFetched();
  routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "commit", sha: "d".repeat(40) } };
  routes[`https://raw.githubusercontent.com/o/r/${"d".repeat(40)}/LICENSE`] = "MIT2";
  const moved = await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { previous });
  assert.equal(moved.licenses!.LICENSE.hash, sri("sha256", sha256Hex("MIT2")));
});

test("github: a checksum file that disagrees with GitHub's digest is refused", async () => {
  release({}, `${hex("f")}  tool-1.2.3-x64.tar.gz\n${hex("b")}  tool-1.2.3-arm64.tar.gz\n`);
  lightweightTag();
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /SHA256SUMS says/);
});

test("github: SHA256SUMS without the asset fails unless partial sums are allowed", async () => {
  release({}, `${hex("a")}  tool-1.2.3-x64.tar.gz\n`);
  lightweightTag();
  routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /no entries for tool-1.2.3-arm64/);
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { partialSums: true });
  assert.equal(pin.assets["aarch64-linux"].hash, sri("sha256", hex("b")));
});

test("github: drafts, unexpected prereleases and odd URLs are refused", async () => {
  release({ draft: true });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /is a draft/);
  clearFetched();
  release({ prerelease: true });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /is a prerelease/);
  clearFetched();
  release();
  (routes[`${API}/releases/tags/v1.2.3`] as any).assets[0].browser_download_url = "https://evil.example/x";
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /unexpected download URL/);
  await assert.rejects(buildGithubPin("tool", "o/r", "v1;rm", wanted), /bad tag/);
});

test("github: a tag that never reaches a commit is refused", async () => {
  release();
  routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "tag", sha: "loop" } };
  routes[`${API}/git/tags/loop`] = { object: { type: "tag", sha: "loop" } };
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /nested too deeply/);
  clearFetched();
  routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "tree", sha: COMMIT } };
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /can't resolve the tag's commit/);
});

test("github: the release and the tag, each system's sidecar, and the license files run together", async () => {
  release();
  const rel: any = routes[`${API}/releases/tags/v1.2.3`];
  for (const [i, a] of ["tool-1.2.3-x64.tar.gz", "tool-1.2.3-arm64.tar.gz"].entries()) {
    rel.assets.push({ id: 10 + i, name: `${a}.sha256`, digest: null, browser_download_url: `${DL}/${a}.sha256` });
    routes[`${DL}/${a}.sha256`] = `${hex(i ? "b" : "a")}\n`;
  }
  lightweightTag();
  const lic = (p: string) => `https://raw.githubusercontent.com/o/r/${COMMIT}/${p}`;
  routes[lic("LICENSE")] = "MIT";
  routes[lic("NOTICE")] = "notice";
  together(`${API}/releases/tags/v1.2.3`, `${API}/git/ref/tags/v1.2.3`);
  together(`${DL}/tool-1.2.3-x64.tar.gz.sha256`, `${DL}/tool-1.2.3-arm64.tar.gz.sha256`);
  together(lic("LICENSE"), lic("NOTICE"));
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { licenses: ["LICENSE", "NOTICE"] });
  assert.deepEqual(alone, []);
  assert.deepEqual(Object.keys(pin.assets), ["x86_64-linux", "aarch64-linux"]);
  assert.deepEqual(Object.keys(pin.licenses!), ["LICENSE", "NOTICE"]);
});

test("released: GitHub pins carry the release's published_at", async () => {
  release({ published_at: "2026-11-13T10:00:00Z" });
  lightweightTag();
  routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted);
  assert.deepEqual(pin.released, { at: "2026-11-13T10:00:00Z", kind: "published" });
});

test("released: claude's buildDate (by name), grok's and cursor's Last-Modified", async () => {
  routes[`${CLAUDE}/2.0/manifest.json`] = { version: "2.0", buildDate: "2026-11-13T09:00:00Z", platforms: { "linux-x64": { checksum: hex("a") }, "linux-arm64": { checksum: hex("b") } } };
  assert.deepEqual((await buildVendorPin("claude-code", "2.0", null)).released, { at: "2026-11-13T09:00:00Z", kind: "built" });
  for (const p of ["linux-x86_64", "linux-aarch64"]) {
    routes[`${GROK}/grok-1.0.9-${p}`] = [200, "", { "x-goog-hash": "md5=m1==", "last-modified": "Fri, 13 Nov 2026 08:00:00 GMT" }];
  }
  assert.deepEqual((await buildVendorPin("grok", "1.0.9", null)).released, { at: "2026-11-13T08:00:00.000Z", kind: "uploaded" });
  routes["https://cursor.com/install"] = 'curl -fsSL "https://downloads.cursor.com/lab/2026.11.01-abc/linux/x64/agent-cli-package.tar.gz"';
  for (const [arch, c] of [["x64", "c"], ["arm64", "d"]]) {
    routes[`https://downloads.cursor.com/lab/2026.11.01-abc/linux/${arch}/agent-cli-package.tar.gz.sha256`] = `${hex(c)}  agent-cli-package.tar.gz\n`;
  }
  cursorFile("2026.11.01-abc");
  assert.deepEqual((await buildVendorPin("cursor-agent", null, null)).released, { at: "2026-11-13T08:00:00.000Z", kind: "uploaded" });
});

test("released: a grok Last-Modified that doesn't parse is unknown, not seen", async () => {
  for (const p of ["linux-x86_64", "linux-aarch64"]) {
    routes[`${GROK}/grok-1.0.9-${p}`] = [200, "", { "x-goog-hash": "md5=m1==", "last-modified": "yesterday-ish" }];
  }
  const pin = await buildVendorPin("grok", "1.0.9", null);
  assert.equal(settleReleased(pin, null, new Date("2026-11-13T12:00:00Z"), false).released, undefined);
  // No header at all: the run's time, as "seen".
  for (const p of ["linux-x86_64", "linux-aarch64"]) {
    routes[`${GROK}/grok-1.0.9-${p}`] = [200, "", { "x-goog-hash": "md5=m1==" }];
  }
  const none = await buildVendorPin("grok", "1.0.9", null);
  assert.deepEqual(settleReleased(none, null, new Date("2026-11-13T12:00:00Z"), false).released, { at: "2026-11-13T12:00:00.000Z", kind: "seen" });
});

test("github: a problem with the release is reported before one with the tag", async () => {
  release({ draft: true }); // and no tag ref at all
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /is a draft/);
});

test("github: bad license paths are refused before any request", async () => {
  for (const licenses of [["../x"], ["a/LICENSE", "b/LICENSE"], ["a b"]]) {
    await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted, { licenses }), /license/);
  }
  assert.deepEqual(fetched, []);
});

test("prefetch: the SRI hash of the downloaded bytes, retried like any read", async () => {
  let n = 0;
  globalThis.fetch = (async () => (++n === 1 ? new Response("busy", { status: 503 }) : new Response("grok bytes"))) as typeof fetch;
  assert.equal(await prefetch("https://x/grok"), sri("sha256", sha256Hex("grok bytes")));
  assert.equal(n, 2);
});

const sha512B64 = (byte: number) => Buffer.alloc(64, byte).toString("base64");
const mkFeed = (v: string, deb: string, sha512: string, size: number) =>
  `version: ${v}\nfiles:\n  - url: T3-Code.AppImage\n    sha512: ${sha512B64(0x99)}\n    size: 999\n  - url: ${deb}\n    sha512: ${sha512}\n    size: ${size}\npath: T3-Code.AppImage\nsha512: ${sha512B64(0x99)}\nreleaseDate: '2026-11-12T00:00:00.000Z'\n`;

test("update: the nightly pins take the nightly (a prerelease), never the newer latest-channel release", async () => {
  const dir = mkdtempSync(join(tmpdir(), "pins-test-"));
  const env = process.env.GH_TOKEN;
  process.env.GH_TOKEN = "test";
  try {
    const repo = "pingdotgg/t3code";
    const release = (tag: string, prerelease: boolean) => {
      const v = tag.slice(1), dl = `https://github.com/${repo}/releases/download/${tag}`;
      const prefix = prerelease ? "nightly" : "latest";
      const names = [`t3-${v}-linux-x64.tar.gz`, `t3-${v}-linux-arm64.tar.gz`, `T3-Code-${v}-amd64.deb`, `T3-Code-${v}-arm64.deb`];
      const assets: any[] = names.map((name, i) => ({ id: i + 1, name, size: 1000 + i, digest: `sha256:${hex("abcd"[i])}`, browser_download_url: `${dl}/${name}` }));
      assets.push({ id: 9, name: "SHA256SUMS", digest: null, browser_download_url: `${dl}/SHA256SUMS` });
      routes[`${dl}/SHA256SUMS`] = names.map((n, i) => `${hex("abcd"[i])}  ${n}`).join("\n") + "\n";
      const feedNames = [`${prefix}-linux.yml`, `${prefix}-linux-arm64.yml`];
      for (const [j, feedName] of feedNames.entries()) {
        const body = mkFeed(v, names[2 + j], sha512B64(j + 1), 1002 + j);
        routes[`${dl}/${feedName}`] = body;
        assets.push({ id: 10 + j, name: feedName, size: Buffer.byteLength(body), digest: `sha256:${sha256Hex(body)}`, browser_download_url: `${dl}/${feedName}` });
      }
      routes[`https://api.github.com/repos/${repo}/releases/tags/${tag}`] = { tag_name: tag, draft: false, prerelease, assets };
      routes[`https://api.github.com/repos/${repo}/git/ref/tags/${tag}`] = { object: { type: "commit", sha: COMMIT } };
      return { tagName: tag, isPrerelease: prerelease, isDraft: false, createdAt: "2026-11-12T00:00:00Z", releaseAssets: { nodes: [...names, "SHA256SUMS", ...feedNames].map((name) => ({ name })) } };
    };
    routes[`https://raw.githubusercontent.com/${repo}/${COMMIT}/LICENSE`] = "MIT";
    for (const name of ["t3code", "t3code-nightly"]) {
      writeFileSync(join(dir, `${name}.json`), JSON.stringify({ name, version: "0.1.9", assets: {},
        browser: { source: sourceUrl(repo, COMMIT) }, speech: { checked: catalogUrl(repo, COMMIT), fromCatalog: true } }));
    }
    const latest = release("v0.2.0", false), nightly = release("v0.1.10-nightly.20261112.4564", true);
    const doc = { data: { repository: { latestRelease: latest, releases: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: [latest, nightly] } } } };
    const r = new Report(dir);
    await resolveT3code(r, new Set(), false, new Set(["t3code", "t3code-nightly"]), new Date("2026-11-13T00:00:00Z"), async () => doc);
    assert.deepEqual(r.observations.filter((o) => o.kind === "resolve-failed"), []);
    assert.deepEqual(r.changed.map((c) => [c.name, c.to]).sort(), [["t3code", "0.2.0"], ["t3code-nightly", "0.1.10-nightly.20261112.4564"]]);
    assert.equal(r.pins.get("t3code")!.assets["x86_64-linux"].publishedSha512, `sha512-${sha512B64(1)}`);
    assert.equal(r.pins.get("t3code-nightly")!.assets["aarch64-linux"].publishedSha512, `sha512-${sha512B64(2)}`);
  } finally {
    if (env === undefined) delete process.env.GH_TOKEN; else process.env.GH_TOKEN = env;
    rmSync(dir, { recursive: true, force: true });
  }
});

test("update: a t3code release whose SHA256SUMS lists only the CLI archives still pins the desktop app", async () => {
  const dir = mkdtempSync(join(tmpdir(), "pins-test-"));
  const env = process.env.GH_TOKEN;
  process.env.GH_TOKEN = "test";
  try {
    const repo = "pingdotgg/t3code", tag = "v0.2.0", v = "0.2.0";
    const dl = `https://github.com/${repo}/releases/download/${tag}`;
    const names = [`t3-${v}-linux-x64.tar.gz`, `t3-${v}-linux-arm64.tar.gz`, `T3-Code-${v}-amd64.deb`, `T3-Code-${v}-arm64.deb`];
    const assets: any[] = names.map((name, i) => ({ id: i + 1, name, size: 2000 + i, digest: `sha256:${hex("abcd"[i])}`, browser_download_url: `${dl}/${name}` }));
    assets.push({ id: 9, name: "SHA256SUMS", digest: null, browser_download_url: `${dl}/SHA256SUMS` });
    routes[`${dl}/SHA256SUMS`] = `${hex("a")}  ${names[0]}\n${hex("b")}  ${names[1]}\n`;
    const feedNames = ["latest-linux.yml", "latest-linux-arm64.yml"];
    for (const [j, feedName] of feedNames.entries()) {
      const body = mkFeed(v, names[2 + j], sha512B64(j + 3), 2002 + j);
      routes[`${dl}/${feedName}`] = body;
      assets.push({ id: 10 + j, name: feedName, size: Buffer.byteLength(body), digest: `sha256:${sha256Hex(body)}`, browser_download_url: `${dl}/${feedName}` });
    }
    routes[`https://api.github.com/repos/${repo}/releases/tags/${tag}`] = { tag_name: tag, draft: false, prerelease: false, assets };
    routes[`https://api.github.com/repos/${repo}/git/ref/tags/${tag}`] = { object: { type: "commit", sha: COMMIT } };
    routes[`https://raw.githubusercontent.com/${repo}/${COMMIT}/LICENSE`] = "MIT";
    // The browser and speech records for this commit are kept (no requests);
    // the Electron version's file is missing (unknown, a note).
    writeFileSync(join(dir, "t3code.json"), JSON.stringify({ name: "t3code", version: "0.1.9", assets: {},
      browser: { source: sourceUrl(repo, COMMIT) }, speech: { checked: catalogUrl(repo, COMMIT), fromCatalog: true } }));
    const node = { tagName: tag, isPrerelease: false, isDraft: false, createdAt: "2026-11-12T00:00:00Z", releaseAssets: { nodes: [...names, "SHA256SUMS", ...feedNames].map((name) => ({ name })) } };
    const doc = { data: { repository: { latestRelease: node, releases: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: [node] } } } };
    const r = new Report(dir);
    await resolveT3code(r, new Set(), false, new Set(["t3code"]), new Date("2026-11-13T00:00:00Z"), async () => doc);
    assert.deepEqual(r.observations.filter((o) => o.kind === "resolve-failed"), []);
    assert.deepEqual(r.changed.map((c) => [c.name, c.to]), [["t3code", "0.2.0"]]);
    assert.equal(r.pins.get("t3code")!.assets["aarch64-linux"].hash, sri("sha256", hex("d")));
    assert.equal(r.pins.get("t3code")!.assets["aarch64-linux"].publishedSha512, `sha512-${sha512B64(4)}`);
  } finally {
    if (env === undefined) delete process.env.GH_TOKEN; else process.env.GH_TOKEN = env;
    rmSync(dir, { recursive: true, force: true });
  }
});

// ---- update-feed parser & desktop feeds -------------------------------------

test("update-feed: parses electron-builder YAML and rejects malformed input", () => {
  const s = sha512B64(0x11);
  const valid = `version: '0.1.18'\nfiles:\n  - url: "T3-Code-0.1.18-amd64.deb"\n    sha512: ${s}\n    size: 225077396\nreleaseDate: '2026-12-26T00:35:36.905Z'\n`;
  assert.deepEqual(feedEntryFor(valid, "0.1.18", "T3-Code-0.1.18-amd64.deb", "latest-linux.yml"), { sha512: `sha512-${s}`, size: 225077396 });
  assert.equal(parseUpdateFeed(valid).files.length, 1);
  // Single-quoted escaped apostrophe works; double-quoted backslash is rejected.
  assert.equal(parseUpdateFeed(`version: '1''2'\nfiles:\n`).version, "1'2");
  assert.throws(() => parseUpdateFeed(`version: "1\\n2"\nfiles:\n`), /unsupported escape/);
  assert.throws(() => parseUpdateFeed(`version: 1.0.0\r\nfiles:\n`), /CR or tab/);
  assert.throws(() => parseUpdateFeed(`version: 1.0.0\nfiles:\n\t- url: a\n`), /CR or tab/);
  assert.throws(() => parseUpdateFeed(`version: 1.0.0\nversion: 1.0.0\nfiles:\n`), /duplicate key/);
  assert.throws(() => parseUpdateFeed(`version: [1.0.0]\nfiles:\n`), /unsupported YAML value/);
  assert.throws(() => parseUpdateFeed(`version: 1.0.0\nfiles:\n  - url: a\n    url: b\n`), /duplicate key/);
  assert.throws(() => feedEntryFor(valid, "0.1.19", "T3-Code-0.1.18-amd64.deb"), /for version 0\.1\.18/);
  assert.throws(() => feedEntryFor(valid, "0.1.18", "missing.deb"), /no entries/);
  // Conflicting duplicate entries and inline YAML comments in plain scalars are rejected.
  assert.throws(() => feedEntryFor(
    `version: 0.1.18\nfiles:\n  - url: a.deb\n    sha512: ${s}\n    size: 10\n  - url: a.deb\n    sha512: ${sha512B64(0x22)}\n    size: 10\n`,
    "0.1.18", "a.deb",
  ), /duplicate entries/);
  assert.throws(() => feedEntryFor(
    `version: 0.1.18\nfiles:\n  - url: a.deb # original\n    sha512: ${sha512B64(0x22)}\n    size: 10\n  - url: a.deb\n    sha512: ${s}\n    size: 10\n`,
    "0.1.18", "a.deb",
  ), /unsupported YAML syntax/);
  assert.throws(() => parseUpdateFeed(`version: # comment\nfiles:\n`), /unsupported YAML value/);
  // Non-canonical base64 padding bits in the 86th char are rejected.
  const nonCanonical = `${"A".repeat(85)}B==`;
  assert.throws(() => feedEntryFor(`version: 0.1.18\nfiles:\n  - url: a.deb\n    sha512: ${nonCanonical}\n    size: 10\n`, "0.1.18", "a.deb"), /non-canonical sha512/);
  assert.throws(() => feedEntryFor(`version: 0.1.18\nfiles:\n  - url: a.deb\n    sha512: ${s}\n    size: 0\n`, "0.1.18", "a.deb"), /invalid size/);
});

test("github: update feeds cross-check feed digest, asset size, and same-digest sha512 changes", async () => {
  const feeds = { "x86_64-linux": "latest-linux.yml", "aarch64-linux": "latest-linux-arm64.yml" };
  const setup = (xSize = 100, armSize = 200, xSha = sha512B64(1), armSha = sha512B64(2)) => {
    const f1 = mkFeed("1.2.3", "tool-1.2.3-x64.tar.gz", xSha, xSize);
    const f2 = mkFeed("1.2.3", "tool-1.2.3-arm64.tar.gz", armSha, armSize);
    routes[`${DL}/latest-linux.yml`] = f1;
    routes[`${DL}/latest-linux-arm64.yml`] = f2;
    routes[`${API}/releases/tags/v1.2.3`] = {
      tag_name: "v1.2.3", draft: false, prerelease: false,
      assets: [
        { id: 1, name: "tool-1.2.3-x64.tar.gz", size: 100, digest: `sha256:${hex("a")}`, browser_download_url: `${DL}/tool-1.2.3-x64.tar.gz` },
        { id: 2, name: "tool-1.2.3-arm64.tar.gz", size: 200, digest: `sha256:${hex("b")}`, browser_download_url: `${DL}/tool-1.2.3-arm64.tar.gz` },
        { id: 3, name: "latest-linux.yml", size: Buffer.byteLength(f1), digest: `sha256:${sha256Hex(f1)}`, browser_download_url: `${DL}/latest-linux.yml` },
        { id: 4, name: "latest-linux-arm64.yml", size: Buffer.byteLength(f2), digest: `sha256:${sha256Hex(f2)}`, browser_download_url: `${DL}/latest-linux-arm64.yml` },
      ],
    };
    lightweightTag();
    routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";
  };

  setup();
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { feeds });
  assert.equal(pin.assets["x86_64-linux"].publishedSha512, `sha512-${sha512B64(1)}`);
  assert.equal(pin.assets["aarch64-linux"].publishedSha512, `sha512-${sha512B64(2)}`);

  // Size mismatch against GitHub asset metadata fails.
  clearFetched();
  setup(999, 200);
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted, { feeds }), /says size 999, GitHub says 100/);

  // Feed bytes not matching GitHub's feed digest fails.
  clearFetched();
  setup();
  (routes[`${API}/releases/tags/v1.2.3`] as any).assets[2].digest = `sha256:${hex("f")}`;
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted, { feeds }), /downloaded bytes hash to/);

  // Feed larger than 64 KiB fails before download.
  clearFetched();
  setup();
  (routes[`${API}/releases/tags/v1.2.3`] as any).assets[2].size = 70_000;
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted, { feeds }), /limit 65536/);

  // Same version + same asset digest + different publishedSha512 fails permanently
  // (cannot slip through candidate()'s details-only path).
  clearFetched();
  setup(100, 200, sha512B64(9), sha512B64(2));
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted, { feeds, previous: pin }), /changed sha512 for the same/);
});

// ---- GitHub Immutable Releases (`gh release verify`) ------------------------

function attestationJson(repo: string, tag: string, refSha: string, assetHashes: Record<string, string>) {
  return JSON.stringify({
    verificationResult: {
      statement: {
        predicate: { repository: repo, tag },
        subject: [
          { uri: `pkg:github/${repo}@${tag}`, digest: { sha1: refSha } },
          ...Object.entries(assetHashes).map(([name, sha256]) => ({ name, digest: { sha256 } })),
        ],
      },
    },
  });
}

test("github immutable: verifies annotated tag ref (not peeled commit), caches per repo+tag, and skips unchanged pins", async () => {
  const tagObjSha = "1".repeat(40);
  release({ immutable: true, published_at: "2026-12-29T00:00:00Z" });
  routes[`${API}/git/ref/tags/v1.2.3`] = { object: { type: "tag", sha: tagObjSha } };
  routes[`${API}/git/tags/${tagObjSha}`] = { object: { type: "commit", sha: COMMIT } };
  routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";

  ghIo.gh = async (args) => {
    ghCalls.push(args);
    return attestationJson("o/r", "v1.2.3", tagObjSha, {
      "tool-1.2.3-x64.tar.gz": hex("a"),
      "tool-1.2.3-arm64.tar.gz": hex("b"),
    });
  };

  // First build (new pin): verifies via gh and matches annotated tag object SHA.
  const pin = await buildGithubPin("tool", "o/r", "v1.2.3", wanted);
  assert.equal(ghCalls.length, 1);
  assert.deepEqual(ghCalls[0], ["release", "verify", "v1.2.3", "--repo", "o/r", "--format", "json"]);

  // Second build in the same run (e.g. sibling package sharing the same tag): cached.
  await buildGithubPin("tool-cli", "o/r", "v1.2.3", wanted);
  assert.equal(ghCalls.length, 1);

  // Unchanged pin on a fresh run: skips gh release verify completely.
  clearVerified();
  ghCalls = [];
  await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { previous: pin });
  assert.equal(ghCalls.length, 0);

  // With licenses: [] (no commit recorded on previous): never skips.
  await buildGithubPin("tool", "o/r", "v1.2.3", wanted, { licenses: [], previous: { ...pin, licenses: {} } });
  assert.equal(ghCalls.length, 1);

  // Mutable release never calls gh.
  clearVerified();
  clearFetched();
  ghCalls = [];
  release({ immutable: false });
  lightweightTag();
  await buildGithubPin("tool", "o/r", "v1.2.3", wanted);
  assert.equal(ghCalls.length, 0);
});

test("github immutable: rejects mismatched tag ref, asset digest, missing asset, or bad predicate", async () => {
  release({ immutable: true });
  lightweightTag();
  routes[`https://raw.githubusercontent.com/o/r/${COMMIT}/LICENSE`] = "MIT";

  // Tag ref mismatch.
  ghIo.gh = async () => attestationJson("o/r", "v1.2.3", "e".repeat(40), {
    "tool-1.2.3-x64.tar.gz": hex("a"),
    "tool-1.2.3-arm64.tar.gz": hex("b"),
  });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /attestation tag ref .* does not match/);

  // Asset digest mismatch.
  clearVerified();
  ghIo.gh = async () => attestationJson("o/r", "v1.2.3", COMMIT, {
    "tool-1.2.3-x64.tar.gz": hex("f"),
    "tool-1.2.3-arm64.tar.gz": hex("b"),
  });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /attestation says .* GitHub's digest says/);

  // Missing asset in attestation.
  clearVerified();
  ghIo.gh = async () => attestationJson("o/r", "v1.2.3", COMMIT, {
    "tool-1.2.3-x64.tar.gz": hex("a"),
  });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /omits asset for tool-1\.2\.3-arm64/);

  // Wrong repository in predicate.
  clearVerified();
  ghIo.gh = async () => attestationJson("other/r", "v1.2.3", COMMIT, {
    "tool-1.2.3-x64.tar.gz": hex("a"),
    "tool-1.2.3-arm64.tar.gz": hex("b"),
  });
  await assert.rejects(buildGithubPin("tool", "o/r", "v1.2.3", wanted), /attestation is for other\/r/);
});

test("github immutable: classifies transient vs permanent gh errors and retries no-attestation", async () => {
  // Timeout / killed -> retried 3 times, then transient.
  let calls = 0;
  ghIo.gh = async () => {
    calls++;
    throw Object.assign(new Error("timeout"), { killed: true, signal: "SIGKILL" });
  };
  const timeoutErr: any = await verifyRelease("o/r", "v1.2.3").catch((e) => e);
  assert.equal(calls, 3);
  assert.equal(timeoutErr.transient, true);

  // Network and Go net/http timeout errors -> retried 3 times, then transient.
  for (const stderr of [
    'Get "https://tuf-repo-cdn.sigstore.dev/4.root.json": dial tcp: no such host',
    'Get "https://api.github.com/...": context deadline exceeded (Client.Timeout exceeded while awaiting headers)',
    'Get "https://api.github.com/...": net/http: timeout awaiting response headers',
  ]) {
    clearVerified();
    calls = 0;
    ghIo.gh = async () => {
      calls++;
      throw Object.assign(new Error("net"), { stderr });
    };
    const netErr: any = await verifyRelease("o/r", "v1.2.3").catch((e) => e);
    assert.equal(calls, 3, stderr);
    assert.equal(netErr.transient, true, stderr);
  }

  // ENOENT / exit 4 / HTTP 401 -> permanent, no retry.
  for (const errObj of [
    Object.assign(new Error("spawn gh ENOENT"), { code: "ENOENT" }),
    Object.assign(new Error("auth"), { code: 4, stderr: "To get started with GitHub CLI..." }),
    Object.assign(new Error("401"), { stderr: "HTTP 401: Bad credentials" }),
  ]) {
    clearVerified();
    calls = 0;
    ghIo.gh = async () => { calls++; throw errObj; };
    const perm: any = await verifyRelease("o/r", "v1.2.3").catch((e) => e);
    assert.equal(calls, 1);
    assert.equal(perm.transient, undefined);
  }

  // "no attestations for tag" and "no attestations found for release" retry 3
  // times; transient if published < 1 h ago, permanent otherwise.
  const now = Date.parse("2026-12-30T12:00:00Z");
  for (const stderr of [
    "no attestations for tag v1.2.3 (sha1:abc)",
    "no attestations found for release v1.2.3",
  ]) {
    clearVerified();
    calls = 0;
    ghIo.gh = async () => {
      calls++;
      throw Object.assign(new Error("no att"), { stderr });
    };
    const recentErr: any = await verifyRelease("o/r", "v1.2.3", "2026-12-30T11:30:00Z", now).catch((e) => e);
    assert.equal(calls, 3, stderr);
    assert.equal(recentErr.transient, true, stderr);

    clearVerified();
    calls = 0;
    const oldErr: any = await verifyRelease("o/r", "v1.2.3", "2026-12-30T10:00:00Z", now).catch((e) => e);
    assert.equal(calls, 3, stderr);
    assert.equal(oldErr.transient, undefined, stderr);
  }
});
