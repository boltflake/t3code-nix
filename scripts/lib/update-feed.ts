// Strict parser for electron-builder Linux update feeds (`latest-linux.yml`,
// `latest-linux-arm64.yml`, `nightly-linux.yml`, `nightly-linux-arm64.yml`).
// Node's standard library only: accepts the small YAML subset electron-builder
// writes and fails loudly on anything unexpected.
import { fail } from "./util.ts";

export interface UpdateFeed {
  version: string;
  files: Record<string, string>[];
}

export interface FeedEntry {
  sha512: string;
  size: number;
}

const KEY = /^[A-Za-z0-9_-]+$/;
const BLOCK_OR_FLOW = /^[\[\]{}|>&*!%@`?#]|^[-:](?:\s|$)/;
const SHA512_B64 = /^[A-Za-z0-9+/]{86}==$/;

function parseScalar(raw: string, where: string): string {
  const s = raw.trim();
  if (!s) fail(`${where}: empty value`);
  if (s.startsWith("'")) {
    if (s.length < 2 || !s.endsWith("'")) fail(`${where}: unterminated single-quoted value`);
    const inner = s.slice(1, -1);
    if (/(^|[^'])'(?!')/.test(inner.replaceAll("''", ""))) fail(`${where}: unescaped single quote`);
    return inner.replaceAll("''", "'");
  }
  if (s.startsWith('"')) {
    if (s.length < 2 || !s.endsWith('"')) fail(`${where}: unterminated double-quoted value`);
    const inner = s.slice(1, -1);
    if (inner.includes("\\") || inner.includes('"')) fail(`${where}: unsupported escape or quote in double-quoted value`);
    return inner;
  }
  if (BLOCK_OR_FLOW.test(s)) fail(`${where}: unsupported YAML value ${JSON.stringify(s)}`);
  if (/\s#/.test(s) || /:\s/.test(s)) fail(`${where}: unsupported YAML syntax in plain value ${JSON.stringify(s)}`);
  return s;
}

/** Parse an electron-builder update feed (`key: value` scalars and a `files:`
 * sequence of flat objects). Rejects tabs, CR, duplicate keys, flow/block
 * indicators, and unknown indentation. */
export function parseUpdateFeed(text: string, label = "update feed"): UpdateFeed {
  if (text.includes("\r") || text.includes("\t")) fail(`${label}: unsupported CR or tab character`);
  const top: Record<string, string> = {};
  const files: Record<string, string>[] = [];
  let seenFiles = false;
  let inFiles = false;

  for (const [idx, line] of text.split("\n").entries()) {
    const where = `${label}:${idx + 1}`;
    if (line === "") continue;
    if (/^[ ]+$/.test(line)) fail(`${where}: whitespace-only line`);

    if (/^files:[ ]*$/.test(line)) {
      if (seenFiles || Object.hasOwn(top, "files")) fail(`${where}: duplicate key "files"`);
      seenFiles = true;
      inFiles = true;
      continue;
    }

    if (inFiles && line.startsWith(" ")) {
      const start = /^  - ([A-Za-z0-9_-]+):[ ]+(.+)$/.exec(line);
      if (start) {
        files.push({ [start[1]]: parseScalar(start[2], where) });
        continue;
      }
      const cont = /^    ([A-Za-z0-9_-]+):[ ]+(.+)$/.exec(line);
      if (cont && files.length > 0) {
        const cur = files[files.length - 1];
        if (Object.hasOwn(cur, cont[1])) fail(`${where}: duplicate key ${JSON.stringify(cont[1])} in files entry`);
        cur[cont[1]] = parseScalar(cont[2], where);
        continue;
      }
      fail(`${where}: unexpected line in files list`);
    }

    inFiles = false;
    const kv = /^([A-Za-z0-9_-]+):[ ]+(.+)$/.exec(line);
    if (!kv || !KEY.test(kv[1])) fail(`${where}: unexpected line`);
    if (kv[1] === "files" || Object.hasOwn(top, kv[1])) fail(`${where}: duplicate key ${JSON.stringify(kv[1])}`);
    top[kv[1]] = parseScalar(kv[2], where);
  }

  if (!Object.hasOwn(top, "version")) fail(`${label}: missing version`);
  if (!seenFiles) fail(`${label}: missing files list`);
  return { version: top.version, files };
}

/** Extract the unique entry for `assetName` from an electron-builder update
 * feed and validate its version, size, and canonical base64 SHA-512. */
export function feedEntryFor(text: string, expectedVersion: string, assetName: string, label = "update feed"): FeedEntry {
  const feed = parseUpdateFeed(text, label);
  if (feed.version !== expectedVersion) {
    fail(`${label}: feed is for version ${feed.version}, not ${expectedVersion}`);
  }
  const matches = feed.files.filter((f) => f.url === assetName);
  if (matches.length !== 1) {
    fail(`${label}: has ${matches.length ? "duplicate" : "no"} entries for ${assetName}`);
  }
  const entry = matches[0];
  const rawSha = entry.sha512 ?? "";
  if (!SHA512_B64.test(rawSha)) {
    fail(`${label}: invalid sha512 for ${assetName}`);
  }
  const decoded = Buffer.from(rawSha, "base64");
  if (decoded.length !== 64 || decoded.toString("base64") !== rawSha) {
    fail(`${label}: non-canonical sha512 for ${assetName}`);
  }
  const rawSize = entry.size ?? "";
  if (!/^[1-9][0-9]*$/.test(rawSize)) {
    fail(`${label}: invalid size for ${assetName}`);
  }
  const size = Number(rawSize);
  if (!Number.isSafeInteger(size)) {
    fail(`${label}: size out of range for ${assetName}`);
  }
  return { sha512: `sha512-${rawSha}`, size };
}
