# Turns wrap.nix's `providers` into a list of packages. A provider is named
# by its t3code driver (providers.nix), by "claude", or by its package name
# here; a package is taken as it is.
# `gone`: drivers this channel's T3 Code no longer has (gone-providers.nix),
# driver -> why. Asking for one is an error with the reason.
{
  lib,
  available,
  gone ? { },
}:
let
  # "claude", and each package's own name (claude-code, cursor-agent, …),
  # taken from providers.nix so they can't drift.
  aliases = {
    claude = "claudeAgent";
  }
  // lib.mapAttrs' (d: p: lib.nameValuePair (lib.getName p) d) available;
  names = builtins.attrNames available ++ builtins.attrNames aliases;
  # A gone driver by its own name or its package's (provider-names.json).
  goneNames =
    let
      packageNames = builtins.fromJSON (builtins.readFile ./provider-names.json);
    in
    lib.listToAttrs (
      lib.concatMap (d: [
        (lib.nameValuePair d d)
        (lib.nameValuePair (packageNames.${d} or d) d)
      ]) (builtins.attrNames gone)
    );
  goneMessage =
    name:
    ''t3code: "${name}" isn't a provider of this T3 Code release: ${gone.${goneNames.${name}}}.''
    + " The providers are: ${lib.concatStringsSep ", " (builtins.attrNames available)}."
    + " See the README, \"Agent providers\".";

  # The nearest of `known` within two edits, ignoring case, or null.
  distance = name: other: lib.strings.levenshtein (lib.toLower name) (lib.toLower other);
  nearest =
    name: known:
    let
      near = lib.sort (a: b: distance name a < distance name b) (
        builtins.filter (other: distance name other <= 2) known
      );
    in
    if near != [ ] then builtins.head near else null;
  didYouMean =
    name: known:
    let
      near = nearest name known;
    in
    if near != null then ''; did you mean "${near}"?'' else ".";
  unknown =
    name:
    ''t3code: unknown provider "${name}"''
    + didYouMean name names
    + " The providers are: ${lib.concatStringsSep ", " (builtins.attrNames available)}."
    + " See the README, \"Agent providers\".";
  # A name in `providers`: a gone one is an error with its reason.
  wanted =
    name:
    if available ? ${name} then
      name
    else
      aliases.${name} or (throw (if goneNames ? ${name} then goneMessage name else unknown name));
in
{
  inherit unknown didYouMean goneMessage;

  # wrap.nix's acpRuntimes: a name that isn't one, with the nearest.
  unknownRuntime =
    name: known:
    ''t3code: unknown ACP runtime "${name}"''
    + didYouMean name known
    + " The runtimes are: ${lib.concatStringsSep ", " known}."
    + " See the README, \"ACP registry agents\".";

  select =
    { providers }:
    lib.unique (map (p: if builtins.isString p then available.${wanted p} else p) providers);
}
