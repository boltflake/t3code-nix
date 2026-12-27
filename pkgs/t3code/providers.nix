# The providers available to bundle with t3code (opt-in), by t3code's driver
# name: the built-in drivers of the t3code releases being packaged
# (packages/client-runtime/src/providerClients.ts), less, per channel, the
# ones gone-providers.nix lists. The t3 smoke test prints any new driver
# upstream adds and fails when a packaged driver is dropped. A provider the
# set doesn't have (the NixOS-stable set before its snapshot has the pin) is
# left out. The driver -> package names live in provider-names.json.
pkgs:
let
  all = builtins.fromJSON (builtins.readFile ./provider-names.json);
in
builtins.mapAttrs (_: name: pkgs.${name}) (
  builtins.removeAttrs all (builtins.filter (d: !(pkgs ? ${all.${d}})) (builtins.attrNames all))
)
