// Patches the T3 Code desktop app's app.asar, in place:
//
//   node asar-patch.ts <app.asar> <old reason> <new reason>
//
// Upstream's sentence for why its updates are off, returned as a string in
// apps/desktop/dist-electron/main.cjs, becomes ours. It must appear exactly
// once in the whole archive, in that file, as a double-quoted string right
// after `return `, ending the statement. If not, this fails and writes
// nothing. The changed file is appended after the archive's data
// (scripts/lib/asar.ts).
import { readFileSync } from "node:fs";
import { Asar, AsarError } from "./lib/asar.ts";

const MAIN = "apps/desktop/dist-electron/main.cjs";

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

export function patch(asarPath: string, oldText: string, newText: string): void {
  const bytes = readFileSync(asarPath);
  const a = new Asar(bytes);
  const main = swapReason(bytes, a.text(MAIN), oldText, newText);
  a.set(MAIN, main);
  a.write(asarPath);
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  if (args.length !== 3 || args[1] === "") {
    console.error("usage: asar-patch.ts <app.asar> <old reason> <new reason>");
    process.exit(2);
  }
  const [asarPath, oldText, newText] = args;
  try {
    patch(asarPath, oldText, newText);
  } catch (e) {
    if (!(e instanceof AsarError)) throw e;
    console.error(`asar-patch: ${asarPath}: ${e.message}`);
    process.exit(1);
  }
}
