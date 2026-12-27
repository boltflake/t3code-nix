// asar-patch.ts (and scripts/lib/asar.ts): our reason for the desktop app's
// updates being off, on small archives laid out as Electron's are.
// Run: node --test tests/*.test.ts
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Script } from "node:vm";
import { Asar } from "../scripts/lib/asar.ts";

const script = join(import.meta.dirname, "../scripts/asar-patch.ts");
const sha256 = (b: Buffer) => createHash("sha256").update(b).digest("hex");
const OLD = "Automatic updates are disabled by the T3CODE_DISABLE_AUTO_UPDATE setting.";
const NEW = "Nix manages this install. Please rebuild your system to update T3 Code.";
/** A string as a JavaScript literal for the fixtures' code, with the
 * characters that could end a script or a line escaped. */
const lit = (s: string) => JSON.stringify(s).replace(/[<>/\u2028\u2029]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`);
const BLOCK = 64;
const MAIN = "apps/desktop/dist-electron/main.cjs";
const OTHER = "apps/server/dist/client/assets/other-Ghi789.js";
const tmp = mkdtempSync(join(tmpdir(), "asar-patch-"));
after(() => rmSync(tmp, { recursive: true, force: true }));

type Integrity = { algorithm: string; hash: string; blockSize: number; blocks: string[] };
type Node = { files?: Record<string, Node>; size?: number; offset?: string; integrity?: Integrity; unpacked?: boolean };

/** As electron/asar 3.2.4 hashes: a last block always, empty when the size
 * is a whole number of blocks. */
function integrity(b: Buffer, block = BLOCK, lastEmpty = true): Integrity {
  const blocks = [];
  for (let i = 0; lastEmpty ? i <= b.length : i < b.length; i += block) blocks.push(sha256(b.subarray(i, i + block)));
  return { algorithm: "SHA256", hash: sha256(b), blockSize: block, blocks };
}

/** An archive of `files` (path -> text), in that order, as Chromium pickles
 * it, plus one unpacked add-on; `edit` changes the header before it's
 * written. */
function archive(files: Record<string, string>, edit = (_: Node) => {}, block = BLOCK): string {
  const header: Node = { files: {} };
  const data: Buffer[] = [];
  let offset = 0;
  const put = (path: string, entry: Node) => {
    const parts = path.split("/");
    let at = header;
    for (const p of parts.slice(0, -1)) at = at.files![p] ??= { files: {} };
    at.files![parts.at(-1)!] = entry;
  };
  for (const [path, text] of Object.entries(files)) {
    const b = Buffer.from(text);
    put(path, { size: b.length, offset: String(offset), integrity: integrity(b, block) });
    data.push(b);
    offset += b.length;
  }
  put("node_modules/addon/addon.node", { size: 12, unpacked: true, integrity: integrity(Buffer.alloc(12), block) });
  edit(header);
  const json = Buffer.from(JSON.stringify(header));
  const padded = Buffer.alloc(Math.ceil(json.length / 4) * 4);
  json.copy(padded);
  const head = Buffer.alloc(16);
  head.writeUInt32LE(4, 0);
  head.writeUInt32LE(8 + padded.length, 4);
  head.writeUInt32LE(4 + padded.length, 8);
  head.writeUInt32LE(json.length, 12);
  const path = join(mkdtempSync(join(tmp, "a-")), "app.asar");
  writeFileSync(path, Buffer.concat([head, padded, ...data]));
  return path;
}

const run = (path: string, from = OLD, to = NEW) =>
  spawnSync(process.execPath, [script, path, from, to], { encoding: "utf8" });

/** Every packed file's contents, read back (and integrity-checked). */
function contents(path: string): Record<string, string> {
  const a = Asar.read(path);
  return Object.fromEntries(a.list().map((p) => [p, a.text(p)]));
}

/** Fails as `message` says, leaving the archive byte for byte. */
function refuses(path: string, message: RegExp, from = OLD, to = NEW) {
  const before = readFileSync(path);
  const r = run(path, from, to);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, message);
  assert.deepEqual(readFileSync(path), before);
}

const cjs = (sentence: string, pad = "") =>
  `"use strict";${pad}\nfunction reason(args) {\n  if (args.disabledByEnv) return ${JSON.stringify(sentence)};\n  return null;\n}\nmodule.exports = { reason };\n`;
const plain = (main: string, rest: Record<string, string> = {}) => ({ [MAIN]: main, [OTHER]: "other();\n", ...rest });

// The reason.

for (const [name, block] of [
  ["a file of several blocks", BLOCK],
  ["a file of one block, whose hash is its block's", 4096],
] as const) {
  test(`swaps the returned sentence and rewrites the file's hashes: ${name}`, () => {
    const main = cjs(OLD);
    const path = archive(plain(main), undefined, block);
    const before = readFileSync(path);
    const r = run(path);
    assert.equal(r.status, 0, r.stderr);
    const a = Asar.read(path);
    const body = a.text(MAIN);
    assert.equal(body, main.replace(JSON.stringify(OLD), JSON.stringify(NEW)));
    // Still valid CommonJS, and it returns the new sentence.
    const mod = { exports: {} as { reason: (a: object) => string } };
    new Script(`(function (module) {${body}\n})`).runInThisContext()(mod);
    assert.equal(mod.exports.reason({ disabledByEnv: true }), NEW);
    assert.deepEqual(a.entry(MAIN)!.integrity, integrity(Buffer.from(body), block));
    // The other file keeps its bytes where they were; the old data is kept.
    assert.equal(a.entry(OTHER)!.offset, new Asar(before).entry(OTHER)!.offset);
    assert.equal(a.text(OTHER), "other();\n");
    const oldData = before.subarray(8 + before.readUInt32LE(4));
    const now = readFileSync(path);
    assert.deepEqual(now.subarray(8 + now.readUInt32LE(4), 8 + now.readUInt32LE(4) + oldData.length), oldData);
  });
}

