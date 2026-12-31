// Pins for GitHub releases, from GitHub's own metadata: each asset's `digest`
// (computed by GitHub on upload), checked against any checksum file or update
// feed the release publishes, and cryptographically verified via `gh release
// verify` when the release is immutable. Nothing large is downloaded.
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { versionOfTag } from "../../shared/sources.ts";
import { feedEntryFor } from "./update-feed.ts";
import { allInOrder, checksumsFor, fail, Failed, getJson, getText, getBytes, RETRIES, sri, sha256Hex, SYSTEMS, timing, type Pin, type Asset } from "./util.ts";

const SAFE = /^[A-Za-z0-9._+-]+$/;
const execFileAsync = promisify(execFile);
const GH_VERIFY_TIMEOUT_MS = 60_000;
const FEED_MAX_BYTES = 64 * 1024;
const ATTESTATION_GRACE_MS = 60 * 60 * 1000;

/** Subprocess indirection; tests replace this to stay offline. */
export const io = {
  async gh(args: string[], timeoutMs = GH_VERIFY_TIMEOUT_MS): Promise<string> {
    const { stdout } = await execFileAsync("gh", args, {
      encoding: "utf8",
      timeout: timeoutMs,
      killSignal: "SIGKILL",
      maxBuffer: 16 * 1024 * 1024,
    });
    return stdout;
  },
};

export interface VerifiedRelease {
  /** Unpeeled tag object SHA-1 from the attestation's purl subject. */
  ref: string;
  /** Attested asset name -> lowercase hex SHA-256. */
  assets: Map<string, string>;
}

const verified = new Map<string, Promise<VerifiedRelease>>();

/** Forget cached release attestations (tests). */
export function clearVerified(): void {
  verified.clear();
}

function isTransientGhError(err: any): boolean {
  if (err?.killed || err?.signal) return true;
  if (err?.code === "ENOENT" || err?.code === 4) return false;
  const stderr = String(err?.stderr ?? err?.message ?? "");
  if (/\bHTTP 401\b/i.test(stderr) || /release not found/i.test(stderr)) return false;
  return /dial tcp|no such host|i\/o timeout|context deadline exceeded|timeout awaiting response headers|connection refused|connection reset|TLS handshake timeout|temporary failure in name resolution|\bEOF\b|\bHTTP (?:429|5\d\d)\b|\bHTTP 403\b[^\n]*rate limit|rate limit exceeded/i.test(stderr);
}

function parseVerifiedRelease(stdout: string, repo: string, tag: string): VerifiedRelease {
  let doc: any;
  try {
    doc = JSON.parse(stdout);
  } catch (e: any) {
    fail(`${repo} ${tag}: gh release verify returned invalid JSON (${e?.message ?? e})`);
  }
  const stmt = doc?.verificationResult?.statement;
  const pred = stmt?.predicate;
  if (pred?.repository !== repo || pred?.tag !== tag) {
    fail(`${repo} ${tag}: attestation is for ${pred?.repository ?? "unknown"} ${pred?.tag ?? "unknown"}`);
  }
  if (!Array.isArray(stmt?.subject)) {
    fail(`${repo} ${tag}: attestation has no subjects`);
  }
  const wantUri = `pkg:github/${repo}@${tag}`;
  const uriSubjects = stmt.subject.filter((s: any) => typeof s?.uri === "string");
  if (uriSubjects.length !== 1 || uriSubjects[0].uri !== wantUri) {
    fail(`${repo} ${tag}: attestation URI subject does not match ${wantUri}`);
  }
  const ref: string = uriSubjects[0]?.digest?.sha1 ?? "";
  if (!/^[0-9a-f]{40}$/.test(ref)) {
    fail(`${repo} ${tag}: attestation has invalid tag sha1 ${JSON.stringify(ref)}`);
  }
  const assets = new Map<string, string>();
  for (const s of stmt.subject) {
    if (typeof s?.name !== "string") continue;
    const sha: string = s?.digest?.sha256 ?? "";
    if (!/^[0-9a-f]{64}$/.test(sha)) {
      fail(`${repo} ${tag}: attestation has invalid sha256 for ${s.name}`);
    }
    const prev = assets.get(s.name);
    if (prev !== undefined && prev !== sha) {
      fail(`${repo} ${tag}: attestation has conflicting sha256 entries for ${s.name}`);
    }
    assets.set(s.name, sha);
  }
  return { ref, assets };
}

/** Cryptographically verify an immutable GitHub release via `gh release verify`
 * (cached per repo+tag for the run; failed attempts are not cached). */
