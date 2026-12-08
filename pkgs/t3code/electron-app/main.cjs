// Bootstrapper inside the shared t3code-electron runtime (electron.nix).
//
// Electron resolves `resources/` next to `/proc/self/exe`, so when the slimmed
// nixpkgs Electron lives in its own store path, this tiny `resources/app/`
// redirects startup to the app's `T3CODE_NIX_RESOURCES` folder (set by
// desktop.nix's wrapper) before upstream's main runs:
//   - strips T3CODE_NIX_RESOURCES from process.env (so the backend, terminals
//     and agent shells don't inherit it) and restores it on app.relaunch();
//   - redefines process.resourcesPath to point at the app's resources/;
//   - mirrors Electron's own packaged startup (version, name, desktopName,
//     v8Flags, appPath) without calling app.getPath("userData") early;
//   - requires the app's CJS entrypoint inside app.asar synchronously.
"use strict";

const nodeFs = require("node:fs");
const nodePath = require("node:path");
const nodeV8 = require("node:v8");

const VAR = "T3CODE_NIX_RESOURCES";

/** Electron's default desktop-entry name from a package name (lib/browser/desktop-name.ts). */
function defaultDesktopName(name, execBase) {
  const slug =
    typeof name === "string"
      ? name
          .normalize("NFKD")
          .replace(/\p{M}/gu, "")
          .toLowerCase()
          .replace(/[^a-z0-9]+/g, "-")
          .replace(/^-+|-+$/g, "")
      : "";
  return slug ? `${slug}.desktop` : `${execBase}.desktop`;
}

/**
 * Boot the packaged T3 Code app from `proc.env.T3CODE_NIX_RESOURCES`.
 * Returns true if the entrypoint was loaded, false if startup aborted.
 */
function boot({
  electron,
  proc = process,
  fs = nodeFs,
  path = nodePath,
  v8 = nodeV8,
  load = require,
  log = (...a) => console.error("[t3code-electron]", ...a),
}) {
  const { app } = electron;
  const raw = proc.env?.[VAR];
  const resources = typeof raw === "string" ? raw : "";

  if (!resources || !path.isAbsolute(resources)) {
    log(
      `${VAR} must be an absolute path to T3 Code's resources/ directory; start T3 Code through its wrapper (bin/t3code), not libexec/electron/t3code directly.`,
    );
    app.exit(1);
    return false;
  }

  delete proc.env[VAR];
  if (typeof app.relaunch === "function") {
    const relaunch = app.relaunch.bind(app);
    app.relaunch = (...args) => {
      proc.env[VAR] = resources;
      try {
        return relaunch(...args);
      } finally {
        delete proc.env[VAR];
      }
    };
  }

  Object.defineProperty(proc, "resourcesPath", {
    value: resources,
    enumerable: true,
    configurable: true,
  });

  const asar = path.join(resources, "app.asar");
  let pkg;
  try {
    pkg = JSON.parse(fs.readFileSync(path.join(asar, "package.json"), "utf8"));
  } catch (e) {
    log(`failed to read ${path.join(asar, "package.json")}: ${e?.message ?? e}`);
    app.exit(1);
    return false;
  }

  if (pkg.version) app.setVersion(pkg.version);
  const rawName = pkg.productName || pkg.name;
  const appName = typeof rawName === "string" ? rawName.trim() : "";
  if (appName) app.name = appName;
  if (typeof app.setDesktopName === "function") {
    const execBase = path.basename(proc.execPath || "t3code");
    app.setDesktopName(pkg.desktopName || defaultDesktopName(appName || app.name, execBase));
  }
  if (pkg.v8Flags) v8.setFlagsFromString(pkg.v8Flags);
  app.setAppPath(asar);

  const main = pkg.main || "index.js";
  if (/\.mjs$/i.test(main) || (pkg.type === "module" && !/\.cjs$/i.test(main))) {
    log(
      `unsupported ESM entrypoint in ${path.join(asar, "package.json")} (type=${String(pkg.type)}, main=${main}): synchronous CJS loading is required before Electron's ready event`,
    );
    app.exit(1);
    return false;
  }

  load(path.join(asar, main));
  return true;
}

module.exports = {
  boot,
  defaultDesktopName,
  VAR,
};

if (process.versions.electron && process.type === "browser") {
  boot({ electron: require("electron"), proc: process });
}