test("refuses when the sentence isn't returned as a string exactly once", () => {
  const once = /expected the text exactly once/;
  refuses(archive(plain("return 'no such sentence';\n")), once);
  refuses(archive(plain(`a = ${lit(OLD)}; b = ${lit(OLD)};\n`)), once);
  refuses(archive(plain(`return \`${OLD}\`;\n`)), once);
  refuses(archive(plain(`// it said ${lit(OLD)}\nreturn "something else";\n`)), once);
  refuses(archive(plain(`const message = ${lit(OLD)};\n`)), once);
  // Returned with more after it: the start of a longer reason.
  refuses(archive(plain(`function f(s) { return ${lit(OLD)} + s; }\n`)), once);
  refuses(archive(plain(`function f(s) { return ${lit(OLD)}, s; }\n`)), once);
  // A line end might not end it.
  refuses(archive(plain(`function f(s) { return ${lit(OLD)}\n  + s; }\n`)), once);
  // In the file, and in another file too.
  refuses(archive(plain(cjs(OLD), { [OTHER]: `// ${OLD}\n` })), once);
});

test("takes a statement ending in a brace, and a sentence with escapes", () => {
  const brace = archive(plain(`function f() { return ${lit(OLD)}}\n`));
  assert.equal(run(brace).status, 0);
  assert.match(contents(brace)[MAIN], new RegExp(`return ${lit(NEW)}}`));
  const old = 'A "quoted" switch\\';
  const escaped = archive(plain(`function f() { return ${lit(old)}; }\n`));
  assert.equal(run(escaped, old, "Short.").status, 0);
  assert.match(contents(escaped)[MAIN], /return "Short\.";/);
});