export function verifyRelease(repo: string, tag: string, publishedAt: string | null = null, now = Date.now()): Promise<VerifiedRelease> {
  const key = `${repo}\0${tag}`;
  let p = verified.get(key);
  if (!p) {
    p = (async () => {
      for (let attempt = 1; ; attempt++) {
        try {
          const out = await io.gh(["release", "verify", tag, "--repo", repo, "--format", "json"], GH_VERIFY_TIMEOUT_MS);
          return parseVerifiedRelease(out, repo, tag);
        } catch (e: any) {
          if (e instanceof Failed) throw e;
          const detail = String(e?.stderr || e?.message || e).trim();
          const noAtt = /no attestations (?:for tag|found for release)\b/i.test(detail);
          const transient = isTransientGhError(e);
          if ((noAtt || transient) && attempt < RETRIES) {
            await timing.sleep(timing.backoffMs * 2 ** (attempt - 1));
            continue;
          }
          const recent = noAtt && publishedAt !== null && Number.isFinite(Date.parse(publishedAt))
            && now - Date.parse(publishedAt) < ATTESTATION_GRACE_MS;
          fail(`${repo} ${tag}: gh release verify failed: ${detail}`, undefined, (transient || recent) || undefined);
        }
      }
    })();
    p.catch(() => verified.delete(key));
    verified.set(key, p);
  }
  return p;
}

export interface GithubPinOptions {
  /** Repository files to pin as the package's license notices (default LICENSE). */
  licenses?: string[];
  /** Allow a prerelease (t3code's nightly channel); otherwise it's refused. */
  prerelease?: boolean;
  /** Accept a SHA256SUMS that doesn't list the asset (t3code's covers only its
   * CLI archives). An entry that is there must still agree. */
  partialSums?: boolean;
  /** Per-system electron-builder update feed assets on the release
   * (e.g. latest-linux.yml / latest-linux-arm64.yml), cross-checked for
   * version, size, and SHA-512. */
  feeds?: Record<string, string>;
  /** The current pin: if the tag still points at the same commit, its license
   * hashes are reused instead of downloading the files again, and an unchanged
   * immutable release skips re-running `gh release verify`. */
  previous?: Pin | null;
  /** The release, if the caller already has it (from /releases/latest or
   * /releases). */
  release?: any;
}

interface GhAsset {
  id: number;
  name: string;
  size?: number;
  digest?: string | null;
  browser_download_url: string;
}

/** Every SHA-256 the release publishes for `asset`, from SHA256SUMS and
 * `<asset>.sha256`. A checksum file that exists but has no (or conflicting)
 * entries for the asset is an error, never a silent fallback. */
export async function publishedChecksums(
  byName: Map<string, GhAsset>,
  asset: string,
  partialSums = false,
  fetchText: (url: string) => Promise<string> = getText,
): Promise<{ source: string; hex: string }[]> {
  const found: { source: string; hex: string }[] = [];
  for (const file of ["SHA256SUMS", `${asset}.sha256`]) {
    const a = byName.get(file);
    if (!a) continue;
    // Only a .sha256 sidecar may give a bare hash.
    const matches = checksumsFor(await fetchText(a.browser_download_url), asset, file !== "SHA256SUMS");
    if (matches.length === 0 && partialSums && file === "SHA256SUMS") continue;
    if (new Set(matches).size !== 1) {
      fail(`${file} is published but has ${matches.length ? "conflicting" : "no"} entries for ${asset}`);
    }
    found.push({ source: file, hex: matches[0] });
  }
  return found;
}

function parseSha256Digest(digest: string | null | undefined, what: string): string {
  const [algo, hex] = (digest ?? "").split(":");
  if (algo !== "sha256" || !/^[0-9a-f]{64}$/.test(hex ?? "")) fail(`${what} has no sha256 digest`);
  return hex;
}

function unchangedImmutable(
  previous: Pin | null | undefined,
  tag: string,
  assets: Record<string, Asset>,
  commit: string,
  repo: string,
  licensePaths: string[],
): boolean {
  if (!previous || previous.tag !== tag) return false;
  // Without license files the pin doesn't record the tag's commit, so we can't
  // tell whether the tag moved without verifying.
  if (licensePaths.length === 0) return false;
  const prevKeys = Object.keys(previous.assets).sort();
  const nextKeys = Object.keys(assets).sort();
  if (prevKeys.join() !== nextKeys.join()) return false;
  for (const sys of nextKeys) {
    const prev = previous.assets[sys];
    const next = assets[sys];
    if (!prev || !prev.digest || prev.digest !== next.digest || prev.url !== next.url) return false;
    if (prev.publishedSha512 !== next.publishedSha512) return false;
  }
  for (const path of licensePaths) {
    if (previous.licenses?.[path]?.url !== `https://raw.githubusercontent.com/${repo}/${commit}/${path}`) return false;
  }
  return true;
}

