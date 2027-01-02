# The NixOS-stable acceptance suite (README, "NixOS stable"): which of the
# flake's checks are run on the stable set too, and which aren't, and why. Every
# check the flake has must be in one of these lists: the stable-names check
# fails otherwise, so a check added later is put in one on purpose.
{
  # Packages built (patching and version probes) as stable-<name> and
  # stable-next-<name>.
  twinnedPackages = [
    "t3code"
    "t3code-unwrapped"
    "t3"
    "t3-unwrapped"
    "chrome-headless-shell"
    "doctor"
    "antigravity"
    "claude-code"
    "codex"
    "cursor-agent"
    "fx"
    "grok"
    "kiro-cli"
    "muse"
    "opencode"
    "pi"
  ];
  # lib/checks/default.nix's checks, called with the stable set and its pins.
  twinnedChecks = [
    "t3-smoke"
    "t3code-cli"
    "t3-speech-worker"
    "t3-speech-smoke"
    "speech-libs"
    "speech-model-pin"
    "koffi-vulkan"
    "preview-browser-pin"
    "preview-browser-link"
    "acp-runtimes"
    "default-free"
    "update-guards"
    "updater-switches"
    "codex-layout"
    "licences"
    "provider-wrappers"
    "as-shipped"
    "relay-client"
    "t3code-telemetry-wrapper"
    "t3code-port-wrapper"
    "t3code-monitor-wrapper"
    "t3-telemetry-sends"
    "completions"
    "fx-upgrade-off"
    # The desktop app on each Electron (lib/electron.nix), forced.
    "t3code-electron-bundled"
    "t3code-electron-nixpkgs"
    "electron-swap"
    # Its run-time libraries on the program's RUNPATH, no LD_LIBRARY_PATH.
    "t3code-runtime-libs"
  ];
  # Not on NixOS stable.
  nightly = [
    "t3code-nightly"
    "t3code-unwrapped-nightly"
    "t3-nightly"
    "t3-unwrapped-nightly"
    "chrome-headless-shell-nightly"
    "t3-nightly-smoke"
    "t3code-nightly-cli"
    "t3-nightly-speech-worker"
    "t3-nightly-speech-smoke"
    "t3code-nightly-electron-bundled"
    "t3code-nightly-electron-nixpkgs"
    "t3code-nightly-runtime-libs"
    "t3-nightly-telemetry-sends"
  ];
  # About the flake's code, not a package set.
  flakeLevel = [
    "typecheck"
    "unit"
    "nix-format"
    "nix-lint"
    "cache-settings"
    "template"
    "overlay"
    "t3code-with-cli"
    "module-eval"
    "default-nix"
    "no-self-rev"
    "init"
    "init-scenarios"
    "server-unit"
    "doctor-scenarios"
    "provider-selection"
    "guard-environment"
    "preview-browser-optional"
    "unsupported-systems"
    "stable-names"
    "electron-choice"
    "electron-fallback"
    "electron-runtime"
    # Home Manager (master only, lib/hm-checks.nix); the stable suite's
    # module-eval covers the shared core's NixOS-stable selection.
    "hm-module-eval"
    "hm-nixos-eval"
    "hm-unit-parity"
    "hm-template"
  ];
}
