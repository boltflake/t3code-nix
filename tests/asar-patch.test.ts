// asar-patch.ts (and scripts/lib/asar.ts): our reason for the desktop app's
// updates being off, and the update notice, on small archives laid out as
// Electron's are, with the web UI and main.cjs lines cut from real releases
// (tests/fixtures/update-notice/: 0.1.10, 0.1.13 and nightlies).
// Run: node --test tests/*.test.ts
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Script } from "node:vm";
import { Asar } from "../scripts/lib/asar.ts";
import { escapeRegExp, patchSidebar, patchTooltip } from "../scripts/asar-patch.ts";

const script = join(import.meta.dirname, "../scripts/asar-patch.ts");
const shimPath = join(import.meta.dirname, "../pkgs/t3code/update-notice.cjs");
const fixtures = join(import.meta.dirname, "fixtures/update-notice");
const sha256 = (b: Buffer) => createHash("sha256").update(b).digest("hex");
const OLD = "Automatic updates are disabled by the T3CODE_DISABLE_AUTO_UPDATE setting.";
const NEW = "Nix manages this install. Please rebuild your system to update T3 Code.";
/** A string as a JavaScript literal for the fixtures' code, with the
 * characters that could end a script or a line escaped. */
const lit = (s: string) => JSON.stringify(s).replace(/[<>/\u2028\u2029]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`);
const BLOCK = 64;
const MAIN = "apps/desktop/dist-electron/main.cjs";
const BOOT = "apps/desktop/dist-electron/boot.cjs";
const SHIM = "apps/desktop/dist-electron/nix-update-notice.cjs";
const SIDEBAR = "apps/server/dist/client/assets/main-Abc123.js";
const LOGIC = "apps/server/dist/client/assets/desktopUpdate.logic-Def456.js";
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

const fixture = (version: string) => {
  const f = (n: string) => readFileSync(join(fixtures, version, n), "utf8");
  return { [MAIN]: f("main.cjs"), [BOOT]: f("boot.cjs"), [OTHER]: "export const other = 1;\n", [SIDEBAR]: f("sidebar.js"), [LOGIC]: f("logic.js") };
};

const run = (path: string, withShim = true, from = OLD, to = NEW) =>
  spawnSync(process.execPath, [script, path, from, to, `${path}.marker`, ...(withShim ? [shimPath] : [])], { encoding: "utf8" });
const marker = (path: string) => readFileSync(`${path}.marker`, "utf8");

/** Every packed file's contents, read back (and integrity-checked). */
function contents(path: string): Record<string, string> {
  const a = Asar.read(path);
  return Object.fromEntries(a.list().map((p) => [p, a.text(p)]));
}

/** Fails as `message` says, leaving the archive byte for byte. */
function refuses(path: string, message: RegExp, from = OLD, to = NEW) {
  const before = readFileSync(path);
  const r = run(path, false, from, to);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, message);
  assert.deepEqual(readFileSync(path), before);
}

const cjs = (sentence: string, pad = "") =>
  `"use strict";${pad}\nfunction reason(args) {\n  if (args.disabledByEnv) return ${JSON.stringify(sentence)};\n  return null;\n}\nmodule.exports = { reason };\n`;
const plain = (main: string, rest: Record<string, string> = {}) => ({ [MAIN]: main, [OTHER]: "other();\n", ...rest });

// The reason (always applied).

for (const [name, block] of [
  ["a file of several blocks", BLOCK],
  ["a file of one block, whose hash is its block's", 4096],
] as const) {
  test(`swaps the returned sentence and rewrites the file's hashes: ${name}`, () => {
    const main = cjs(OLD);
    const path = archive(plain(main), undefined, block);
    const before = readFileSync(path);
    const r = run(path, false);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(marker(path), "off: no shim given\n");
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
  assert.equal(run(brace, false).status, 0);
  assert.match(contents(brace)[MAIN], new RegExp(`return ${lit(NEW)}}`));
  const old = 'A "quoted" switch\\';
  const escaped = archive(plain(`function f() { return ${lit(old)}; }\n`));
  assert.equal(run(escaped, false, old, "Short.").status, 0);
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
    const r = run(path, false);
    assert.equal(r.status, 0, r.stderr);
    const now = Buffer.from(contents(path)[MAIN]);
    assert.deepEqual(Asar.read(path).entry(MAIN)!.integrity, integrity(now, block, lastEmpty));
  }
});