export async function buildGithubPin(
  name: string,
  repo: string,
  tag: string,
  wanted: Record<string, string>,
  opts: GithubPinOptions = {},
): Promise<Pin> {
  if (!SAFE.test(name)) fail(`bad package name ${JSON.stringify(name)}`);
  if (!/^[A-Za-z0-9-]+\/[A-Za-z0-9._-]+$/.test(repo)) fail(`bad repository ${JSON.stringify(repo)}`);
  if (!SAFE.test(tag)) fail(`bad tag ${JSON.stringify(tag)}`);
  for (const system of Object.keys(wanted)) {
    if (!(SYSTEMS as readonly string[]).includes(system)) fail(`unknown system ${JSON.stringify(system)}`);
  }
  if (opts.feeds) {
    for (const [system, feed] of Object.entries(opts.feeds)) {
      if (!Object.hasOwn(wanted, system)) fail(`feed for unknown system ${JSON.stringify(system)}`);
      if (!SAFE.test(feed)) fail(`bad feed asset name ${JSON.stringify(feed)}`);
    }
  }
  // Every input is checked before the first request.
  const paths = opts.licenses ?? ["LICENSE"];
  for (const path of paths) {
    if (!path.split("/").every((part) => SAFE.test(part) && part !== "." && part !== "..")) fail(`bad license path ${JSON.stringify(path)}`);
  }
  const files = paths.map((p) => p.split("/").pop());
  if (new Set(files).size !== files.length) fail("license files must have different file names; they're installed side by side");

  const version = versionOfTag(tag);
  // The release (and each system's checksum/feed files) and the tag's commit are
  // independent lookups, done together; a problem with the release is still
  // the one reported first.
  const fromRelease = async () => {
    const release = opts.release ?? await getJson(`https://api.github.com/repos/${repo}/releases/tags/${tag}`);
    if (release?.tag_name !== tag) fail(`${repo}: release for ${tag} has tag ${release?.tag_name}`);
    if (release?.draft) fail(`${repo} ${tag} is a draft`);
    if (Boolean(release?.prerelease) !== Boolean(opts.prerelease)) {
      fail(`${repo} ${tag} is ${opts.prerelease ? "not " : ""}a prerelease`);
    }
    const byName = new Map<string, GhAsset>((release.assets as GhAsset[]).map((a) => [a.name, a]));
    const systems = Object.entries(wanted);
    const attestedFiles = new Map<string, string>();
    const found = await allInOrder(systems.map(async ([system, template]) => {
      const assetName = template.replaceAll("{version}", version);
      if (!SAFE.test(assetName)) fail(`bad asset name ${JSON.stringify(assetName)}`);
      const a = byName.get(assetName) ?? fail(`${repo} ${tag}: no asset ${assetName}`);
      const hex = parseSha256Digest(a.digest, `${repo} ${tag}: ${assetName}`);
      for (const { source, hex: published } of await publishedChecksums(byName, assetName, opts.partialSums)) {
        if (published !== hex) fail(`${assetName}: ${source} says ${published}, GitHub's digest says ${hex}`);
      }
      const url = `https://github.com/${repo}/releases/download/${tag}/${assetName}`;
      if (a.browser_download_url !== url) fail(`unexpected download URL ${a.browser_download_url}`);
      attestedFiles.set(assetName, hex);

      let publishedSha512: string | undefined;
      const feedName = opts.feeds?.[system];
      if (feedName) {
        const feedAsset = byName.get(feedName) ?? fail(`${repo} ${tag}: no asset ${feedName}`);
        const feedUrl = `https://github.com/${repo}/releases/download/${tag}/${feedName}`;
        if (feedAsset.browser_download_url !== feedUrl) fail(`unexpected download URL ${feedAsset.browser_download_url}`);
        if (typeof feedAsset.size === "number" && feedAsset.size > FEED_MAX_BYTES) {
          fail(`${repo} ${tag}: ${feedName} is ${feedAsset.size} bytes (limit ${FEED_MAX_BYTES})`);
        }
        const feedHex = parseSha256Digest(feedAsset.digest, `${repo} ${tag}: ${feedName}`);
        const feedBytes = await getBytes(feedUrl);
        if (feedBytes.length > FEED_MAX_BYTES) {
          fail(`${repo} ${tag}: ${feedName} is ${feedBytes.length} bytes (limit ${FEED_MAX_BYTES})`);
        }
        const gotFeedHex = sha256Hex(feedBytes);
        if (gotFeedHex !== feedHex) {
          fail(`${feedName}: downloaded bytes hash to ${gotFeedHex}, GitHub's digest says ${feedHex}`);
        }
        const entry = feedEntryFor(feedBytes.toString("utf8"), version, assetName, feedName);
        if (typeof a.size !== "number" || !Number.isSafeInteger(a.size) || a.size !== entry.size) {
          fail(`${assetName}: ${feedName} says size ${entry.size}, GitHub says ${a.size}`);
        }
        // Guard against a same-version feed edit changing publishedSha512 while
        // the asset bytes (digest) stayed the same: candidate() treats
        // same-bytes changes as "details only" (never held), so a contradictory
        // sha512 would bypass holds and fail the Nix build.
        const prevAsset = opts.previous?.assets?.[system];
        if (opts.previous?.version === version && prevAsset?.digest === a.digest
          && prevAsset?.publishedSha512 && prevAsset.publishedSha512 !== entry.sha512) {
          fail(`${assetName}: ${feedName} changed sha512 for the same ${a.digest}`);
        }
        publishedSha512 = entry.sha512;
        attestedFiles.set(feedName, feedHex);
      }

      return {
        url,
        hash: sri("sha256", hex),
        assetId: a.id,
        digest: a.digest!,
        ...(publishedSha512 ? { publishedSha512 } : {}),
      };
    }));
    const assets: Record<string, Asset> = {};
    for (const [i, [system]] of systems.entries()) assets[system] = found[i];
    return {
      assets,
      attestedFiles,
      immutable: release.immutable === true,
      publishedAt: typeof release.published_at === "string" ? release.published_at : null,
    };
  };

  // License files come from the commit the tag points at (a tag can be
  // moved; a commit can't), so they are reused only while it's unchanged.
  // Keep the unpeeled tag ref SHA too: GitHub's immutable release attestation
  // signs the tag object SHA for annotated tags, not the peeled commit.
  const tagCommit = async (): Promise<{ ref: string; commit: string }> => {
    const tagRef = await getJson(`https://api.github.com/repos/${repo}/git/ref/tags/${encodeURIComponent(tag)}`);
    let object = tagRef?.object ?? fail(`${repo}: no tag ${tag}`);
    const ref: string = typeof object?.sha === "string" ? object.sha : "";
    // An annotated tag can point at another tag; peel until a commit.
    for (let depth = 0; object?.type === "tag"; depth++) {
      if (depth >= 5) fail(`${repo} ${tag}: tag nested too deeply`);
      object = (await getJson(`https://api.github.com/repos/${repo}/git/tags/${object.sha}`))?.object;
    }
    const commit: string = object?.type === "commit" ? object.sha : "";
    if (!/^[0-9a-f]{40}$/.test(commit)) fail(`${repo} ${tag}: can't resolve the tag's commit`);
    return { ref, commit };
  };

  const [{ assets, attestedFiles, immutable, publishedAt }, { ref, commit }] = await allInOrder<any>([fromRelease(), tagCommit()]) as
    [{ assets: Record<string, Asset>; attestedFiles: Map<string, string>; immutable: boolean; publishedAt: string | null }, { ref: string; commit: string }];

  if (immutable && !unchangedImmutable(opts.previous, tag, assets, commit, repo, paths)) {
    if (!/^[0-9a-f]{40}$/.test(ref)) fail(`${repo} ${tag}: invalid tag ref ${JSON.stringify(ref)}`);
    const att = await verifyRelease(repo, tag, publishedAt);
    if (att.ref !== ref) {
      fail(`${repo} ${tag}: attestation tag ref ${att.ref} does not match Git ref ${ref}`);
    }
    for (const [fileName, hex] of attestedFiles) {
      const attHex = att.assets.get(fileName);
      if (attHex !== hex) {
        fail(`${repo} ${tag}: attestation ${attHex ? `says ${attHex}` : "omits asset"} for ${fileName}, GitHub's digest says ${hex}`);
      }
    }
  }

  const hashes = await allInOrder(paths.map(async (path) => {
    const url = `https://raw.githubusercontent.com/${repo}/${commit}/${path}`;
    const reuse = opts.previous?.licenses?.[path];
    return reuse?.url === url ? reuse : { url, hash: sri("sha256", sha256Hex(await getBytes(url))) };
  }));
  const licenses: Record<string, { url: string; hash: string }> = {};
  for (const [i, path] of paths.entries()) licenses[path] = hashes[i];
  return { name, version, tag, assets, licenses, ...(publishedAt ? { released: { at: publishedAt, kind: "published" as const } } : {}) };
}
