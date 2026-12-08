// The split Electron runtime's bootstrapper (pkgs/t3code/electron-app/main.cjs).
// Run: node --test tests/*.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import path from "node:path";

const require = createRequire(import.meta.url);
const bootstrap = require("../pkgs/t3code/electron-app/main.cjs");

interface FakeState {
  exits: number[];
  versions: string[];
  desktopNames: string[];
  appPaths: string[];
  v8Flags: string[];
  loaded: string[];
  logs: string[];
  relaunched: { args: unknown[]; env: Record<string, string | undefined> }[];
  getPathCalls: string[];
}

function harness(opts: {
  env?: Record<string, string | undefined>;
  pkg?: Record<string, unknown> | Error;
  execPath?: string;
} = {}) {
  const state: FakeState = {
    exits: [],
    versions: [],
    desktopNames: [],
    appPaths: [],
    v8Flags: [],
    loaded: [],
    logs: [],
    relaunched: [],
    getPathCalls: [],
  };
  const proc: { env: Record<string, string | undefined>; execPath: string; resourcesPath?: string } = {
    env: { ...(opts.env ?? {}) },
    execPath: opts.execPath ?? "/nix/store/rt-t3code-electron-44.11.5/libexec/electron/t3code",
  };
  Object.defineProperty(proc, "resourcesPath", {
    value: "/nix/store/rt-t3code-electron-44.11.5/libexec/electron/resources",
    writable: false,
    enumerable: true,
    configurable: true,
  });
  const app: any = {
    name: "t3code",
    exit: (code: number) => state.exits.push(code),
    setVersion: (v: string) => state.versions.push(v),
    setDesktopName: (n: string) => state.desktopNames.push(n),
    setAppPath: (p: string) => state.appPaths.push(p),
    getPath: (k: string) => {
      state.getPathCalls.push(k);
      return `/unexpected/${k}`;
    },
    relaunch: (...args: unknown[]) => state.relaunched.push({ args, env: { ...proc.env } }),
  };
  const fs = {
    readFileSync: (file: string) => {
      if (opts.pkg instanceof Error) throw opts.pkg;
      assert.equal(file, path.join(opts.env!.T3CODE_NIX_RESOURCES!, "app.asar", "package.json"));
      return JSON.stringify(opts.pkg ?? { name: "t3code", version: "0.1.15", main: "apps/desktop/dist-electron/boot.cjs" });
    },
  };
  const v8 = { setFlagsFromString: (f: string) => state.v8Flags.push(f) };
  const ok = bootstrap.boot({
    electron: { app },
    proc,
    fs,
    path,
    v8,
    load: (target: string) => state.loaded.push(target),
    log: (...parts: unknown[]) => state.logs.push(parts.join(" ")),
  });
  return { ok, state, app, proc };
}

test("electron-app: redirects resourcesPath, mirrors Electron startup, strips env and restores on relaunch", () => {
  const resources = "/nix/store/app-t3code-unwrapped-0.1.15/libexec/t3code/resources";
  const { ok, state, app, proc } = harness({
    env: { T3CODE_NIX_RESOURCES: resources, KEEP: "1" },
    pkg: { name: "t3code", version: "0.1.15", main: "apps/desktop/dist-electron/boot.cjs", v8Flags: "--max-old-space-size=4096" },
  });
  assert.equal(ok, true);
  assert.deepEqual(state.exits, []);
  assert.equal(proc.resourcesPath, resources);
  assert.deepEqual(proc.env, { KEEP: "1" }, "T3CODE_NIX_RESOURCES is stripped from child environments");
  assert.deepEqual(state.versions, ["0.1.15"]);
  assert.equal(app.name, "t3code");
  assert.deepEqual(state.desktopNames, ["t3code.desktop"]);
  assert.deepEqual(state.v8Flags, ["--max-old-space-size=4096"]);
  assert.deepEqual(state.appPaths, [`${resources}/app.asar`]);
  assert.deepEqual(state.loaded, [`${resources}/app.asar/apps/desktop/dist-electron/boot.cjs`]);
  assert.deepEqual(state.getPathCalls, [], "never touches app.getPath (userData stays lazy)");

  app.relaunch({ execPath: proc.execPath, args: ["--flag"] });
  assert.deepEqual(state.relaunched, [
    { args: [{ execPath: proc.execPath, args: ["--flag"] }], env: { KEEP: "1", T3CODE_NIX_RESOURCES: resources } },
  ]);
  assert.deepEqual(proc.env, { KEEP: "1" }, "T3CODE_NIX_RESOURCES is removed again after relaunch()");
});

test("electron-app: productName and desktopName override name defaults, and .cjs stays CJS under type=module", () => {
  const resources = "/nix/store/app/libexec/t3code/resources";
  const { ok, state, app } = harness({
    env: { T3CODE_NIX_RESOURCES: resources },
    pkg: { name: "t3code", productName: " T3 Code (Beta) ", desktopName: "com.t3tools.T3Code.desktop", version: "0.1.16" },
  });
  assert.equal(ok, true);
  assert.equal(app.name, "T3 Code (Beta)");
  assert.deepEqual(state.desktopNames, ["com.t3tools.T3Code.desktop"]);
  assert.deepEqual(state.loaded, [`${resources}/app.asar/index.js`]);

  const cjsInEsm = harness({
    env: { T3CODE_NIX_RESOURCES: resources },
    pkg: { name: "t3code", type: "module", main: "apps/desktop/dist-electron/boot.cjs", version: "0.1.16" },
  });
  assert.equal(cjsInEsm.ok, true);
  assert.deepEqual(cjsInEsm.state.exits, []);
  assert.deepEqual(cjsInEsm.state.loaded, [`${resources}/app.asar/apps/desktop/dist-electron/boot.cjs`]);
});

test("electron-app: unset or relative T3CODE_NIX_RESOURCES exits 1 with a clear message", () => {
  for (const env of [{}, { T3CODE_NIX_RESOURCES: "" }, { T3CODE_NIX_RESOURCES: "relative/resources" }]) {
    const { ok, state } = harness({ env });
    assert.equal(ok, false);
    assert.deepEqual(state.exits, [1]);
    assert.deepEqual(state.loaded, []);
    assert.match(state.logs[0] ?? "", /T3CODE_NIX_RESOURCES/);
    assert.match(state.logs[0] ?? "", /bin\/t3code/);
  }
});

test("electron-app: refuses ESM entrypoints so ready cannot fire before main registers listeners", () => {
  const resources = "/nix/store/app/libexec/t3code/resources";
  for (const pkg of [
    { name: "t3code", type: "module", main: "boot.js" },
    { name: "t3code", main: "apps/desktop/dist-electron/boot.mjs" },
  ]) {
    const { ok, state } = harness({ env: { T3CODE_NIX_RESOURCES: resources }, pkg });
    assert.equal(ok, false);
    assert.deepEqual(state.exits, [1]);
    assert.deepEqual(state.loaded, []);
    assert.match(state.logs[0] ?? "", /unsupported ESM entrypoint/);
  }
});

test("electron-app: unreadable app.asar package.json exits 1", () => {
  const resources = "/nix/store/app/libexec/t3code/resources";
  const { ok, state } = harness({ env: { T3CODE_NIX_RESOURCES: resources }, pkg: new Error("ENOENT") });
  assert.equal(ok, false);
  assert.deepEqual(state.exits, [1]);
  assert.deepEqual(state.loaded, []);
  assert.match(state.logs[0] ?? "", /ENOENT/);
});
