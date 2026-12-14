// Patches the T3 Code desktop app's app.asar, in place:
//
//   node asar-patch.ts <app.asar> <old reason> <new reason> <marker> [<shim.cjs>]
//
// Two groups of changes, each all or nothing:
//
// - The reason (always): upstream's sentence for why its updates are off,
//   returned as a string in apps/desktop/dist-electron/main.cjs, becomes
//   ours. It must appear exactly once in the whole archive, in that file, as
//   a double-quoted string right after `return `, ending the statement. If
//   not, this fails and writes nothing.
// - The update notice (with a shim): the shim is added next to main.cjs and
//   required first by boot.cjs; main.cjs hands it the update policy and the
//   menu's "Check for Updates…"; the web UI's sidebar update button hides
//   unless there is an update, and shows this flake's newer version
//   (update-notice.cjs adds it to the update state). The web UI is minified,
//   so its edits are found by shape, with the minifier's names captured and
//   checked against each other. If any edit doesn't match exactly once, none
//   of this group is applied and the app is today's.
//
// The marker file gets `on`, or `off: <why>`. Changed and added files are
// appended after the archive's data (scripts/lib/asar.ts).
import { writeFileSync, readFileSync } from "node:fs";
import { Script } from "node:vm";
import { Asar, AsarError } from "./lib/asar.ts";

const MAIN = "apps/desktop/dist-electron/main.cjs";
const BOOT = "apps/desktop/dist-electron/boot.cjs";
const SHIM = "apps/desktop/dist-electron/nix-update-notice.cjs";
const ASSETS = "apps/server/dist/client/assets";

export class Miss extends Error {}

const count = (haystack: string, needle: string) => haystack.split(needle).length - 1;
const bufCount = (haystack: Buffer, needle: Buffer) => {
  let n = 0;
  for (let i = haystack.indexOf(needle); i !== -1; i = haystack.indexOf(needle, i + 1)) n++;
  return n;
};

/** main.cjs's text with upstream's reason swapped for ours, or an AsarError. */
export function swapReason(bytes: Buffer, text: string, oldText: string, newText: string): string {
  const returned = `return ${JSON.stringify(oldText)}`;
  const at = text.indexOf(returned);
  // What follows must end the statement, so `return "<old>" + more` isn't
  // taken for it (nor across a line break, which might not end it).
  const ends = at !== -1 && count(text, returned) === 1 && [";", "}"].includes(text[at + returned.length]);
  // The text as it's written inside the string (escapes and all), once in
  // the whole archive.
  const inner = Buffer.from(JSON.stringify(oldText).slice(1, -1));
  if (bufCount(bytes, inner) !== 1 || !ends) {
    throw new AsarError(`expected the text exactly once, returned as a string in ${MAIN}: ${oldText}`);
  }
  return text.slice(0, at) + `return ${JSON.stringify(newText)}` + text.slice(at + returned.length);
}

/** One exact text, once, with `insert` put before or after it. */
function around(text: string, what: string, name: string, find: string, insert: string, where: "before" | "after"): string {
  const n = count(text, find);
  if (n !== 1) throw new Miss(`${name}: ${n} matches in ${what}`);
  return text.replace(find, () => (where === "before" ? insert + find : find + insert));
}

const ID = "[\\w$]+";

/** `text` as a regular expression that matches exactly it. */
export const escapeRegExp = (text: string) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/** The single match of `re` in `text`, or a Miss. */
function only(text: string, re: RegExp, name: string): RegExpMatchArray {
  const all = [...text.matchAll(new RegExp(re.source, "g"))];
  if (all.length !== 1) throw new Miss(`${name}: ${all.length} matches`);
  return all[0];
}

/** The one asset whose text matches `re` exactly once, or a Miss. */
function assetWith(a: Asar, re: RegExp, name: string): { path: string; text: string } {
  const found = [];
  for (const path of a.list(ASSETS)) {
    if (!path.endsWith(".js")) continue;
    const text = a.text(path);
    if (new RegExp(re.source, "g").test(text)) found.push({ path, text });
  }
  if (found.length !== 1) throw new Miss(`${name}: in ${found.length} web UI files`);
  return found[0];
}

