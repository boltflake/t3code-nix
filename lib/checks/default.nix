# Checks beyond "every package builds and passes its version probe".
# They run in the Nix sandbox: no network, loopback only.
{
  lib,
  runCommand,
  fetchurl,
  nodejs_26,
  typescript,
  git,
  openssh,
  fontconfig,
  makeFontsConf,
  dejavu_fonts,
  writeClosure,
  getent,
  stdenv,
  pkgs,
  path,
  self,
  cache,
  overlayPkgs,
  overlayAllowed,
  packages,
  # Where the pins are read from: versions/, or versions/stable/ for the
  # NixOS-stable suite (the same checks on the stable set, see flake.nix).
  pinsDir ? ../../versions,
  # The same set built without allowing unfree packages, for default-free;
  # null: the overlay without allowUnfree (the default suite).
  freeSet ? null,
  # The flake's packages with ci/electron-fallback.json ignored, for the
  # checks that compare the overlay (which never reads it) with them.
  noFallback ? packages,
  # Home Manager's source (ci/home-manager.json), for the hm-* checks
  # (lib/hm-checks.nix) only.
  homeManager ? throw "lib/checks/default.nix: no Home Manager source given",
}:
let
  nodejs = nodejs_26;
  common = import ./common.nix {
    inherit
      fetchurl
      lib
      packages
      pinsDir
      pkgs
      runCommand
      ;
  };
in
# A check name defined by two groups is an error, never a silent override.
lib.foldl' lib.attrsets.unionOfDisjoint { } [
  # CLI smoke tests.
  (import ./smoke.nix {
    inherit
      dejavu_fonts
      fontconfig
      git
      lib
      makeFontsConf
      nodejs
      openssh
      packages
      pkgs
      runCommand
      writeClosure
      ;
    inherit (common) expected full;
  })

  # Dictation and Read Aloud.
  (import ./speech.nix {
    inherit
      fetchurl
      lib
      nodejs
      packages
      pkgs
      runCommand
      stdenv
      ;
    inherit (common) pinOf presentRows;
  })

  # ACP registry runtimes.
  (import ./acp.nix {
    inherit
      lib
      nodejs
      packages
      pkgs
      runCommand
      writeClosure
      ;
  })

  # Preview browser.
  (import ./preview-browser.nix {
    inherit (pkgs) coreutils shellcheck;
    inherit
      getent
      lib
      packages
      runCommand
      stdenv
      writeClosure
      ;
    inherit (common) pinOf presentRows;
  })

  # Providers and CLI completions.
  (import ./providers.nix {
    inherit
      fetchurl
      git
      lib
      packages
      pkgs
      runCommand
      stdenv
      ;
    inherit (common)
      conditions
      drivers
      fails
      full
      pinOf
      present
      target
      versions
      ;
  })

  # Provider update guards.
  (import ./guards/default.nix {
    inherit
      lib
      packages
      pkgs
      runCommand
      ;
    inherit (common) guard presentRows;
  })

  # T3 Code wrappers and telemetry.
  (import ./t3code-wrappers.nix {
    inherit
      lib
      packages
      pkgs
      runCommand
      stdenv
      ;
    inherit (common) present;
  })

  # Flake outputs and legacy entry points.
  (import ./flake-outputs.nix {
    inherit
      freeSet
      lib
      noFallback
      overlayAllowed
      overlayPkgs
      packages
      path
      pkgs
      runCommand
      self
      stdenv
      writeClosure
      ;
    inherit (common)
      conditions
      fails
      pinOf
      present
      ;
  })

  # NixOS module evaluation.
  (import ./module-eval.nix {
    inherit
      cache
      lib
      overlayAllowed
      packages
      path
      pkgs
      self
      ;
    inherit (common)
      conditions
      drivers
      fails
      pinOf
      ;
  })

  # NixOS server unit.
  (import ./server-unit.nix {
    inherit
      lib
      packages
      path
      pkgs
      runCommand
      self
      ;
  })

  # Doctor scenarios.
  (import ./doctor.nix {
    inherit
      lib
      packages
      pkgs
      runCommand
      stdenv
      ;
  })

  # Init scenarios and NixOS template.
  (import ./init.nix {
    inherit
      git
      lib
      packages
      path
      pkgs
      runCommand
      self
      stdenv
      ;
    inherit (common) conditions;
  })

  # Electron selection and runtime.
  (import ./electron.nix {
    inherit
      lib
      noFallback
      packages
      pkgs
      runCommand
      stdenv
      ;
    inherit (common)
      conditions
      fails
      pinOf
      target
      ;
  })

  # Repository tests, lint and invariants.
  (import ./repo.nix {
    inherit
      cache
      fetchurl
      git
      lib
      nodejs
      pkgs
      runCommand
      typescript
      ;
    inherit (common) conditions;
  })

  # Home Manager.
  (import ../hm-checks.nix {
    inherit
      lib
      pkgs
      path
      runCommand
      self
      packages
      overlayAllowed
      homeManager
      ;
    inherit (common) conditions;
  })
]
