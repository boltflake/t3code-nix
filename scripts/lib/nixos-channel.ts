// NixOS release channels, for the nixpkgs-stable pin (scripts/update.ts).
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { channelUrl, isReleased, nextRelease } from "../../shared/sources.ts";
import { fail, getText, ROOT, UA } from "./util.ts";

export { nextRelease };
const NIX_TIMEOUT_MS = 5 * 60_000;
const run = promisify(execFile);
const tarball = (rev: string) => `https://github.com/NixOS/nixpkgs/archive/${rev}.tar.gz`;

/** The network and Nix; tests replace them. */
export const io = {
  /** The channel's current nixpkgs revision. */
  async rev(channel: string): Promise<string> {
    const rev = (await getText(`${channelUrl(channel)}/git-revision`)).trim();
    if (!/^[0-9a-f]{40}$/.test(rev)) fail(`${channel}: git-revision is ${JSON.stringify(rev.slice(0, 60))}`);
    return rev;
  },
  /** Is the release channel out (its redirect target has no "beta")? A 404
   * is "not yet"; anything else unexpected is an error. */
  async released(channel: string): Promise<boolean> {
    const res = await fetch(channelUrl(channel), { method: "HEAD", redirect: "manual", headers: { "User-Agent": UA }, signal: AbortSignal.timeout(30_000) });
    if (res.status === 404) return false;
    const to = res.headers.get("location");
    if (res.status < 300 || res.status >= 400 || !to) fail(`${channel}: HTTP ${res.status} without a redirect`);
    return isReleased(res.status, to);
  },
  /** The narHash of the revision's source tree, as fetchTarball checks it. */
  async prefetch(rev: string, timeout = NIX_TIMEOUT_MS): Promise<string> {
    const { stdout } = await run("nix", ["flake", "prefetch", "--json", tarball(rev)], { cwd: ROOT, timeout, maxBuffer: 16 << 20 });
    const hash = JSON.parse(stdout)?.hash;
    if (typeof hash !== "string" || !hash.startsWith("sha256-")) fail(`nix flake prefetch gave no hash for ${rev}`);
    return hash;
  },
};

/** The newest released stable channel, from `start` on. */
export async function newestStable(start: string): Promise<string> {
  let channel = start;
  for (let i = 0; i < 4; i++) {
    const next = nextRelease(channel);
    if (!(await io.released(next))) break;
    channel = next;
  }
  return channel;
}