// The notice's sentence, which the shim (update-notice.cjs) writes into the
// state: the web UI edits carry no wording of their own.
const NOTICE = (v: string) => `${v}.nixUpdate.summary`;
const SIDEBAR_HIDE = /if\(![\w$]+&&![\w$]+&&![\w$]+\)return null;let [\w$]+=[\w$]+\?[\w$]+:[\w$]+,[\w$]+=[\w$]+\?\.downloadPercent\?\?null/;
const SIDEBAR_RENDER = /if\(([\w$]+)\|\|([\w$]+)\|\|([\w$]+)\)\{let [\w$]+=[\w$]+\?[\w$]+:[\w$]+,[\w$]+=([\w$]+)\?\.downloadPercent\?\?null/;

/** Whether `source` parses as strict-mode JavaScript (without executing it). */
function parsesStrict(source: string): boolean {
  try {
    new Script(`"use strict";${source}`);
    return true;
  } catch {
    return false;
  }
}

/** Decodes JS `\uXXXX` and `\u{X...}` escapes so escaped identifiers cannot bypass checks. */
function decodeUnicodeEscapes(source: string): string {
  return source.replace(/\\u(?:\{([0-9a-fA-F]+)\}|([0-9a-fA-F]{4}))/g, (m, brace, quad) => {
    const cp = parseInt(brace ?? quad, 16);
    return cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
  });
}

/** The compiler-memoized sidebar renders the button and dialog separately. */
function patchMemoizedSidebar(text: string): string {
  const render = only(text, SIDEBAR_RENDER, "sidebar render");
  const [, renderA, renderB, renderC, state] = render;
  const start = text.lastIndexOf("function ", render.index!);
  const end = text.indexOf("function ", render.index!);
  if (start === -1) throw new Miss("sidebar render: not in a function");
  const component = text.slice(start, end === -1 ? text.length : end);
  const esc = escapeRegExp;
  // Anchor `run`, `driftRun`, `checking`, and the presentation destructuring
  // contiguously at the component's top level so an inner closure cannot spoof
  // `driftRun = run !== null` or scope `__t3nix` inside a nested block.
  const preamble = only(
    component,
    new RegExp(
      `,(?<run>${ID})=${ID}\\(\\),` +
      `(?<driftRun>${ID})=\\k<run>!==null,` +
      `(?<checking>${ID})=${ID}\\(\\{isAnimationLatched:${ID},isChecking:(?:${esc(state)}\\?\\.status|(?<updateStatus>${ID}))===\`checking\`\\|\\|${ID},prefersReducedMotion:${ID}\\}\\),` +
      `(?<binding>\\{iconStatus:(?<icon>${ID}),showUpdateDetails:(?<details>${ID}),showUpdateIconState:(?<highlight>${ID})\\}=${ID}\\(\\{action:(?<action>${ID}),showsEverything:(?<plan>${ID}),run:\\k<run>,isDownloading:${ID},showCheckIcon:\\k<checking>\\}\\),)`,
    ),
    "sidebar icon",
  );
  const preambleAt = preamble.index!;
  const renderRel = render.index! - start;
  const closeBrace = component.lastIndexOf("}");
  const insertAt = (at: number, snippet: string) => component.slice(0, at) + snippet + component.slice(at);
  const insertTwo = (a: number, snippetA: string, b: number, snippetB: string) =>
    component.slice(0, a) + snippetA + component.slice(a, b) + snippetB + component.slice(b);
  const replaceMatch = (a: number, b: number, snippet: string) =>
    component.slice(0, a) + snippet + component.slice(b);
  const replaceThenInsert = (a: number, b: number, snippetA: string, c: number, snippetB: string) =>
    component.slice(0, a) + snippetA + component.slice(b, c) + snippetB + component.slice(c);
  const probe = "__t3nixProbe";
  const injected = ["__t3nix", "__t3nixIcon", "__t3nixHighlight", probe];
  const isIdentifier = (name: string) => parsesStrict(`let ${name};`);
  // `name` is local to `component` if declaring `let <name>;` at the component's
  // top-level scope (or beside its own function declaration) produces a syntax error.
  const isLocal = (name: string) =>
    isIdentifier(name) &&
    (!parsesStrict(`{${component};let ${name};}`) ||
      !parsesStrict(`(${insertAt(renderRel, `let ${name};`)})`));
  if (
    closeBrace === -1 ||
    decodeUnicodeEscapes(component).includes("__t3nix") ||
    !parsesStrict(`(${component})`) ||
    !parsesStrict(`{${component}}`) ||
    injected.some((name) => isLocal(name))
  ) {
    throw new Miss("sidebar render: unexpected component");
  }
  // Prove via V8's parser (no execution) that `preambleAt` is inside a `let`/`const`
  // declarator list, `renderRel` is a top-level statement boundary of the component body,
  // and both share that exact top-level lexical scope.
  const topLevel =
    preambleAt < renderRel &&
    renderRel < closeBrace &&
    parsesStrict(`(${insertAt(preambleAt, `,${probe}=0`)})`) &&
    !parsesStrict(`(${insertAt(preambleAt, `,${probe}=0,${probe}=0`)})`) &&
    parsesStrict(`(${insertAt(renderRel, `let ${probe};`)})`) &&
    parsesStrict(`(${insertAt(closeBrace, `;let ${probe};`)})`) &&
    !parsesStrict(`(${insertTwo(renderRel, `let ${probe};`, closeBrace, `;let ${probe};`)})`) &&
    !parsesStrict(`(${insertTwo(preambleAt, `,${probe}=0`, renderRel, `let ${probe};`)})`);
  if (!topLevel) {
    throw new Miss("sidebar render: bindings not at component top level");
  }
  const decodedComponent = decodeUnicodeEscapes(component);
  // `re` once in the component, as a `let`/`const` declarator of the scope the
  // render check is in (the component's top level), before the render check,
  // rejecting any other plain assignment or `++`/`--` of that name (textually).
  const declared = (re: RegExp, ident: string, name: string) => {
    const m = only(component, re, name);
    const mStart = m.index!;
    const at = mStart + m[0].length;
    const splitStatement =
      `${component.slice(0, at)};let ${probe}=0;${component[at] === "," ? "let " : ""}${component.slice(at + 1)}`;
    const writes = [
      ...decodedComponent.matchAll(
        new RegExp(`(?<![\\w$.])${esc(ident)}\\s*(?:&&|\\|\\||\\?\\?|[+\\-*/%&|^]|<<|>>|>>>)?=(?![=>])`, "g"),
      ),
    ];
    const updates = new RegExp(`(?<![\\w$.])${esc(ident)}\\s*(?:\\+\\+|--)|(?:\\+\\+|--)\\s*${esc(ident)}(?![\\w$])`);
    if (
      at >= renderRel ||
      writes.length !== 1 ||
      updates.test(decodedComponent) ||
      !parsesStrict(`(${replaceMatch(mStart, at, `${probe}=0`)})`) ||
      parsesStrict(`(${replaceMatch(mStart, at, `${probe}=0,${probe}=0`)})`) ||
      !parsesStrict(`(${splitStatement})`) ||
      parsesStrict(`(${replaceThenInsert(mStart, at, `${probe}=0`, renderRel, `let ${probe};`)})`) ||
      // A parameter also clashes with a top-level `let`, but not with a `var`.
      parsesStrict(`(${replaceThenInsert(mStart, at, `${probe}=0`, renderRel, `var ${probe};`)})`)
    ) {
      throw new Miss(`${name}: not a binding at component top level`);
    }
    return at;
  };
  const { run, driftRun, checking, binding, icon, details, highlight, action, plan, updateStatus } = preamble.groups!;
  if (updateStatus !== undefined) {
    const at = declared(
      new RegExp(`(?<![\\w$.])${esc(updateStatus)}=${esc(state)}\\?\\.enabled\\?${esc(state)}\\.status:void 0(?=[,;])`),
      updateStatus,
      "sidebar update status",
    );
    if (at > preambleAt) throw new Miss("sidebar update status: declared after its use");
  }
  const bindingStart = preamble.index! + preamble[0].length - binding.length - 1;
  const bindingText = "," + binding;
  const ui = only(
    component.slice(preamble.index! + preamble[0].length),
    new RegExp(
      `^(?<tip>${ID})=!${esc(details)}&&!${esc(checking)}\\?(?<tipFn>${ID})\\(${esc(state)},(?<denial>${ID}),(?<messages>${ID})\\):null,` +
      `(?<title>${ID})=(?<titleValue>${esc(plan)}\\?(?<summary>${ID}\\.summary):.*?),` +
      `(?<disabled>${ID})=${esc(checking)}\\?!0:${esc(plan)}\\?!1:${esc(details)}\\?${ID}\\(${esc(state)}\\):!(?<canCheck>${ID})\\(${esc(state)}\\),` +
      `(?<blocked>${ID})=\\k<disabled>\\|\\|(?<busy>${ID})\\|\\|${esc(driftRun)},` +
      `(?<notes>${ID})=!${esc(driftRun)}&&${ID}\\(${esc(details)},${esc(state)}\\),`,
    ),
    "sidebar tooltip and click guard",
  );
  const { tip, tipFn, denial, messages, title, titleValue, summary, disabled, canCheck, blocked, busy, notes } = ui.groups!;
  // Newer nightlies open the dialog for additional cases beyond the displayed plan,
  // and may also refresh desktop updates when the desktop updater itself can check.
  // Identify that branch by its action while preserving upstream's predicate.
  const dialogRefresh =
    `(?:,${ID}\\(\\{quiet:!0\\}\\)\\.finally\\(\\(\\)=>\\k<source>\\(null\\)\\)` +
    `|;let (?<check>${ID})=\\k<bridge>&&${esc(action)}===\`none\`&&${esc(canCheck)}\\(${esc(state)}\\)\\?\\k<bridge>\\.checkForUpdate\\(\\):void 0;` +
    `Promise\\.allSettled\\(\\[\\k<check>,${ID}\\(\\{quiet:!0\\}\\)\\]\\)\\.then\\(\\(\\)=>\\k<source>\\(null\\)\\))`;
  const click = only(component, new RegExp(
    `(${ID})=async\\(\\)=>\\{let (?<bridge>${ID})=window\\.desktopBridge;if\\(${esc(blocked)}\\)return;` +
    `if\\(${ID}\\)\\{${ID}\\(!0\\),(?<source>${ID})\\(\`dialog\`\\)${dialogRefresh};return\\}` +
    `if\\(!\\k<bridge>\\|\\|!${esc(state)}\\)return;`,
  ), "sidebar click");
  only(component, new RegExp(`"aria-disabled":${esc(blocked)}\\|\\|void 0,.*?onClick:${esc(click[1])},`), "sidebar button");
  only(component, /\.checkForUpdate\(\)\.then\(/, "sidebar update check");
  const at = start + bindingStart;
  const renderAt = render.index!;
  const afterBindings = at + bindingText.length + ui[0].length;
  const clickAt = start + click.index!;
  if (afterBindings > renderAt || clickAt < afterBindings || clickAt + click[0].length > renderAt || component.includes("__t3nix")) {
    throw new Miss("sidebar render: unexpected component");
  }
  // Older nightlies render on `isElectron || plan || driftRun`; newer ones
  // gate the idle desktop button on `canShowIdleDesktopUpdate || showUpdateDetails || showCheckIcon`.
  const renderBindings = only(
    text.slice(afterBindings, renderAt),
    new RegExp(
      `let (?<dialog>${ID})=${ID}` +
      `(?:,(?<idleGuard>${ID})=(?<electron>${ID})&&` +
      `(?:${esc(state)}!==null|${esc(state)}\\?\\.enabled===!0&&\\(${esc(state)}\\.status===\`error\`\\|\\|(?<providerFailed>${ID})\\))` +
      `&&(?<idleReasonFn>${ID})\\(${esc(state)},${esc(denial)},${esc(messages)}\\)===null)?` +
      `,(?<button>${ID})=null;$`,
    ),
    "sidebar render bindings",
  );
  const { dialog, idleGuard, electron, idleReasonFn, providerFailed, button } = renderBindings.groups!;
  const matchesOldRender =
    idleGuard === undefined && isIdentifier(renderA) && !isLocal(renderA) && renderB === plan && renderC === driftRun;
  const matchesNewRender =
    idleGuard !== undefined &&
    electron !== undefined &&
    idleReasonFn !== undefined &&
    isIdentifier(electron) &&
    isIdentifier(idleReasonFn) &&
    !isLocal(electron) &&
    !isLocal(idleReasonFn) &&
    electron !== tipFn &&
    electron !== idleReasonFn &&
    idleReasonFn !== tipFn &&
    (providerFailed === undefined || (isLocal(providerFailed) && providerFailed !== idleGuard && providerFailed !== button)) &&
    renderA === idleGuard &&
    renderB === details &&
    renderC === checking;
  if (!matchesOldRender && !matchesNewRender) {
    throw new Miss("sidebar render: condition does not match bindings");
  }
  // When the tooltip helper is in the same bundle, its disabled-reason helper
  // must match `idleReasonFn` (e.g. both call `getDesktopUpdateDisabledReason`).
  if (idleReasonFn !== undefined) {
    const tipDef = text.match(
      new RegExp(`function ${esc(tipFn)}\\((${ID}),(${ID}),(${ID})=${ID}\\)\\{let (${ID})=(${ID})\\(\\1,\\2,\\3\\);return \\4\\?\\{title:${ID}\\(${ID}\\(\`Updates unavailable\`\\)\\)`),
    );
    if (tipDef && tipDef[5] !== idleReasonFn) {
      throw new Miss("sidebar render: idle guard helper does not match tooltip helper");
    }
  }
  const tail = component.slice(renderAt - start);
  const slot = (name: string) => `\\k<cache>\\[(?<${name}>\\d+)\\]`;
  const fragment = (manual: string) =>
    `(?<fragment>${ID});return (?<cache>${ID})\\[(?<dialogSlot>\\d+)\\]!==${esc(dialog)}\\|\\|${slot("buttonSlot")}!==${esc(button)}` +
    (manual && `\\|\\|${slot("manualSlot")}!==${manual}`) + `\\?\\(` +
    `\\k<fragment>=\\(0,(?<jsx>${ID})\\.jsxs\\)\\(\\k<jsx>\\.Fragment,\\{children:\\[${manual && `${manual},`}${esc(button)},${esc(dialog)}\\]\\}\\),` +
    `\\k<cache>\\[\\k<dialogSlot>\\]=${esc(dialog)},\\k<cache>\\[\\k<buttonSlot>\\]=${esc(button)},` +
    (manual && `\\k<cache>\\[\\k<manualSlot>\\]=${manual},`) +
    `\\k<cache>\\[(?<fragmentSlot>\\d+)\\]=\\k<fragment>\\):\\k<fragment>=\\k<cache>\\[\\k<fragmentSlot>\\],\\k<fragment>\\}\\s*$`;
  // Newer nightlies return a third child, before the button: the notice for an
  // install that updates by hand, shown only in the updater's `manual` status
  // (never a disabled updater's, which is every Nix install's).
  const manualNotice =
    `let (?<manual>${ID});(?<mc>${ID})\\[(?<m1>\\d+)\\]!==(?<manualVersion>${ID})\\|\\|\\k<mc>\\[(?<m2>\\d+)\\]!==${esc(run)}\\|\\|\\k<mc>\\[(?<m3>\\d+)\\]!==${esc(state)}\\?\\(` +
    `\\k<manual>=\\k<manualVersion>&&${esc(state)}&&!${esc(run)}\\?\\(0,${ID}\\.jsx\\)\\(${ID},\\{version:\\k<manualVersion>,channel:${esc(state)}\\.channel\\}\\):null,` +
    `\\k<mc>\\[\\k<m1>\\]=\\k<manualVersion>,\\k<mc>\\[\\k<m2>\\]=${esc(run)},\\k<mc>\\[\\k<m3>\\]=${esc(state)},` +
    `\\k<mc>\\[(?<m4>\\d+)\\]=\\k<manual>\\):\\k<manual>=\\k<mc>\\[\\k<m4>\\];`;
  const all = (source: string) => [...tail.matchAll(new RegExp(source, "g"))];
  const two = all(`let ${fragment("")}`);
  const three = all(`${manualNotice}let ${fragment("\\k<manual>")}`);
  if (two.length + three.length !== 1) throw new Miss(`sidebar fragment: ${two.length + three.length} matches`);
  for (const m of [...two, ...three]) {
    const g = m.groups!;
    const slots = [g.dialogSlot, g.buttonSlot, g.fragmentSlot, g.manualSlot, g.m1, g.m2, g.m3, g.m4].filter((x) => x !== undefined);
    if (new Set(slots).size !== slots.length || (g.mc !== undefined && g.mc !== g.cache)) {
      throw new Miss("sidebar fragment: cache slots");
    }
    if (g.manualVersion !== undefined) {
      declared(
        new RegExp(`(?<![\\w$.])${esc(g.manualVersion)}=${esc(state)}\\?\\.status===\`manual\`&&!${esc(denial)}\\?${esc(state)}\\.availableVersion:null(?=[,;])`),
        g.manualVersion,
        "sidebar manual update",
      );
    }
  }

  const notice = `${state}?.nixUpdate`;
  const iconBinding = bindingText
    .replace(`iconStatus:${icon},`, "iconStatus:__t3nixIcon,")
    .replace(`showUpdateIconState:${highlight}`, "showUpdateIconState:__t3nixHighlight");
  // Keep the compiler's original cache inputs (including the derived icon
  // status). The dialog is already mounted outside the button's condition.
  const insert = `,__t3nix=${notice}${iconBinding}` +
    `${icon}=__t3nix&&__t3nixIcon===\`idle\`?\`available\`:__t3nixIcon,` +
    `${highlight}=__t3nixHighlight||!!__t3nix&&!${checking},`;
  const presentation = ui[0]
    .replace(`${tip}=!${details}&&!${checking}?`, () => `${tip}=!__t3nix&&!${details}&&!${checking}?`)
    .replace(`${title}=${titleValue},`, () =>
      `${title}=__t3nix?(${plan}?${summary}+\`. \`:\`\`)+__t3nix.summary:(${titleValue}),`)
    .replace(`${blocked}=${disabled}||${busy}||${driftRun}`, () =>
      `${blocked}=${disabled}&&(!__t3nix||${checking})||${busy}||${driftRun}`)
    .replace(`${notes}=!${driftRun}&&`, () => `${notes}=!__t3nix&&!${driftRun}&&`);
  let middle = text.slice(afterBindings, renderAt);
  if (click.groups?.check) {
    // Keep opening upstream's dialog from calling desktop:update-check under Nix
    // even if upstream's eligibility helper changes for disabled desktop state.
    const checkInit = `;let ${click.groups.check}=`;
    const patchedClick = click[0].replace(checkInit, () => `${checkInit}!${state}?.nixManaged&&`);
    if (patchedClick === click[0]) throw new Miss("sidebar click: missing desktop refresh");
    const rel = clickAt - afterBindings;
    middle = middle.slice(0, rel) + patchedClick + middle.slice(rel + click[0].length);
  }
  const patchedComponent =
    component.slice(0, at - start) + insert + presentation + middle +
    "if(__t3nix||" + component.slice(renderAt - start + 3);
  if (!parsesStrict(`(${patchedComponent})`)) {
    throw new Miss("sidebar render: unexpected component");
  }
  return text.slice(0, start) + patchedComponent + text.slice(start + component.length);
}

/** The sidebar component (main-*.js): its new text. */
export function patchSidebar(text: string): string {
  if (SIDEBAR_RENDER.test(text)) {
    if (SIDEBAR_HIDE.test(text)) throw new Miss("sidebar: both render shapes match");
    return patchMemoizedSidebar(text);
  }
  // The button hides unless (upstream) desktop || plan || run. Now: a
  // notice || plan || run || upstream's update dialog open (it renders
  // below this return, so hiding mustn't unmount it).
  const hide = only(
    text,
    new RegExp(`if\\(!(${ID})&&!(${ID})&&!(${ID})\\)return null;let ${ID}=${ID}\\?${ID}:${ID},${ID}=(${ID})\\?\\.downloadPercent\\?\\?null`),
    "hide check",
  );
  const [, , plan, run, state] = hide;
  // Everything else in the same component: from its `function` to the next
  // (minified components have no inner function declarations), so a look-
  // alike elsewhere in the bundle is never edited.
  const start = text.lastIndexOf("function ", hide.index!);
  if (start === -1) throw new Miss("hide check: not in a function");
  const nextFn = text.indexOf("function ", hide.index!);
  const component = text.slice(start, nextFn === -1 ? text.length : nextFn);
  const at = hide.index! - start;
  const esc = escapeRegExp;
  const before = component.slice(0, at);
  // Its state and plan are the component's own bindings, and its click
  // checks upstream's state (the shim answers that check).
  for (const [what, name] of [["state", state], ["plan", plan]] as const) {
    if (!new RegExp(`[,;{]${esc(name)}=`).test(before)) throw new Miss(`hide check: its ${what} isn't the component's own`);
  }
  if (!/[\w$]\.checkForUpdate\(\)\.then\(/.test(component)) throw new Miss("click: the component doesn't check for updates");
  // Upstream's update dialog: its open state, a useState of the component
  // (declared before the check), and the dialog after it.
  const dialog = only(component.slice(at), new RegExp(`\\{open:(${ID}),onOpenChange:(${ID}),version:`), "update dialog");
  const [, open, setOpen] = dialog;
  const declared = new RegExp(`\\[${esc(open)},${esc(setOpen)}\\]=\\(0,${ID}\\.useState\\)\\(`);
  if (!declared.test(before)) throw new Miss("update dialog: its open state isn't the component's own");
  /** The single match of `re` in the component, at its offset in `text`. */
  const inComponent = (re: RegExp, name: string) => {
    const m = only(component, re, name);
    m.index! += start;
    return m;
  };
  // Disabled (not clickable) unless upstream says so; never with a notice.
  const guard = inComponent(new RegExp(`(${ID})=(${ID})\\?!0:(${ID})\\?!1:(${ID})\\?(${ID})\\((${ID})\\):!(${ID})\\(\\6\\)`), "click guard");
  if (guard[3] !== plan || guard[6] !== state) throw new Miss("click guard: other names than the hide check's");
  // The icon: upstream's "update available" look for a notice.
  const icon = only(
    text,
    new RegExp(
      `function (${ID})\\(\\{action:(${ID}),showsEverything:(${ID}),run:(${ID}),isDownloading:(${ID}),showCheckIcon:(${ID})\\}\\)\\{let (${ID})=\\2!==\`none\`\\|\\|\\3\\|\\|\\4!==null\\|\\|\\5;return\\{iconStatus:`,
    ),
    "icon helper",
  );
  const [iconHead, iconFn, , , , , checking, shows] = icon;
  const bodyStart = icon.index! + iconHead.length;
  const bodyEnd = text.indexOf("}}", bodyStart) + 2;
  let body = text.slice(bodyStart, bodyEnd);
  if (count(body, "===`download`?`available`:`idle`") !== 1) throw new Miss("icon helper: its `available` branch");
  body = body.replace("===`download`?`available`:`idle`", "===`download`||__t3nix?`available`:`idle`");
  const stateEnd = `showUpdateIconState:${shows}&&!${checking}}}`;
  if (!body.endsWith(stateEnd)) throw new Miss("icon helper: its showUpdateIconState");
  body = body.slice(0, -stateEnd.length) + `showUpdateIconState:(${shows}||__t3nix)&&!${checking}}}`;
  const head = iconHead.replace(`showCheckIcon:${checking}})`, `showCheckIcon:${checking},__t3nix})`);
  const call = inComponent(
    new RegExp(`(?<![\\w$])${esc(iconFn)}\\(\\{action:${ID},showsEverything:(${ID}),run:${ID},isDownloading:${ID},showCheckIcon:${ID}\\}\\)`),
    "icon helper's call",
  );
  if (call[1] !== plan) throw new Miss("icon helper's call: other names than the hide check's");
  // Upstream's plan (a provider installed outside Nix, a self-updating
  // server) keeps its tooltip, with the notice after it: "Update 1 provider.
  // T3 Code <v> is now available. Update t3code-nix and rebuild …".
  const summary = inComponent(new RegExp(`(${ID})=(${ID})\\?(${ID})\\.summary:`), "summary tooltip");
  if (summary[2] !== plan) throw new Miss("summary tooltip: other names than the hide check's");

  // Apply from the end, so earlier offsets stay valid.
  const edits = [
    { at: hide.index!, len: hide[0].indexOf("let "), to: `if(!${state}?.nixUpdate&&!${plan}&&!${run}&&!${open})return null;` },
    { at: guard.index!, len: guard[0].length, to: `${guard[0]}&&!${state}?.nixUpdate` },
    { at: icon.index!, len: bodyEnd - icon.index!, to: head + body },
    { at: call.index!, len: call[0].length, to: `${call[0].slice(0, -2)},__t3nix:!!${state}?.nixUpdate})` },
    {
      at: summary.index!,
      len: summary[0].length,
      to: `${summary[1]}=${plan}?${summary[3]}.summary+(${state}?.nixUpdate?\`. \`+${NOTICE(state)}:\`\`):`,
    },
  ].sort((x, y) => y.at - x.at);
  for (let i = 1; i < edits.length; i++) {
    if (edits[i].at + edits[i].len > edits[i - 1].at) throw new Miss("sidebar edits overlap");
  }
  let out = text;
  for (const e of edits) out = out.slice(0, e.at) + e.to + out.slice(e.at + e.len);
  return out;
}

/** The update tooltip helper (desktopUpdate.logic-*.js): its new text. */
export function patchTooltip(text: string): string {
  const tip = only(
    text,
    new RegExp(
      `function (${ID})\\((${ID}),(${ID}),(${ID})=(${ID})\\)\\{let (${ID})=(${ID})\\(\\2,\\3,\\4\\);return \\6\\?\\{title:${ID}\\(${ID}\\(\`Updates unavailable\`\\)\\)`,
    ),
    "tooltip helper",
  );
  const state = tip[2];
  const at = tip.index! + tip[0].indexOf("{let ") + 1;
  return text.slice(0, at) + `if(${state}?.nixUpdate)return{title:\`Update available\`,detail:${NOTICE(state)}};` + text.slice(at);
}

/** Applies the notice group to `a` (main.cjs given as text), all or nothing:
 * the new main.cjs text, or a Miss. */
export function applyNotice(a: Asar, main: string, shim: Buffer): string {
  // The update IPC channels the shim hooks (update-notice.cjs), as upstream
  // names them: renamed, the shim would see nothing.
  for (const line of [
    'const UPDATE_STATE_CHANNEL = "desktop:update-state";',
    'const UPDATE_GET_STATE_CHANNEL = "desktop:update-get-state";',
    'const UPDATE_CHECK_CHANNEL = "desktop:update-check";',
  ]) {
    const n = count(main, line);
    if (n !== 1) throw new Miss(`update channels: ${n} matches of ${line}`);
  }
  const menu = around(main, "main.cjs", "menu hook", "const handleCheckForUpdatesMenuClick = gen(function* () {", "\n\tif (globalThis.__t3codeNixUpdateNotice?.menu()) return;", "after");
  const policy = around(menu, "main.cjs", "policy hook", "\tconst policy = yield* DesktopUpdatePolicy;\n", "\tglobalThis.__t3codeNixUpdateNotice?.policy(policy);\n", "after");
  const boot = around(a.text(BOOT), "boot.cjs", "shim require", 'require("./compileCache.cjs");', 'require("./nix-update-notice.cjs");\n', "before");
  const sidebar = assetWith(a, new RegExp(`${SIDEBAR_HIDE.source}|${SIDEBAR_RENDER.source}`), "hide check");
  const sidebarText = patchSidebar(sidebar.text);
  const logic = assetWith(a, /\?\{title:[\w$]+\([\w$]+\(`Updates unavailable`\)\)/, "tooltip helper");
  // One file for both (a bundler that folds them together): both edits on it.
  const same = logic.path === sidebar.path;
  const logicText = patchTooltip(same ? sidebarText : logic.text);
  if (a.entry(SHIM)) throw new Miss(`${SHIM} is already in the archive`);
  // Everything matched: only now is the archive changed.
  a.set(BOOT, boot);
  if (!same) a.set(sidebar.path, sidebarText);
  a.set(logic.path, logicText);
  a.add(SHIM, shim);
  return policy;
}

export function patch(asarPath: string, oldText: string, newText: string, markerPath: string, shimPath?: string): string {
  const bytes = readFileSync(asarPath);
  const a = new Asar(bytes);
  let main = swapReason(bytes, a.text(MAIN), oldText, newText);
  let marker = "off: no shim given";
  if (shimPath !== undefined) {
    const shim = readFileSync(shimPath);
    try {
      // Changes `a` only when every edit of the group matched.
      main = applyNotice(a, main, shim);
      marker = "on";
    } catch (e) {
      // A file it needs gone, unpacked or unreadable (an AsarError) is a
      // release it doesn't fit, too.
      if (!(e instanceof Miss || e instanceof AsarError)) throw e;
      marker = `off: ${e.message}`;
    }
  }
  a.set(MAIN, main);
  a.write(asarPath);
  writeFileSync(markerPath, `${marker}\n`);
  return marker;
}

if (import.meta.main) {
  const [asarPath, oldText, newText, markerPath, shimPath] = process.argv.slice(2);
  if (markerPath === undefined || oldText === "") {
    console.error("usage: asar-patch.ts <app.asar> <old reason> <new reason> <marker> [<shim.cjs>]");
    process.exit(2);
  }
  try {
    const marker = patch(asarPath, oldText, newText, markerPath, shimPath);
    if (marker !== "on") console.error(`warning: asar-patch: ${asarPath}: the update notice is ${marker}`);
  } catch (e) {
    if (!(e instanceof AsarError)) throw e;
    console.error(`asar-patch: ${asarPath}: ${e.message}`);
    process.exit(1);
  }
}
