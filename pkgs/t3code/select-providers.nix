# Turns wrap.nix's `providers` and `excludeProviders` into a list of
# packages. A provider is named by its t3code driver (providers.nix), by
# "claude", or by its package name here; a package is taken as it is.
# `gone`: drivers this channel's T3 Code no longer has (gone-providers.nix),
# driver -> why. Excluding one is accepted and does nothing; asking for one
# is an error with the reason.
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
  driverOrNull = name: if available ? ${name} then name else aliases.${name} or null;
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
  # A name in `excludeProviders`: a gone one is accepted (it matches
  # nothing).
  driver =
    name:
    if !builtins.isString name then
      throw "t3code: excludeProviders takes provider names, not packages"
    else
      let
        d = driverOrNull name;
      in
      if d != null then d else goneNames.${name} or (throw (unknown name));
  # A name in `providers`: a gone one is an error with its reason.
  wanted =
    name:
    let
      d = driverOrNull name;
    in
    if d == null && goneNames ? ${name} then throw (goneMessage name) else driver name;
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
    { providers, excludeProviders }:
    let
      excluded = map driver excludeProviders;
      packages = map (p: if builtins.isString p then available.${wanted p} else p) providers;
    in
    # Every exclusion is checked, whether or not anything matches it. A
    # package of ours counts as its driver, so it can be excluded too.
    builtins.deepSeq excluded (
      lib.unique (builtins.filter (p: !builtins.elem (driverOrNull (lib.getName p)) excluded) packages)
    );

  # The drivers `select` bundles by name (aliases resolved, exclusions
  # applied), which are this set's own packages: the update notice's
  # providers. A driver a package was given for directly is left out, even
  # if also named: that package may be the one on PATH. (A package under
  # another name that supplies the same command isn't recognised.)
  named =
    { providers, excludeProviders }:
    let
      excluded = map driver excludeProviders;
      direct = map (p: driverOrNull (lib.getName p)) (
        builtins.filter (p: !builtins.isString p) providers
      );
    in
    builtins.filter (d: !builtins.elem d excluded && !builtins.elem d direct) (
      lib.unique (map wanted (builtins.filter builtins.isString providers))
    );
}
