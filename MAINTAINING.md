# Maintaining t3code-nix

Notes for whoever runs this flake: setting it up, the issues it opens, and the rules for changing it. For using it, see the [README](README.md).

## Setting up, once

**The release watcher.** It runs on Cloudflare (`watcher/`), and
`deploy-watcher.yml` deploys it on every change to `watcher/` or `shared/`
on `main`. When a deploy never reports healthy, that workflow rolls back to
the previous version, but only if the live version is still the one it
deployed; otherwise it leaves the check to you. So the first deploy is by
hand, from a checkout of `main`. The workflow's API token can edit only this
Worker and so can't create it: the first deploy signs in with
`wrangler login` (in a browser) instead. Create the Worker's KV namespace
first (in the Cloudflare dashboard, or with `wrangler kv namespace create`),
and put its ID and your account ID in place of the placeholders:

```sh
cd watcher
sed -i "s/KV_NAMESPACE_ID/your-kv-namespace-id/" wrangler.jsonc  # don't commit this
export CLOUDFLARE_ACCOUNT_ID=your-account-id
nix shell --inputs-from .. nixpkgs#wrangler -c sh -c '
  wrangler login
  wrangler deploy
  wrangler secret put GITHUB_TOKEN
  wrangler secret put HEALTH_TOKEN'
git checkout wrangler.jsonc
```

`GITHUB_TOKEN` is a fine-grained token for this repository only, with
Actions read and write (for `workflow_dispatch`: the update run on each
new version, and `pages.yml` and `health.yml` about hourly, since GitHub's
own schedule drops runs; those ride on the watcher's existing KV writes and
add none) and a one-year expiry;
`HEALTH_TOKEN` is any long random string. Then set, in the repository:

- the secret `WATCHER_HEALTH_TOKEN` to the same `HEALTH_TOKEN`;
- the variable `WATCHER_URL` to the `workers.dev` address `wrangler deploy`
  printed;
- the variables `CLOUDFLARE_ACCOUNT_ID` and `WATCHER_KV_ID` (the KV
  namespace ID), and the secret `CLOUDFLARE_API_TOKEN`, a token that can
  edit only this Worker.

Check it with
`curl -H "Authorization: Bearer <HEALTH_TOKEN>" <WATCHER_URL>/health`. From
then on the workflow deploys; it skips until all three variables are set.

