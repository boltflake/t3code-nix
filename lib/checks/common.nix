# Helpers for working with check inputs and defining assertions.
{
  fetchurl,
  lib,
  packages,
  pinsDir,
  pkgs,
  runCommand,
}:
let
  pinOf = name: lib.importJSON (pinsDir + "/${name}.json");
  # The program a provider wrapper runs (its last exec line), as shell.
  target =
    pkg: bin: ''$(sed -n 's/^exec .*"\(\/nix\/store\/[^"]*\)".*/\1/p' ${pkg}/bin/${bin} | tail -1)'';
  versions = import ../versions.nix {
    inherit lib fetchurl pinsDir;
    inherit (pkgs) versionCheckHook;
  };
  # A set without nightly packages (the stable set) leaves their entries out.
  present = builtins.filter (x: x != null);
  presentRows = builtins.filter (r: builtins.head r != null);
  guard = import ../guard.nix { inherit lib; };
  # t3code driver id -> the bundled package that provides it.
  drivers = import ../../pkgs/t3code/providers.nix packages;
  # A wrapper with every provider its channel supports and the preview browser:
  # what the smoke test exercises, since the default packages bundle neither.
  full =
    t3:
    t3.override {
      providers = builtins.attrNames t3.availableProviders;
      withPreviewBrowser = true;
    };
  # What a wrapped t3's smoke expects: its channel's drivers (providers.nix
  # less gone-providers.nix's), at their versions.
  expected =
    t3:
    builtins.toFile "${t3.name}-expected-providers.json" (
      builtins.toJSON (lib.mapAttrs (_: p: p.version) t3.availableProviders)
    );
  # A check made of named conditions that are settled while evaluating, plus
  # an optional script. It fails naming the false ones.
  conditions =
    name: tests: script:
    let
      failed = builtins.attrNames (lib.filterAttrs (_: ok: !ok) tests);
    in
    runCommand name { } (
      if failed == [ ] then
        script + "\ntouch $out"
      else
        "echo ${lib.escapeShellArg "${name}: not true: ${lib.concatStringsSep "; " failed}"}; exit 1"
    );
  fails = value: !(builtins.tryEval (builtins.deepSeq value value)).success;
in
{
  inherit
    conditions
    drivers
    expected
    fails
    full
    guard
    pinOf
    present
    presentRows
    target
    versions
    ;
}