test("refuses an empty old reason, or too few arguments, leaving the archive", () => {
  const path = archive(plain(cjs(OLD)));
  const before = readFileSync(path);
  for (const args of [[path, "", NEW, `${path}.marker`], [path, OLD, NEW]]) {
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

test("a changed file without integrity gets none; an added one gets it", () => {
  const path = archive(fixture("0.1.13"), (h) => {
    delete h.files!.apps.files!.desktop.files!["dist-electron"].files!["main.cjs"].integrity;
  });
  assert.equal(run(path).status, 0);
  const a = Asar.read(path);
  assert.equal(a.entry(MAIN)!.integrity, undefined);
  assert.deepEqual(a.entry(SHIM)!.integrity, integrity(readFileSync(shimPath), 4 * 1024 * 1024));
});

// The update notice.

const memoizedNightly = "0.1.14-nightly.20261202.5597";
const dialogCheckNightly = "0.1.14-nightly.20261203.5651";
const idleGuardNightly = "0.1.16-nightly.20261212.6091";
const shadowedLocalNightly = "0.1.17-nightly.20261213.6145";
const canRetryNightly = "0.1.17-nightly.20261214.6235";
for (const version of ["0.1.13", "nightly", memoizedNightly, dialogCheckNightly, idleGuardNightly, shadowedLocalNightly, canRetryNightly]) {
  test(`${version}: the notice applies, every edit once, and only those files change`, () => {
    const files = fixture(version);
    const path = archive(files);
    const r = run(path);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(marker(path), "on\n");
    assert.equal(r.stderr, "");
    const now = contents(path);
    assert.equal(now[SHIM], readFileSync(shimPath, "utf8"));
    assert.equal(now[BOOT], files[BOOT].replace('require("./compileCache.cjs");', 'require("./nix-update-notice.cjs");\nrequire("./compileCache.cjs");'));
    assert.match(now[MAIN], /const handleCheckForUpdatesMenuClick = gen\(function\* \(\) \{\n\tif \(globalThis\.__t3codeNixUpdateNotice\?\.menu\(\)\) return;\n/);
    assert.match(now[MAIN], /\tconst policy = yield\* DesktopUpdatePolicy;\n\tglobalThis\.__t3codeNixUpdateNotice\?\.policy\(policy\);\n/);
    assert.ok(now[MAIN].includes(`return ${lit(NEW)};`));
    assert.equal(now[OTHER], files[OTHER]);
    assert.deepEqual(Object.keys(now).sort(), [...Object.keys(files), SHIM].sort());
    // The unpacked add-on's entry is as it was.
    assert.deepEqual(Asar.read(path).entry("node_modules/addon/addon.node"), { size: 12, unpacked: true, integrity: integrity(Buffer.alloc(12)) });
    // The shim as packed loads on its own (no file beside it to require).
    const dir = mkdtempSync(join(tmpdir(), "packed-shim-"));
    try {
      writeFileSync(join(dir, "nix-update-notice.cjs"), now[SHIM]);
      const packed = createRequire(import.meta.url)(join(dir, "nix-update-notice.cjs"));
      for (const fn of ["create", "validateFeed", "providerUpdate", "summaryOf"]) assert.equal(typeof packed[fn], "function", fn);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
}

test("the memoized sidebar shows the notice and preserves its click guard and dialog", () => {
  const sidebar = patchSidebar(fixture(memoizedNightly)[SIDEBAR]);
  assert.doesNotThrow(() => new Script(sidebar));
  assert.match(sidebar, /let De=Ee,Oe=null;if\(__t3nix\|\|_e\|\|N\|\|F\)/);
  assert.match(sidebar, /children:\[Oe,De\]/);
  assert.match(sidebar, /L=__t3nix&&__t3nixIcon===`idle`\?`available`/);
  const bindings = sidebar.match(/V=!__t3nix.*?,\[se,ce\]/)![0].slice(0, -",[se,ce]".length);
  const presentation = new Function("__t3nix", "N", "I", "a", "F", "M", "Ie", "Je", "qe", "pr",
    `const z=false,t={},i=null,r=null,n=()=> "Check";let ${bindings};return {H,W,G};`);
  const check = (notice: { summary: string } | null, plan = false, checking = false, busy = false, run = false) =>
    presentation(notice, plan, checking, busy, run, { summary: "Provider update" }, () => false, () => false, () => null, () => false);
  const notice = { summary: "Rebuild to update" };
  assert.deepEqual(check(null), { H: "Check", W: true, G: false });
  assert.deepEqual(check(notice), { H: notice.summary, W: false, G: false });
  assert.deepEqual(check(notice, true), { H: "Provider update. Rebuild to update", W: false, G: false });
  assert.equal(check(notice, false, true).W, true);
  assert.equal(check(notice, false, false, true).W, true);
  assert.equal(check(notice, false, false, false, true).W, true);
});

/** The patched hide check, as a function of what it reads. */
function hidePredicate(text: string) {
  const m = text.match(/if\(!([\w$]+)\?\.nixUpdate&&!([\w$]+)&&!([\w$]+)&&!([\w$]+)\)return null;/);
  assert.ok(m, "the patched hide check");
  return new Function(m[1], m[2], m[3], m[4], `return !(${m[0].slice(3, m[0].indexOf(")return null;"))});`) as (state: unknown, plan: boolean, run: unknown, open: boolean) => boolean;
}

/** The patched icon helper, evaluated (it reads only its arguments). */
function iconHelper(text: string) {
  const start = text.search(/function [\w$]+\(\{action:/);
  const end = text.indexOf("}}", start) + 2;
  return new Script(`(${text.slice(start, end)})`).runInThisContext() as (a: object) => { iconStatus: string; showUpdateDetails: boolean; showUpdateIconState: boolean };
}

for (const version of ["0.1.13", "nightly"]) {
  test(`${version}: the button shows only with an update, and keeps upstream's dialog mounted`, () => {
    const shown = hidePredicate(patchSidebar(fixture(version)[SIDEBAR]));
    const notice = { status: "disabled", nixUpdate: { version: "0.1.14" } };
    const none = { status: "disabled", nixUpdate: null };
    assert.equal(shown(notice, false, false, false), true, "a notice only");
    assert.equal(shown(none, true, false, false), true, "servers or providers only");
    assert.equal(shown(notice, true, false, false), true, "both");
    assert.equal(shown(none, false, false, false), false, "nothing");
    assert.equal(shown(null, false, false, false), false, "no state yet (or not the desktop app)");
    assert.equal(shown(none, false, true, false), true, "an update run in progress");
    assert.equal(shown(none, false, false, true), true, "upstream's dialog open with an emptied plan");
  });

  test(`${version}: the icon shows upstream's "available" look for a notice, and nothing else changes`, () => {
    const before = iconHelper(fixture(version)[SIDEBAR]);
    const now = iconHelper(patchSidebar(fixture(version)[SIDEBAR]));
    const base = { action: "none", showsEverything: false, run: null, isDownloading: false, showCheckIcon: false };
    assert.deepEqual(now({ ...base, __t3nix: true }), { iconStatus: "available", showUpdateDetails: false, showUpdateIconState: true });
    for (const c of [
      base,
      { ...base, showsEverything: true },
      { ...base, action: "download" },
      { ...base, action: "install" },
      { ...base, isDownloading: true },
      { ...base, showCheckIcon: true },
      { ...base, run: { localVersion: null } },
    ]) {
      assert.deepEqual(now({ ...c, __t3nix: false }), before(c), JSON.stringify(c));
    }
    // A run or a check still wins over the notice's look.
    assert.equal(now({ ...base, run: { localVersion: null }, __t3nix: true }).iconStatus, before({ ...base, run: { localVersion: null } }).iconStatus);
    assert.equal(now({ ...base, showCheckIcon: true, __t3nix: true }).iconStatus, "checking");
    assert.equal(now({ ...base, showsEverything: true, __t3nix: true }).iconStatus, "everything");
  });

  test(`${version}: the tooltips name the version`, () => {
    const sidebar = patchSidebar(fixture(version)[SIDEBAR]);
    const s = sidebar.match(/([\w$]+)=([\w$]+)\?([\w$]+)\.summary\+\(([\w$]+)\?\.nixUpdate\?`\. `\+(\4\.nixUpdate\.summary):``\):/);
    assert.ok(s, "the summary tooltip");
    const summary = new Function(s[2], s[3], s[4], `return ${s[2]}?${s[3]}.summary+(${s[4]}?.nixUpdate?\`. \`+${s[5]}:\`\`):"(not the plan)";`);
    const sentence = "T3 Code 0.1.14 is now available. Update t3code-nix and rebuild your system to install the update.";
    assert.equal(summary(true, { summary: "Update 2 providers" }, { nixUpdate: { version: "0.1.14", providers: [], summary: sentence } }), `Update 2 providers. ${sentence}`);
    assert.equal(summary(true, { summary: "Update 2 providers" }, { nixUpdate: null }), "Update 2 providers");
    // An update run still blocks the click, notice or not: upstream's
    // disabled flag ORs in the run after the (edited) guard.
    const hide = sidebar.match(/if\(![\w$]+\?\.nixUpdate&&![\w$]+&&!([\w$]+)&&![\w$]+\)return null;/)!;
    const guardVar = sidebar.match(/([\w$]+)=[\w$]+\?!0:[\w$]+\?!1:/)![1];
    assert.match(sidebar, new RegExp(`=${escapeRegExp(guardVar)}\\|\\|[\\w$]+\\|\\|${escapeRegExp(hide[1])}[,;]`));
    // The click guard: never disabled with a notice.
    assert.match(sidebar, /\?!0:[\w$]+\?!1:[\w$]+\?[\w$]+\([\w$]+\):![\w$]+\(([\w$]+)\)&&!\1\?\.nixUpdate/);
    const logic = patchTooltip(fixture(version)[LOGIC]);
    const fn = logic.match(/function ([\w$]+)\(([\w$]+),[\w$]+,[\w$]+=[\w$]+\)\{if\(\2\?\.nixUpdate\)return(\{title:.*?\});let /);
    assert.ok(fn, "the tooltip helper");
    assert.deepEqual(new Function(fn[2], `return ${fn[3]};`)({ nixUpdate: { version: null, providers: [{ name: "codex" }], summary: "1 provider update is now available." } }), {
      title: "Update available",
      detail: "1 provider update is now available.",
    });
  });
}

/** Ships without the notice: marker `off`, the archive's contents as with
 * the reason alone, from the same input. */
function skips(files: Record<string, string>, why: RegExp) {
  const path = archive(files);
  const reasonOnly = archive(files);
  const r = run(path);
  assert.equal(r.status, 0, r.stderr);
  assert.match(marker(path), /^off: /);
  assert.match(marker(path), why);
  assert.match(r.stderr, /warning: asar-patch: .*the update notice is off: /);
  assert.equal(run(reasonOnly, false).status, 0);
  assert.deepEqual(contents(path), contents(reasonOnly));
}

test("the nightly sidebar can use a separate predicate to open the update dialog", () => {
  const source = fixture(memoizedNightly)[SIDEBAR];
  const sidebar = source.replace("if(W)return;if(N){", "if(W)return;if(P){");
  assert.notEqual(sidebar, source);
  assert.ok(patchSidebar(sidebar).includes("if(W)return;if(P){"));
  assert.throws(() => patchSidebar(sidebar.replace("c(`dialog`)", "c(`button`)")), /sidebar click: 0 matches/);
});

test("the nightly sidebar dialog branch guards desktop refresh with nixManaged and fails closed", async () => {
  const files = fixture(dialogCheckNightly);
  const patched = patchSidebar(files[SIDEBAR]);
  assert.doesNotThrow(() => new Script(patched));
  assert.ok(patched.includes("if(I){p(!0),l(`dialog`);let n=!t?.nixManaged&&e&&k===`none`&&jt(t)?e.checkForUpdate():void 0;Promise.allSettled([n,N({quiet:!0})]).then(()=>l(null));return}"));
  assert.match(patched, /let we=Ce,Te=null;if\(__t3nix\|\|_\|\|P\|\|R\)/);

  const clickSrc = patched.match(/let X=(async\(\)=>\{[\s\S]*?Promise\.allSettled\(\[n,i\]\)\.then\(\(\)=>s\(!1\)\)\}),fe;/)![1];
  const makeClick = new Function(
    "window", "J", "I", "p", "l", "k", "jt", "t", "N", "s", "C", "D", "ne", "fi", "He", "ve", "r", "a", "G", "z", "ci", "Be", "Tt", "li",
    `return ${clickSrc};`,
  );
  const replay = async (opts: { I: boolean; t: Record<string, unknown>; canCheck: boolean }) => {
    let desktopChecks = 0;
    const dialogOpen: boolean[] = [];
    const sources: (string | null)[] = [];
    const busy: boolean[] = [];
    const refreshes: unknown[] = [];
    const click = makeClick(
      { desktopBridge: { checkForUpdate: async () => { desktopChecks++; return { checked: true, state: opts.t }; } } },
      false,
      opts.I,
      (v: boolean) => dialogOpen.push(v),
      (v: string | null) => sources.push(v),
      "none",
      () => opts.canCheck,
      opts.t,
      async (arg?: unknown) => { refreshes.push(arg); },
      (v: boolean) => busy.push(v),
      true,
      () => {},
      () => {},
      () => 1,
      { add: () => { throw new Error("unexpected error toast"); } },
      (x: unknown) => x,
      () => "",
      null,
      () => "",
      () => "",
      () => {},
      () => {},
      () => "",
      () => {},
    );
    await click();
    // Flush Promise.allSettled(...).then(...) microtasks.
    await new Promise((resolve) => setImmediate(resolve));
    return { desktopChecks, dialogOpen, sources, busy, refreshes };
  };

  // Nix-only update notice: invokes desktop:update-check and does not open upstream's dialog.
  const nixOnly = await replay({
    I: false,
    t: { status: "disabled", nixManaged: true, nixUpdate: { summary: "Rebuild to update" } },
    canCheck: false,
  });
  assert.equal(nixOnly.desktopChecks, 1);
  assert.deepEqual(nixOnly.dialogOpen, []);
  assert.deepEqual(nixOnly.busy, [true, false]);

  // Upstream update plan + concurrent Nix notice: opens upstream's dialog and never invokes
  // desktop:update-check, even if upstream's eligibility helper returns true.
  const withPlan = await replay({
    I: true,
    t: { status: "disabled", nixManaged: true, nixUpdate: { summary: "Rebuild to update" } },
    canCheck: true,
  });
  assert.equal(withPlan.desktopChecks, 0);
  assert.deepEqual(withPlan.dialogOpen, [true]);
  assert.deepEqual(withPlan.refreshes, [{ quiet: true }]);
  assert.deepEqual(withPlan.sources, ["dialog", null]);

  // Unmanaged desktop app: upstream's dialog refresh still checks desktop updates when allowed.
  const unmanaged = await replay({
    I: true,
    t: { status: "up-to-date" },
    canCheck: true,
  });
  assert.equal(unmanaged.desktopChecks, 1);
  assert.deepEqual(unmanaged.dialogOpen, [true]);
  assert.deepEqual(unmanaged.sources, ["dialog", null]);

  for (const [from, to] of [
    ["e&&k===`none`&&jt(t)?e.checkForUpdate():void 0", "e?e.checkForUpdate():void 0"],
    ["e&&k===`none`&&jt(t)?e.checkForUpdate():void 0", "e&&k===`none`&&other(t)?e.checkForUpdate():void 0"],
    ["e&&k===`none`&&jt(t)?e.checkForUpdate():void 0", "e&&k===`download`&&jt(t)?e.checkForUpdate():void 0"],
  ]) {
    const sidebar = files[SIDEBAR].replace(from, to);
    assert.notEqual(sidebar, files[SIDEBAR]);
    skips({ ...files, [SIDEBAR]: sidebar }, /sidebar click: 0 matches/);
  }
});

test("the memoized sidebar must return the button alongside the dialog", () => {
  const files = fixture(memoizedNightly);
  for (const [from, to] of [
    ["children:[Oe,De]", "children:[De]"],
    [":ke=e[56],ke}", ":ke=e[56],De}"],
  ]) {
    const sidebar = files[SIDEBAR].replace(from, to);
    assert.notEqual(sidebar, files[SIDEBAR]);
    skips({ ...files, [SIDEBAR]: sidebar }, /sidebar fragment: 0 matches/);
  }
});

test("the newer nightly sidebar gates the idle desktop button and fails closed on mismatched bindings", () => {
  const files = fixture(idleGuardNightly);
  const patched = patchSidebar(files[SIDEBAR]);
  assert.doesNotThrow(() => new Script(patched));
  assert.match(patched, /let ve=W,ye=Ma&&t!==null&&z9\(t,i,r\)===null,be=null;if\(__t3nix\|\|ye\|\|V\|\|z\)/);
  assert.ok(patched.includes("if(I){f(!0),l(`dialog`);let n=!t?.nixManaged&&e&&O===`none`&&R9(t)?e.checkForUpdate():void 0;Promise.allSettled([n,N({quiet:!0})]).then(()=>l(null));return}"));
  assert.match(patched, /B=__t3nix&&__t3nixIcon===`idle`\?`available`/);

  // Evaluate the patched render guard and presentation under disabled Nix desktop state.
  const bindings = patched.match(/ee=!__t3nix.*?,\[ie,ae\]/)![0].slice(0, -",[ie,ae]".length);
  const renderCond = patched.match(/ye=(Ma&&t!==null&&z9\(t,i,r\)===null),be=null;if\((__t3nix\|\|ye\|\|V\|\|z)\)/)!;
  const evalState = new Function(
    "__t3nix", "P", "V", "z", "a", "R", "t", "Ma", "z9", "M", "A9", "R9", "B9", "BA", "M9",
    `const i=null,r=null,n=()=>"Check";let ${bindings};const ye=${renderCond[1]};return {shown:Boolean(${renderCond[2]}),te,re,U};`,
  );
  const disabledReason = (s: { status?: string }) => (s.status === "disabled" ? "Managed by Nix" : null);
  const notice = { summary: "T3 Code 0.1.17 is now available." };
  // No Nix update, desktop disabled, no provider update: hidden.
  assert.equal(evalState(null, false, false, false, false, false, { status: "disabled" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => false, () => null, () => false, () => "").shown, false);
  // Nix update present while desktop disabled: shown, clickable, shows Nix summary.
  assert.deepEqual(
    evalState(notice, false, false, false, false, false, { status: "disabled" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => false, () => null, () => false, () => ""),
    { shown: true, te: notice.summary, re: false, U: false },
  );
  // Provider update without Nix update while desktop disabled: shown via V (showUpdateDetails).
  assert.deepEqual(
    evalState(null, true, true, false, false, false, { status: "disabled" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => false, () => null, () => false, () => ""),
    { shown: true, te: "Update 1 provider", re: false, U: false },
  );
  // Both Nix update and provider update: combines summaries.
  assert.deepEqual(
    evalState(notice, true, true, false, false, false, { status: "disabled" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => false, () => null, () => false, () => ""),
    { shown: true, te: `Update 1 provider. ${notice.summary}`, re: false, U: false },
  );
  // Eligible unmanaged desktop updater with no notice: shown via ye (canShowIdleDesktopUpdate).
  assert.equal(evalState(null, false, false, false, false, false, { status: "up-to-date" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => true, () => null, () => false, () => "").shown, true);
  // Active update check animation with no notice: shown via z (showCheckIcon) and click-disabled.
  assert.deepEqual(
    evalState(null, false, false, true, false, false, { status: "disabled" }, true, disabledReason, { summary: "Update 1 provider" }, () => false, () => false, () => null, () => false, () => ""),
    { shown: true, te: "Check", re: true, U: false },
  );

  // Fail closed when the idle guard, render condition, or driftRun disagrees with the bindings.
  for (const [from, to, why] of [
    ["if(ye||V||z)", "if(other||V||z)", /sidebar render: condition does not match bindings/],
    ["if(ye||V||z)", "if(ye||P||z)", /sidebar render: condition does not match bindings/],
    ["if(ye||V||z)", "if(ye||V||R)", /sidebar render: condition does not match bindings/],
    ["z9(t,i,r)===null", "z9(t,other,r)===null", /sidebar render bindings: 0 matches/],
    ["z9(t,i,r)===null", "B9(t,i,r)===null", /sidebar render: condition does not match bindings/],
    ["ye=Ma&&t!==null", "ye=P&&t!==null", /sidebar render: condition does not match bindings/],
    ["ye=Ma&&t!==null", "ye=B9&&t!==null", /sidebar render: condition does not match bindings/],
    ["R=L!==null,", "R=other!==null,", /sidebar icon: 0 matches/],
    ["R=L!==null,z=Vk(", "R=t!==null,z=Vk((()=>{let R=L!==null;return R})()&&", /sidebar icon: 0 matches/],
    // Entire preamble + presentation nested in an IIFE arrow: `__t3nix` would be out of scope at render.
    [
      ",L=Aw(),",
      ",_nested=(()=>{let _p=0,L=Aw(),",
      /sidebar render: bindings not at component top level/,
    ],
  ] as const) {
    const sidebar = from === ",L=Aw(),"
      ? files[SIDEBAR].replace(",L=Aw(),", to).replace(",[ie,ae]=", ";return{B,V,H,ee,te,ne,re,U}})(),[ie,ae]=")
      : files[SIDEBAR].replace(from, to);
    assert.notEqual(sidebar, files[SIDEBAR], from);
    skips({ ...files, [SIDEBAR]: sidebar }, why);
  }
  // When sidebar and tooltip helper live in one file, the idle guard's helper
  // must match the tooltip helper's disabled-reason call.
  const combined = `${files[LOGIC]}\n${files[SIDEBAR]}`;
  assert.doesNotThrow(() => patchSidebar(combined));
  assert.throws(
    () => patchSidebar(combined.replace("z9(t,i,r)===null", "otherHelper(t,i,r)===null")),
    /sidebar render: idle guard helper does not match tooltip helper/,
  );
});

test("top-level local detection ignores nested closure bindings and catches component-scope declarations", () => {
  const files = fixture(shadowedLocalNightly);
  const patched = patchSidebar(files[SIDEBAR]);
  assert.doesNotThrow(() => new Script(patched));
  assert.match(patched, /let ve=_e,ye=t&&n!==null&&H9\(n,o,i\)===null,be=null;if\(__t3nix\|\|ye\|\|B\|\|R\)/);
  assert.ok(patched.includes("if(F){p(!0),u(`dialog`);let t=!n?.nixManaged&&e&&O===`none`&&V9(n)?e.checkForUpdate():void 0;Promise.allSettled([t,M({quiet:!0})]).then(()=>u(null));return}"));

  // Combined bundle (sidebar + tooltip helper in one file) matches and still rejects mismatched helpers.
  const combined = `${files[LOGIC]}\n${files[SIDEBAR]}`;
  assert.doesNotThrow(() => patchSidebar(combined));
  assert.throws(
    () => patchSidebar(combined.replace("H9(n,o,i)===null", "otherHelper(n,o,i)===null")),
    /sidebar render: idle guard helper does not match tooltip helper/,
  );

  // Non-local occurrences in the component body (object literals, nested block `let`,
  // nested function/method/static-block `var`, class/function expressions, CR/U+2028/U+2029 line comments,
  // template `${...}` expressions with object-literal division, and regex literals) must not trip local or brace checks.
  for (const [name, inject] of [
    ["object property and value", ";void({t:1,x:t});"],
    ["object property named class plus arrow var", ";void({class:0},()=>{var t=1;});"],
    ["object method named var", ";void({var(){}});"],
    ["nested block let", ";if(!1){let t=1;}"],
    ["nested arrow var", ";void(()=>{var t=1;});"],
    ["nested object method var", ";void({m(){var t=1;}});"],
    ["nested class static block var", ";void(class{static{var t=1;}});"],
    ["class expression", ";void class t{};"],
    ["nested function expression var", ";void(function(){var t=1;});"],
    ["of identifier division", ";{const of=2;void(of/2);}void(/x/);"],
    ["CR line comment", ";{// comment\r}"],
    ["U+2028 line comment", ";{// comment\u2028}"],
    ["U+2029 line comment", ";{// comment\u2029}"],
    ["template expression with object and nested template", ";void(`a ${fn({x:`${1}`})} b`);"],
    ["division after object literal inside template substitution", ";void(`${{}/2}`);"],
    ["regex literal with unbalanced brace", ";void(/\\{/.test(`x`));"],
  ] as const) {
    const mutated = files[SIDEBAR].replace("let ve=_e,", `${inject}let ve=_e,`);
    assert.notEqual(mutated, files[SIDEBAR], name);
    assert.doesNotThrow(() => patchSidebar(mutated), name);
  }

  // Component-scope bindings (uninitialized let, const/var, block-contained/post-render hoisted var,
  // ASI-separated declarations, escaped identifiers, top-level class declarations, destructuring,
  // component function name, parameters) must fail closed.
  for (const [name, mutate] of [
    ["uninitialized top-level let", (s: string) => s.replace("ye=t&&n!==null", "ye=P&&n!==null")],
    ["top-level const", (s: string) => s.replace("let ve=_e,", "const t=!0;let ve=_e,")],
    ["top-level var", (s: string) => s.replace("let ve=_e,", "var t=!0;let ve=_e,")],
    ["var after in operator", (s: string) => s.replace("let ve=_e,", 'var _q="x"in{},t=!0;let ve=_e,')],
    ["object method var followed by const t", (s: string) => s.replace("let ve=_e,", "void({var(){}});const t=!0;let ve=_e,")],
    ["block-contained var", (s: string) => s.replace("let ve=_e,", "if(!1){var t=!0;}let ve=_e,")],
    ["for-loop var", (s: string) => s.replace("let ve=_e,", "for(var t of []){}let ve=_e,")],
    ["post-render hoisted var", (s: string) => s.replace("let xe;return", "var t;let xe;return")],
    ["escaped unicode identifier", (s: string) => s.replace("let ve=_e,", "const \\u0074=!0;let ve=_e,")],
    ["ASI-separated const declaration", (s: string) => s.replace("let ve=_e,", "const _asi=0\nconst t=!0;let ve=_e,")],
    ["ASI-separated class expression then const", (s: string) => s.replace("let ve=_e,", "const _q=class{}\nconst t=!0;let ve=_e,")],
    ["ASI-separated multiline initializer then const", (s: string) => s.replace("let ve=_e,", "const _asi=0\n+1\nconst t=!0;let ve=_e,")],
    ["top-level class declaration", (s: string) => s.replace("let ve=_e,", "class t{}let ve=_e,")],
    ["top-level array destructuring", (s: string) => s.replace("let ve=_e,", "let[t]=[!0];let ve=_e,")],
    ["top-level object destructuring", (s: string) => s.replace("let ve=_e,", "let{a:t}={a:!0};let ve=_e,")],
    ["component own function name", (s: string) => s.replace("function $A(){", "function t(){")],
    ["component parameter", (s: string) => s.replace("function $A(){", "function $A(t){")],
    ["destructured component parameter", (s: string) => s.replace("function $A(){", "function $A({x:t}){")],
    ["self-referential idle guard", (s: string) => s.replace("ye=t&&n!==null", "ye=ye&&n!==null")],
  ] as const) {
    const mutated = mutate(files[SIDEBAR]);
    assert.notEqual(mutated, files[SIDEBAR], name);
    skips({ ...files, [SIDEBAR]: mutated }, /sidebar render: condition does not match bindings/);
  }
});

test("nightly sidebar with updateStatus, canRetryUpdateCheck, and manual update notice patches and fails closed", () => {
  const files = fixture(canRetryNightly);
  const patched = patchSidebar(files[SIDEBAR]);
  assert.doesNotThrow(() => new Script(patched));
  assert.match(patched, /let ye=ve,be=Pc&&t\?\.enabled===!0&&\(t\.status===`error`\|\|j\)&&aO\(t,i,r\)===null,xe=null;if\(__t3nix\|\|be\|\|z\|\|L\)/);
  assert.ok(patched.includes("if(P){d(!0),c(`dialog`);let n=!t?.nixManaged&&e&&E===`none`&&iO(t)?e.checkForUpdate():void 0;Promise.allSettled([n,A({quiet:!0})]).then(()=>c(null));return}"));
  assert.match(patched, /R=__t3nix&&__t3nixIcon===`idle`\?`available`/);
  assert.ok(patched.includes("children:[Se,xe,ye]"));

  // Evaluate the patched render guard and presentation bindings against realistic states.
  const bindings = patched.match(/V=!__t3nix.*?,\[ne,re\]/)![0].slice(0, -",[ne,re]".length);
  const renderCond = patched.match(/be=(Pc&&t\?\.enabled===!0&&\(t\.status===`error`\|\|j\)&&aO\(t,i,r\)===null),xe=null;if\((__t3nix\|\|be\|\|z\|\|L)\)/)!;
  const evalState = new Function(
    "__t3nix", "M", "z", "L", "a", "I", "t", "j", "Pc", "aO", "k", "YD", "iO", "oO", "Vce", "QD",
    `const i=null,r=null,n=()=>"Check";let ${bindings};const be=${renderCond[1]};return {shown:Boolean(${renderCond[2]}),be,H,U,te};`,
  );
  const disabledReason = (s: { status?: string } | null) => (s?.status === "disabled" ? "Managed by Nix" : null);
  const canCheck = (s: { status?: string } | null) =>
    Boolean(s && s.status !== "checking" && s.status !== "downloading" && s.status !== "disabled");
  const notice = { summary: "T3 Code 0.1.18 is now available." };
  const runEval = (
    nix: { summary: string } | null,
    opts: {
      M?: boolean; z?: boolean; L?: boolean; a?: boolean; I?: boolean;
      t?: { enabled: boolean; status: string } | null; j?: boolean;
    } = {},
  ) =>
    evalState(
      nix,
      opts.M ?? false,
      opts.z ?? false,
      opts.L ?? false,
      opts.a ?? false,
      opts.I ?? false,
      opts.t === undefined ? { enabled: false, status: "disabled" } : opts.t,
      opts.j ?? false,
      true,
      disabledReason,
      { summary: "Update 1 provider" },
      () => false,
      canCheck,
      () => null,
      () => false,
      () => "Update failed",
    );

  // Nix disabled, no notice (even if provider check failed): hidden and blocked.
  assert.deepEqual(runEval(null), { shown: false, be: false, H: "Check", U: true, te: false });
  assert.deepEqual(runEval(null, { j: true }), { shown: false, be: false, H: "Check", U: true, te: false });
  // Nix disabled with notice: shown, clickable, shows Nix summary.
  assert.deepEqual(runEval(notice), { shown: true, be: false, H: notice.summary, U: false, te: false });
  // Nix disabled with notice + provider plan: combines summaries.
  assert.deepEqual(runEval(notice, { M: true, z: true }), {
    shown: true, be: false, H: `Update 1 provider. ${notice.summary}`, U: false, te: false,
  });
  // Nix disabled with provider plan only: shown via z (showUpdateDetails).
  assert.deepEqual(runEval(null, { M: true, z: true }), {
    shown: true, be: false, H: "Update 1 provider", U: false, te: false,
  });
  // Nix notice while checking / busy / drift run: shown but click-blocked.
  assert.equal(runEval(notice, { L: true }).U, true);
  assert.equal(runEval(notice, { a: true }).U, true);
  assert.equal(runEval(notice, { I: true }).U, true);
  // Hypothetical manual status under Nix (enabled: false): retry guard stays false.
  assert.equal(runEval(null, { t: { enabled: false, status: "manual" }, j: true }).be, false);
  // Unmanaged enabled desktop updater: hidden when idle, shown on error or provider check failure.
  assert.equal(runEval(null, { t: { enabled: true, status: "up-to-date" } }).shown, false);
  assert.equal(runEval(null, { t: { enabled: true, status: "error" } }).shown, true);
  assert.equal(runEval(null, { t: { enabled: true, status: "up-to-date" }, j: true }).shown, true);

  // Combined bundle (sidebar + tooltip helper in one file) matches and rejects mismatched helpers.
  const combined = `${files[LOGIC]}\n${files[SIDEBAR]}`;
  assert.doesNotThrow(() => patchSidebar(combined));
  assert.throws(
    () => patchSidebar(combined.replace("aO(t,i,r)===null", "otherHelper(t,i,r)===null")),
    /sidebar render: idle guard helper does not match tooltip helper/,
  );

  // Semantically identical nested shadowing (computed access on shadowed `e`, arrow parameter `y=>`) must still patch.
  assert.doesNotThrow(() => patchSidebar(files[SIDEBAR].replace("e.checked||", "e[`checked`]||")));
  assert.doesNotThrow(() => patchSidebar(files[SIDEBAR].replace("let ye=ve,", "void(y=>y);let ye=ve,")));

  // Fail closed on updateStatus, canRetryUpdateCheck, fragment, and manualVersion mutations.
  for (const [name, mutate, why] of [
    ["updateStatus reads other state", (s: string) => s.replace("y=t?.enabled?t.status:void 0", "y=n?.enabled?n.status:void 0"), /sidebar update status: 0 matches/],
    ["updateStatus omits enabled gate", (s: string) => s.replace("y=t?.enabled?t.status:void 0", "y=t?.status"), /sidebar update status: 0 matches/],
    ["isChecking reads undeclared var", (s: string) => s.replace("isChecking:y===`checking`", "isChecking:x===`checking`"), /sidebar update status: 0 matches/],
    ["updateStatus inside arrow IIFE", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ",y=(()=>{let y=t?.enabled?t.status:void 0;return y})(),"), /sidebar update status: not a binding at component top level/],
    ["updateStatus in array destructuring assignment", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ";let y;[y=t?.enabled?t.status:void 0,b]=[];let _q=0,"), /sidebar update status: not a binding at component top level/],
    ["updateStatus in let array destructuring default", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ";let [y=t?.enabled?t.status:void 0,_d]=[];let _q=0,"), /sidebar update status: not a binding at component top level/],
    ["updateStatus spoofed inside ternary initializer", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ",y=`checking`,_fake=!0?0:y=t?.enabled?t.status:void 0,"), /sidebar update status: not a binding at component top level/],
    ["updateStatus in nested block var", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ";if(!1){var y=t?.enabled?t.status:void 0;}let _q=0,"), /sidebar update status: not a binding at component top level/],
    ["updateStatus as component parameter default", (s: string) => s.replace("function Yce(){", "function Yce(y=t?.enabled?t.status:void 0,_p){").replace(",y=t?.enabled?t.status:void 0,", ","), /sidebar update status: not a binding at component top level/],
    ["duplicate updateStatus in closure", (s: string) => s.replace("let ye=ve,", "void(()=>{let y=t?.enabled?t.status:void 0;return y});let ye=ve,"), /sidebar update status: 2 matches/],
    ["updateStatus declared after preamble", (s: string) => s.replace(",y=t?.enabled?t.status:void 0,", ",").replace("let ye=ve,", "let y=t?.enabled?t.status:void 0;let ye=ve,"), /sidebar update status: declared after its use/],
    ["updateStatus reassigned before render", (s: string) => s.replace("let ye=ve,", "y=`checking`;let ye=ve,"), /sidebar update status: not a binding at component top level/],
    ["retry guard checks non-null instead of enabled", (s: string) => s.replace("t?.enabled===!0&&(", "t!==null&&("), /sidebar render bindings: 0 matches/],
    ["retry guard checks truthy enabled", (s: string) => s.replace("t?.enabled===!0&&(", "t?.enabled&&("), /sidebar render bindings: 0 matches/],
    ["retry guard reads wrong state", (s: string) => s.replace("t?.enabled===!0&&(t.status", "n?.enabled===!0&&(n.status"), /sidebar render bindings: 0 matches/],
    ["retry guard checks idle status", (s: string) => s.replace("t.status===`error`", "t.status===`idle`"), /sidebar render bindings: 0 matches/],
    ["retry guard ORs disabled reason", (s: string) => s.replace(")&&aO(t,i,r)===null", ")||aO(t,i,r)===null"), /sidebar render bindings: 0 matches/],
    ["retry guard swaps disabled-reason args", (s: string) => s.replace("aO(t,i,r)===null", "aO(t,r,i)===null"), /sidebar render bindings: 0 matches/],
    ["providerFailed is non-local global", (s: string) => s.replace("||j)&&", "||globalFlag)&&"), /sidebar render: condition does not match bindings/],
    ["providerFailed is numeric literal", (s: string) => s.replace("||j)&&", "||1)&&"), /sidebar render: condition does not match bindings/],
    ["providerFailed is self-referential", (s: string) => s.replace("||j)&&", "||be)&&"), /sidebar render: condition does not match bindings/],
    ["providerFailed is TDZ button binding", (s: string) => s.replace("||j)&&", "||xe)&&"), /sidebar render: condition does not match bindings/],
    ["electron is local binding", (s: string) => s.replace("be=Pc&&", "be=z&&"), /sidebar render: condition does not match bindings/],
    ["idleReasonFn equals tipFn", (s: string) => s.replace("aO(t,i,r)===null", "oO(t,i,r)===null"), /sidebar render: condition does not match bindings/],
    ["render condition uses providerFailed", (s: string) => s.replace("if(be||z||L)", "if(j||z||L)"), /sidebar render: condition does not match bindings/],
    ["fragment reorders children", (s: string) => s.replace("children:[Se,xe,ye]", "children:[xe,Se,ye]"), /sidebar fragment: 0 matches/],
    ["fragment drops button", (s: string) => s.replace("children:[Se,xe,ye]", "children:[Se,ye]"), /sidebar fragment: 0 matches/],
    ["fragment adds fourth child", (s: string) => s.replace("children:[Se,xe,ye]", "children:[Se,xe,ye,he]"), /sidebar fragment: 0 matches/],
    ["fragment has elision hole", (s: string) => s.replace("children:[Se,xe,ye]", "children:[,xe,ye]"), /sidebar fragment: 0 matches/],
    ["fragment drops manual cache check", (s: string) => s.replace("||e[74]!==Se", ""), /sidebar fragment: 0 matches/],
    ["manual notice omits !run guard", (s: string) => s.replace("Se=pe&&t&&!F?", "Se=pe&&t?"), /sidebar fragment: 0 matches/],
    ["manual notice is unconditional", (s: string) => s.replace("Se=pe&&t&&!F?(0,Z.jsx)(qce,{version:pe,channel:t.channel}):null", "Se=(0,Z.jsx)(qce,{version:pe,channel:t.channel})"), /sidebar fragment: 0 matches/],
    ["manual notice takes extra prop", (s: string) => s.replace("{version:pe,channel:t.channel}", "{version:pe,channel:t.channel,onInstall:ce}"), /sidebar fragment: 0 matches/],
    ["fragment reuses manual cache slot", (s: string) => s.replace("e[75]=Ce):Ce=e[75]", "e[71]=Ce):Ce=e[71]"), /sidebar fragment: cache slots/],
    ["manualVersion checks disabled status", (s: string) => s.replace("t?.status===`manual`", "t?.status===`disabled`"), /sidebar manual update: 0 matches/],
    ["manualVersion skips status check", (s: string) => s.replace("pe=t?.status===`manual`&&!i?t.availableVersion:null", "pe=t?.availableVersion??null"), /sidebar manual update: 0 matches/],
    ["manualVersion inside IIFE", (s: string) => s.replace(",pe=t?.status===`manual`&&!i?t.availableVersion:null,", ",pe=(()=>{let pe=t?.status===`manual`&&!i?t.availableVersion:null;return pe})(),"), /sidebar manual update: not a binding at component top level/],
    ["manualVersion in let destructuring default", (s: string) => s.replace(",pe=t?.status===`manual`&&!i?t.availableVersion:null,", ";let [pe=t?.status===`manual`&&!i?t.availableVersion:null,_d]=[];let _q=0,"), /sidebar manual update: not a binding at component top level/],
    ["manualVersion spoofed inside ternary initializer", (s: string) => s.replace(",pe=t?.status===`manual`&&!i?t.availableVersion:null,", ",pe=t?.availableVersion??null,_fake=!0?0:pe=t?.status===`manual`&&!i?t.availableVersion:null,"), /sidebar manual update: not a binding at component top level/],
    ["manualVersion reassigned before fragment", (s: string) => s.replace("let Se;", "pe=t?.availableVersion??null;let Se;"), /sidebar manual update: not a binding at component top level/],
    ["escaped __t3nix identifier collides at top level", (s: string) => s.replace("let ye=ve,", "let \\u005f_t3nix=0;let ye=ve,"), /sidebar render: unexpected component/],
    ["escaped __t3nix outer reference at component entry", (s: string) => s.replace("function Yce(){", "function Yce(){void \\u005f_t3nix;"), /sidebar render: unexpected component/],
    ["escaped __t3nixIcon identifier collides at top level", (s: string) => s.replace("let ye=ve,", "let \\u005f_t3nixIcon=0;let ye=ve,"), /sidebar render: unexpected component/],
    ["escaped __t3nixProbe identifier collides at top level", (s: string) => s.replace("let ye=ve,", "let \\u005f_t3nixProbe=0;let ye=ve,"), /sidebar render: unexpected component/],
  ] as const) {
    const mutated = mutate(files[SIDEBAR]);
    assert.notEqual(mutated, files[SIDEBAR], name);
    skips({ ...files, [SIDEBAR]: mutated }, why);
  }
});

test("0.1.10's web UI doesn't fit: the notice is skipped whole", () => {
  skips(fixture("0.1.10"), /tooltip helper: in 0 web UI files/);
});

test("any one edit that doesn't fit skips the whole notice", () => {
  const f = fixture("0.1.13");
  const cases: [string, (f: Record<string, string>) => void, RegExp][] = [
    ["hide check changed", (x) => (x[SIDEBAR] = x[SIDEBAR].replace(/\)return null;(let [\w$]+=[\w$]+\?[\w$]+:[\w$]+,[\w$]+=[\w$]+\?\.downloadPercent)/, ")return void 0;$1")), /hide check: in 0 web UI files/],
    ["hide check twice", (x) => (x[OTHER] = x[SIDEBAR]), /hide check: in 2 web UI files/],
    ["click guard changed", (x) => (x[SIDEBAR] = x[SIDEBAR].replace(/\?!0:([\w$]+)\?!1:/, "?!0:$1?false:")), /click guard: 0 matches/],
    ["icon helper changed", (x) => (x[SIDEBAR] = x[SIDEBAR].replace("showUpdateIconState:a&&!i}}", "showUpdateIconState:!i&&a}}")), /icon helper: its showUpdateIconState/],
    ["icon call missing", (x) => (x[SIDEBAR] = x[SIDEBAR].replace(/\b(?<!function )([\w$]+)\(\{action:([\w$]+),showsEverything/, "$1({kind:$2,showsEverything")), /icon helper's call: 0 matches/],
    ["summary changed", (x) => (x[SIDEBAR] = x[SIDEBAR].replace(/\.summary:/, ".label:")), /summary tooltip: 0 matches/],
    ["dialog changed", (x) => (x[SIDEBAR] = x[SIDEBAR].replace("{open:", "{isOpen:")), /update dialog: 0 matches/],
    ["tooltip helper changed", (x) => (x[LOGIC] = x[LOGIC].replace("`Updates unavailable`", "`Updates are unavailable`")), /tooltip helper: in 0 web UI files/],
    ["menu hook missing", (x) => (x[MAIN] = x[MAIN].replace("handleCheckForUpdatesMenuClick", "onCheckForUpdates")), /menu hook: 0 matches/],
    ["policy hook missing", (x) => (x[MAIN] = x[MAIN].replace("yield* DesktopUpdatePolicy;", "yield* UpdatePolicy;")), /policy hook: 0 matches/],
    ["boot changed", (x) => (x[BOOT] = x[BOOT].replace("compileCache", "cache")), /shim require: 0 matches/],
    ["update channel renamed", (x) => (x[MAIN] = x[MAIN].replace('"desktop:update-get-state"', '"desktop:updates:get-state"')), /update channels: 0 matches of const UPDATE_GET_STATE_CHANNEL/],
  ];
  for (const [name, change, why] of cases) {
    const x = { ...f };
    change(x);
    assert.notDeepEqual(x, f, name);
    try {
      skips(x, why);
    } catch (e) {
      throw new Error(`${name}: ${(e as Error).message}`);
    }
  }
});

test("the sidebar and the tooltip helper in one file: both edits land on it", () => {
  const f = fixture("0.1.13");
  const { [LOGIC]: logic, ...rest } = f;
  const path = archive({ ...rest, [SIDEBAR]: `${logic}\n${f[SIDEBAR]}` });
  assert.equal(run(path).status, 0);
  assert.equal(marker(path), "on\n");
  const text = contents(path)[SIDEBAR];
  assert.match(text, /\?\.nixUpdate&&![\w$]+&&![\w$]+&&![\w$]+\)return null;/, "the hide check");
  assert.match(text, /,__t3nix\}\)\{let /, "the icon helper");
  assert.match(text, /\{if\([\w$]+\?\.nixUpdate\)return\{title:`Update available`/, "the tooltip helper");
});

test("a file the notice needs gone or unpacked skips it, rather than failing the build", () => {
  const f = fixture("0.1.13");
  const { [BOOT]: _, ...noBoot } = f;
  skips(noBoot, /boot.cjs isn't a file packed in the archive/);
  const unpacked = archive(f, (h) => Object.assign(h.files!.apps.files!.desktop.files!["dist-electron"].files!["boot.cjs"], { unpacked: true }));
  const r = run(unpacked);
  assert.equal(r.status, 0, r.stderr);
  assert.match(marker(unpacked), /^off: .*boot.cjs isn't a file packed/);
});

test("the dialog's open state must be the sidebar component's own", () => {
  const f = fixture("0.1.13");
  const m = f[SIDEBAR].match(/\{open:([\w$]+),onOpenChange:([\w$]+),version:/)!;
  // Upstream's dialog no longer bound to it, and another dialog after the component.
  const other = f[SIDEBAR].replace(m[0], `{open:!1,onOpenChange:${m[2]},version:`) + `function zz(){return{open:otherOpen,onOpenChange:setOther,version:1}}`;
  skips({ ...f, [SIDEBAR]: other }, /update dialog: 0 matches/);
  // The name not declared by the component's useState.
  skips({ ...f, [SIDEBAR]: f[SIDEBAR].replace(m[0], `{open:zz,onOpenChange:${m[2]},version:`) }, /update dialog: its open state isn't the component's own/);
});

test("look-alikes outside the sidebar component are never edited", () => {
  const f = fixture("0.1.13");
  const m = f[SIDEBAR].match(/([\w$]+)=([\w$]+)\?([\w$]+)\.summary:/)!;
  // The component's summary changed, and the same shape in another function
  // after it: the notice is skipped, never put into that function.
  const moved = f[SIDEBAR].replace(m[0], `${m[1]}=${m[2]}?String(${m[3]}.summary):`) + `function other(${m[2]},${m[3]}){let ${m[1]}=${m[2]}?${m[3]}.summary:"";return ${m[1]}}`;
  skips({ ...f, [SIDEBAR]: moved }, /summary tooltip: 0 matches/);
  // The click guard likewise.
  const g = f[SIDEBAR].match(/([\w$]+)=([\w$]+)\?!0:([\w$]+)\?!1:([\w$]+)\?([\w$]+)\(([\w$]+)\):!([\w$]+)\(\6\)/)!;
  skips({ ...f, [SIDEBAR]: f[SIDEBAR].replace(g[0], `${g[1]}=!0`) + `function other(){let ${g[0]};return ${g[1]}}` }, /click guard: 0 matches/);
});

test("the component's own state and plan, and its update check, or no notice", () => {
  const f = fixture("0.1.13");
  const plan = f[SIDEBAR].match(/if\(![\w$]+&&!([\w$]+)&&![\w$]+\)return null;/)![1];
  // The click no longer checks for updates.
  skips({ ...f, [SIDEBAR]: f[SIDEBAR].replace(/\.checkForUpdate\(\)\.then\(/, ".getUpdateState().then(") }, /click: the component doesn't check for updates/);
  // The plan's binding gone from the component (named only, not declared).
  const declared = new RegExp(`,${escapeRegExp(plan)}=`);
  assert.ok(declared.test(f[SIDEBAR]));
  skips({ ...f, [SIDEBAR]: f[SIDEBAR].replace(declared, `,${plan}x=`) }, /hide check: its plan isn't the component's own/);
});

test("names that don't agree between edits skip the notice", () => {
  // The click guard reading another plan than the hide check's.
  const f = fixture("0.1.13");
  const m = f[SIDEBAR].match(/([\w$]+)=([\w$]+)\?!0:([\w$]+)\?!1:/)!;
  skips({ ...f, [SIDEBAR]: f[SIDEBAR].replace(m[0], `${m[1]}=${m[2]}?!0:zz?!1:`) }, /click guard: other names than the hide check's/);
});