**Turning updates on.** Update runs are real only once the repository
variable `UPDATES` is `true`; until then the hourly backstop dispatches
nothing and opens no issues, and a dispatched run (the watcher's, say) stops
before reading upstream. A dry run (`dry_run`) works either way. The status
page deploys only once the variable `PAGES` is `true`, with the repository's
Pages source set to "GitHub Actions". Scoped Dependabot action bumps land
automatically only once the variable `AUTOMERGE` is `true`, **Allow rebase
merging** is enabled in the repository settings, and `main`'s ruleset enforces
up-to-date `tested` checks (`strict_required_status_checks_policy: true`).

**The binary cache.** The update run's cache job runs only once the
variable `CACHIX_CACHE` (the cache's name) is set, and needs the secret
`CACHIX_AUTH_TOKEN` to push. `ci/cache-allowlist.json` lists the cached
latest-channel free packages (`t3code`, `t3`, `t3code-unwrapped`,
`t3-unwrapped`, `codex`, `fx`, `opencode`, `pi`). When
`t3code-unwrapped` runs on nixpkgs' Electron, its split
`t3code-electron-<version>` runtime (`pkgs/t3code/electron.nix`, exposed
only as `passthru.electronRuntime` and not as a top-level package) is pushed
automatically through `t3code-unwrapped`'s closure and verified in
`manifest-*.json` alongside the allowlisted packages. Because its derivation
name tracks nixpkgs' Electron version rather than a pin in `versions/`,
`OWN_BUILDS` in `scripts/lib/nixcache.ts` recognizes `t3code-electron-X.Y.Z`
as one of our own builds during nixpkgs bumps (while still checking that its
`electron_N-bin` input is on `cache.nixos.org`). The cache job runs only when
a publish changes an allowlisted package (or `nixpkgs`, or the latest channel's
Electron fallback) or when a per-system cache failure issue (`update-failed` or
`nondeterministic`) is open; nightly-only, unfree-only, and `nixpkgs-stable`
publishes skip it. If the job fails for a
system, an `update-failed: all (<system>)` issue stays open until a later
publish pushes that system's packages; re-running the run's failed jobs
pushes them sooner.

**Security settings.** Turn on, in the repository's Settings under "Advanced
Security": secret scanning with push protection, private vulnerability
reporting (SECURITY.md's link), and CodeQL's default setup for
JavaScript/TypeScript only. Its Actions language is left off: zizmor, in the
unit check, already lints the workflows and fails the change.

## When an issue opens

The update runs, the hourly health check and the weekly tooling check
(`tooling.yml`) open issues and close them by themselves; every kind is
listed in `PROBLEMS` in `scripts/ci/issues.ts`. Closed issues stay closed as
history — a recurrence opens a new issue. Open issues receive no daily
reminder comments; an issue is updated only when its details change or when
it closes. Transient upstream errors (HTTP 5xx, 429, network errors, and
timeouts) are logged as run-summary `note` observations instead of opening
`resolve-failed` issues; 4xx errors and malformed replies still open
`resolve-failed`, and the hourly `update-lag` check alerts if a new upstream
release stays unlanded for over an hour. These six need explaining:

| Issue | What it means | What to do | It closes when |
| --- | --- | --- | --- |
| `bump-waiting` | nixpkgs or the NixOS stable pin hasn't moved on `main` for 14 days | Read what it names | The pin moves on `main` |
| `downgrade` | Upstream pulled a release, and `main` followed it back | Nothing; it blocks no update | That pin is back at the pulled version or higher |
| `integrity` | A pin's file changed without a new version | Nothing when the vendor's checksum vouches for the new file, which is then pinned; for grok, which publishes none, check the file, then re-pin it | `main` pins the new file |
| `watcher-auth` | The watcher's GitHub token was refused: reading GitHub, dispatching the update run, or starting `pages.yml` or `health.yml` (opened by the hourly health check) | Rotate the token | Three health checks in a row find the watcher healthy |
| `watcher-stalled` | `/health` didn't answer, either cron key's state wasn't saved in the last 30 minutes, or a source, the update dispatch, or the hourly start of `pages.yml` or `health.yml` has failed for over 6 hours (a disabled `pages.yml` shows here after 6 hours; a disabled `health.yml` can't report itself, and once the update run re-enables it, the next successful send can clear the error before health reads it. After a rollback to a watcher version without the hourly starts, a start error saved before it stays in `/health` until the next deploy) | Look at the watcher (`/health`, the Worker's logs) | Three health checks in a row find the watcher healthy |
| `tooling-outdated` | The CI's own tooling has a newer version that nothing else updates (weekly): a GitHub Ubuntu runner image, a Node LTS line, or the pinned actionlint knowing the labels `.github/actionlint.yaml` names | Do what it says, as an ordinary change | The weekly check finds it current |

**`bump-waiting`.** The nixpkgs bump and the NixOS stable pin
(`versions/nixpkgs-stable.json`) each wait while cache.nixos.org doesn't
have their builds yet (including the NixOS-stable checks and their runner
smoke tools for `versions/nixpkgs-stable.json`). The nixpkgs bump also waits
while the packages don't evaluate at the new revision, and the NixOS stable
pin while its packages, checks or smoke tools don't. The nixpkgs issue names
the builds that aren't on cache.nixos.org yet (held up by a Hydra failure,
say, or an aarch64 build that's behind), or says the cache couldn't be
checked; the NixOS stable pin's gives only the first line of its reason
(that the move waits for the cache, or why it couldn't look). Each run's
summary has the details.

**`downgrade`.** When upstream pulls a release (deletes it, or marks it a
draft or prerelease again), `main` follows its pointer back to the earlier
version, after the usual tests. Each pin that moved back gets its own
issue, titled with the pulled version, so a pull on T3 Code's latest
channel opens two (the app and the CLI). A move between two versions with
the same numbers and different suffixes (two nightlies of one version,
say) can't be ordered, so it opens no issue.

**`integrity`.** grok publishes no checksum, so when its file changes
without a new version, the updater keeps the old pin. After checking the
new file, re-pin it on a branch with `node scripts/pin.ts vendor grok` and
land it like any change.

**A T3 Code release fails to build in `asar-patch`.** The desktop app's
build swaps upstream's reason for its updates being off ("Automatic updates
are disabled by the T3CODE_DISABLE_AUTO_UPDATE setting.") for ours, in
`app.asar` (`scripts/asar-patch.ts`). When upstream rewords that sentence,
or moves or wraps it (in a translation call, say), the build fails with
`asar-patch: … expected the text exactly once` (or `… main.cjs isn't a
file packed in the archive`, when that file is gone). Find the new
sentence in upstream's `apps/desktop/src/updates/DesktopUpdates.ts` and put
it in `pkgs/t3code/desktop.nix`. If it is no longer a plain returned
string, change `swapReason` in `scripts/asar-patch.ts` to match, or drop
the swap.

**`watcher-auth`.** Make a new GitHub token the same way as the first one.
Then, in `watcher/` with `CLOUDFLARE_ACCOUNT_ID` set, run
`nix shell --inputs-from .. nixpkgs#wrangler -c wrangler secret put GITHUB_TOKEN`
(after `wrangler login`, or with `CLOUDFLARE_API_TOKEN` set to the
workflow's token).

**GitHub's Latest marker on the wrong release.** A release made by hand on
a tag that isn't `t3code-v*` takes GitHub's Latest marker unless "Set as
the latest release" is unticked, and the update runs leave it there. To
hand the marker back, tick "Set as the latest release" on any `t3code-v*`
release; the next update run moves it to the version `main` pins.
Unticking it on the wrong release doesn't work: GitHub keeps the marker
there.

## Making changes

`nix develop` opens a shell with the tools the `unit`, `nix-format` and
`nix-lint` checks use. In it, from the repository's root:

```sh
node --test --test-timeout=120000 tests/*.test.ts
actionlint -config-file .github/actionlint.yaml
zizmor --offline --config .github/zizmor.yml .github
statix check --config statix.toml . && deadnix --fail --hidden .
nix fmt
```

The checks themselves, the type check included, run with
`nix build .#checks.x86_64-linux.unit` (or `typecheck`, and so on).

Merging a change to `main` dispatches `update.yml` immediately (`landed.yml`)
instead of waiting for the hourly run (queuing behind any active run in the
`update` concurrency group, and retrying held updates when nothing else is new
upstream). If `main` moves before `narrow-plan` checks a failing run, that run
skips narrowing; later movement still drops stale base verdicts and retries on
the new `main` in `reconcile`.

**Dependabot action bumps.** Dependabot groups minor and patch bumps of the
four actions branch CI exercises (`actions/checkout`, `actions/setup-node`,
`actions/upload-artifact`, `actions/download-artifact`) under `tested`, and
leaves major bumps, `cachix/*`, and the GitHub Pages actions in `actions`.
Once `ci` passes on a Dependabot branch and `AUTOMERGE` is `true`,
`automerge.yml` runs `main`'s copy of `scripts/ci/automerge.ts` to verify the
PR, verified Dependabot commit, passing `tested` status, `main`'s strict
up-to-date `tested` branch rule, `main` still at the commit's parent, every
incoming SHA actually exercised by `ci.yml` (and `.github/actions/setup` for
`actions/setup-node`), line-by-line pinned minor/patch bumps, and upstream tag
SHAs, then rebase-merges it onto the verified parent and,
when `UPDATES` is `true`, dispatches `update.yml` (since a `GITHUB_TOKEN`
merge does not trigger `landed.yml`). Anything else — major bumps, other
actions, or a branch `main` moved past during CI — is left open for manual
review (`@dependabot rebase`, inspect the compare diff, wait for `tested`,
merge).

### Rules for providers

Every provider is packaged the same way. A new one follows these rules, so
the checks, the updater and the docs treat it like the others.

1. **Only T3 Code's own providers.** A provider is added when a T3 Code
   release adds a built-in driver for it, never otherwise.
   `pkgs/t3code/providers.nix` lists the packaged drivers. The `t3-smoke`
   test (which runs on a full build with all packaged providers and the
   preview browser) logs any new upstream driver it sees without failing
   and fails only when a packaged driver is dropped (`driver-gone`). The
   package is named after the vendor's program (`claude-code`, `kiro-cli`),
   and `providers.nix` maps T3 Code's driver name to it. When a channel's
   T3 Code drops a driver (its smoke test reports `driver-gone`), list it
   for that channel in `pkgs/t3code/gone-providers.nix`, with why; remove
   the provider once no channel has it.
2. **The vendor's prebuilt release, as shipped.** No package is built
   from source or from npm (the one build tool compiled is wrap-buddy, for
   opencode). The package installs the vendor's own Linux build
   for x86_64 and aarch64. A system the vendor doesn't ship is left out of
   `meta.platforms`, never built some other way. `meta.sourceProvenance`
   is `binaryNativeCode`.
3. **One pin, written by the updater.** The version, URLs and hashes live
   in `versions/<name>.json` and nowhere else, and nobody edits that file by
   hand: the updater writes it, and `node scripts/pin.ts` writes the first
   one. Every URL names its version, so an old pin keeps pointing at the
   same file (fetching it still needs the vendor to keep it). Each
   hash comes from a checksum the vendor publishes (a GitHub asset digest,
   a manifest, a `.sha256` file), and the pin records it (the asset's
   `digest`, or where it came from in `checksumSource`). grok is the only
   exception, because its vendor publishes no checksum.
4. **One source, shared by the watcher and the updater.** Where releases
   come from is defined once, in `shared/sources.ts`: an entry in `GITHUB`
   for a GitHub release, or a URL in `VENDOR_URLS` for anything else.
5. **Changed for NixOS only where it has to be.** With a wrapper, the
   vendor's files go in `$out/libexec/<name>/` as shipped, and `$out/bin/`
   holds the wrapper. A
   static binary is installed byte for byte (`dontStrip`,
   `dontPatchELF`); a dynamic one is patched with `autoPatchelfHook`
   against nixpkgs' libraries (opencode with wrap-buddy instead, which
   aarch64 needs; see `docs/acceptance-matrix.md`). Programs the provider runs come from nixpkgs,
   on the wrapper's `PATH` (claude's bubblewrap and socat, codex's
   bubblewrap) or in place of a bundled copy (codex's ripgrep). The package's opening comment says what it is and every
   change made for NixOS.
6. **It never updates itself.** If it can update or reinstall itself,
   the wrapper's first arguments are `guard.refuse` (or the provider's own
   guard in `lib/guard.nix`), followed by the vendor's own switch that turns
   its auto-updater off. `updater-switches` checks that switch. A provider
   with no self-update (muse) needs no wrapper, and is installed as the
   command itself.
7. **The shared helpers, not copies of them.** `versions.load`,
   `versions.asset` and `versions.platforms` read the pin;
   `versions.installCheck { }` checks that `<command> --version` reports
   the pinned version; `versions.installLicenses` installs the vendor's
   licence files. Shell completions are generated only when the build
   machine can run the program (`stdenv.buildPlatform.canExecute`).
8. **`meta` in full.** `description`, `homepage`, `license`,
   `sourceProvenance`, `platforms` (from the pin) and `mainProgram`. An
   unfree provider is also listed in `pkgs/unfree.nix` and in `UNFREE` in
   `scripts/lib/packages.ts`; a free provider is added to
   `ci/cache-allowlist.json` alongside `t3code`, `t3`, and the other free
   latest-channel packages.
9. **Documented like the others.** It gets an entry in
   `docs/acceptance-matrix.md` in the same form (version source, asset,
   checksum, version probe) and a row in the [README](README.md)'s provider
   table. Update the provider and free/unfree counts in [README.md](README.md)
   and [docs/details.md](docs/details.md).

### Adding a provider

A version bump needs no code: the updater writes the pin, and a package
changes only when the vendor's archive or runtime does. The t3code pins
(`t3code`, `t3`, and their `-nightly` twins) are only ever written by the
updater (`node scripts/update.ts --write --only <name>`). A new provider
touches these places (the ones marked "fails" stop the build until they are
done):

1. Its pin. For a GitHub release, an entry in `GITHUB` in
   `shared/sources.ts`, which the watcher also reads, and the first pin
   from `node scripts/pin.ts github`. For any other vendor, its URL in
   `VENDOR_URLS` in `shared/sources.ts`, a resolver in
   `scripts/lib/vendors.ts`, a watcher source in `CRONS` in
   `watcher/src/watcher.ts`, and the first pin from
   `node scripts/pin.ts vendor <name>`. If upstream T3 Code compares that
   provider against an npm package, also add its entry to `NPM` in
   `scripts/update.ts`.
2. `pkgs/<name>/package.nix`, modelled on a provider of the same kind
   (grok: one static binary; claude-code: one patched binary; pi: a whole
   tree; muse: one static binary with no wrapper): `versions.asset` and
   `versions.platforms` for the pin, `versions.installCheck` for the
   install check, `versions.installLicenses`, and, if it can update itself,
   a wrapper with `guard.refuse { name = "<name>"; }` first, then its
   updater switches. Its update commands, help forms and reviewed commands
   go in `lib/guard.nix` (`providerRefused`, `providerHelp`,
   `providerCommands`; a wrapper using `guard.refuse` fails without the
   first two).
3. `pkgs/default.nix`, `pkgs/unfree.nix` if it's unfree (or
   `ci/cache-allowlist.json` if it's free), and its T3 Code driver in
   `pkgs/t3code/providers.nix` (and `pkgs/t3code/provider-names.json`).
4. In `lib/checks/providers.nix`: `provider-wrappers`' `bins` (fails without it),
   its switch in `updater-switches`, `licences`, and `as-shipped` or
   `completions` when they apply.
5. The command T3 Code looks for, in `commands` in
   `pkgs/doctor/package.nix`, and its name in `lib/overlay.nix`
   (`candidates`, or `notTopLevel`) and `lib/stable-suite.nix` (all three
   fail until they list it).
6. Its name on the status page (`scripts/lib/packages.ts`), in
   `lib/module-core.nix`'s provider option, the README's provider list and
   `docs/acceptance-matrix.md`.

### A new command or option in a provider

The update guards depend on lists in `lib/guard.nix`. Those lists are
reviewed by hand when reading a provider or `t3` release (no automated drift
check compares them against `--help`), and `update-guards` (along with
`guard-environment`) tests on every release that the refused commands stay
refused and allowed commands still run.

- **`t3` (`refuseT3`):** `t3ValueFlags`, `t3BooleanWords`,
  `t3ConnectSubcommands`, and `t3ConnectRefused`. If a release adds a value
  option or a `t3 connect` subcommand, update those lists; any new command
  that installs upstream's own `t3` or service should be refused in
  `refuseT3` (or `t3ConnectRefused` under `connect`).
- **`codex` (`refuseCodex`):** `codexRefused`, `codexAllowed`,
  `codexShortFlags`, `codexHiddenCommands`, `codexValueOptions`,
  `codexMultiOptions`, `codexTripleOptions`, and `codexCommands`. Commands
  under `app-server daemon` and `remote-control` are refused by default
  until listed in `codexAllowed`.
- **Other providers (`refuse`):** `providerRefused`, `providerHelp`,
  `providerCommands`, and `refusedOptions`. The guard lets a line starting
  with a listed command in `providerCommands` through whatever follows
  (`claude plugin install x`), so read what a new command does first: if it
  installs or updates the provider, add it to `providerRefused`; otherwise
  add it to `providerCommands`.

Add regression cases to the `update-guards` tables in `lib/checks/guards/`
whenever you update a guard list.

**codex's daemon records.** The doctor's check for codex's background
server and update loop follows how codex records them
(`app-server-daemon/*.pid`, upstream's `pid.rs`) and the arguments they run
with. `doctor-scenarios` feeds it records it writes itself, so no check
notices if codex changes that format. On a codex update whose release
touches `pid.rs` or the daemon's arguments, recheck the doctor by hand
against a real codex daemon started outside Nix.

**The Electron record.** `ci/electron-runtime.json` says which Electron
`"auto"` picks for the flake's own Desktop app packages on each system,
before the test fallback (nixpkgs' or the bundled one, and its version).
The status page and the release notes show it, and say when the fallback
applies.
Each update run that changes a Desktop app pin or `flake.lock` tries to
write it again. After a hand commit that changes `flake.lock`, a Desktop
app pin's `electron`, `flake.nix` or the Electron code, run
`node scripts/ci/electron-runtime.ts write` (it needs Nix) and commit the
result. An entry left behind by a new bundled Electron version or nixpkgs
revision is ignored, and the page and the notes say a general sentence
until a later run writes it again. An entry that still matches its bundled
version and revision but is wrong after a code change fails the
`electron-runtime` check.

**The VM tests.** `programs.t3code.server` and the Home Manager server module
are checked in the sandbox by `module-eval`, `server-unit`, and `hm-*`.
Booting them in NixOS VMs needs KVM, so they aren't among the flake's checks
or branch CI; `.github/workflows/vm-tests.yml` runs both weekly on `main`
(once `UPDATES` is `true`) and on manual `workflow_dispatch` (which can target
any branch). Locally, run them with:

```sh
nix build .#legacyPackages.x86_64-linux.vmTests.server -L
nix build .#legacyPackages.x86_64-linux.vmTests.homeManager -L
```

First check that `/dev/kvm` exists and is accessible, and that
`nix config show system-features` lists `kvm` and `nixos-test` (on a
script-installed Nix, the build users must be able to open `/dev/kvm`).
Without `kvm` in `system-features`, Nix refuses to build the VM tests.