test("takes a file of a whole number of blocks, with or without a last empty block, and keeps that convention", () => {
  // Blocks of 2 bytes: main.cjs is a whole number of them before the swap
  // and after it (the sentences differ by 2), so the two conventions differ
  // by one block on both sides.
  const block = 2;
  const main = cjs(OLD) + (cjs(OLD).length % 2 ? " " : "");
  assert.equal((main.length - OLD.length + NEW.length) % block, 0);
  for (const lastEmpty of [true, false]) {
    const path = archive(
      plain(main),
      (h) => {
        const i = h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].integrity!;
        if (!lastEmpty) i.blocks.pop();
      },
      block,
    );
    const r = run(path);
    assert.equal(r.status, 0, r.stderr);
    const now = Buffer.from(contents(path)[MAIN]);
    assert.deepEqual(Asar.read(path).entry(MAIN)!.integrity, integrity(now, block, lastEmpty));
  }
});

test("refuses an empty old reason, or the wrong number of arguments, leaving the archive", () => {
  const path = archive(plain(cjs(OLD)));
  const before = readFileSync(path);
  for (const args of [
    [path, "", NEW],
    [path, OLD],
    [path, OLD, NEW, "extra"],
  ]) {
    const r = spawnSync(process.execPath, [script, ...args], { encoding: "utf8" });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /usage: asar-patch.ts/);
  }
  assert.deepEqual(readFileSync(path), before);
});

test("refuses a missing or unpacked main.cjs", () => {
  refuses(archive({ [OTHER]: "x" }), /main.cjs isn't a file packed in the archive/);
  refuses(archive(plain(cjs(OLD)), (h) => Object.assign(h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"], { unpacked: true })), /isn't a file packed/);
  refuses(archive(plain(cjs(OLD)), (h) => (h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].size! += 10)), /isn't a file packed/);
  // A negative size, which Buffer.subarray would count from the end.
  refuses(archive(plain(cjs(OLD)), (h) => (h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].size = -1)), /isn't a file packed/);
});

test("refuses hashes that don't match the file", () => {
  const stale = /integrity in the header doesn't match/;
  const pad = "/*" + "a".repeat(100) + "*/";
  const main = (h: Node) => h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].integrity!;
  const path = archive(plain(cjs(OLD, pad)));
  const changed = readFileSync(path);
  changed[changed.length - 12] ^= 1; // a byte of main.cjs, not of the sentence
  writeFileSync(path, changed);
  refuses(path, stale);
  refuses(archive(plain(cjs(OLD, pad)), (h) => (main(h).blocks[1] = "0".repeat(64))), stale);
  refuses(archive(plain(cjs(OLD, pad)), (h) => main(h).blocks.pop()), stale);
  refuses(archive(plain(cjs(OLD, pad)), (h) => (main(h).blocks = [])), stale);
  refuses(archive(plain(cjs(OLD)), (h) => (main(h).blockSize = 0)), stale);
  refuses(archive(plain(cjs(OLD)), (h) => (main(h).algorithm = "SHA1")), stale);
});

test("refuses what isn't an asar archive, or a header it couldn't write back", () => {
  const path = join(mkdtempSync(join(tmp, "a-")), "app.asar");
  writeFileSync(path, "not an archive at all");
  refuses(path, /not an asar archive/);
  const spaced = archive(plain(cjs(OLD)));
  const asar = readFileSync(spaced);
  const length = asar.readUInt32LE(12);
  const json = Buffer.from(asar.subarray(16, 16 + length).toString().replace(":", ": "));
  assert.ok(16 + json.length <= 8 + asar.readUInt32LE(4), "the fixture's padding fits a byte");
  json.copy(asar, 16);
  asar.writeUInt32LE(json.length, 12);
  writeFileSync(spaced, asar);
  refuses(spaced, /isn't in JSON.stringify's form/);
  const sizes = archive(plain(cjs(OLD)));
  const b = readFileSync(sizes);
  b.writeUInt32LE(b.readUInt32LE(8) + 4, 8);
  writeFileSync(sizes, b);
  refuses(sizes, /header sizes don't add up/);
});

test("a changed file without integrity gets none", () => {
  const path = archive(plain(cjs(OLD)), (h) => {
    delete h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].integrity;
  });
  assert.equal(run(path).status, 0);
  const a = Asar.read(path);
  assert.equal(a.entry(MAIN)!.integrity, undefined);
});
