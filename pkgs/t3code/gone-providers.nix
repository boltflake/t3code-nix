# Drivers that providers.nix has a package for but a channel's T3 Code no
# longer has, by channel: each with the first release without it (`since`,
# compared with builtins.compareVersions within the channel) and why. That
# channel's packages from `since` on leave it out, so its smoke test expects
# exactly the drivers its release reports. Naming one in `excludeProviders`
# there is accepted and does nothing (a configuration shared by both
# channels keeps working); naming it in `providers` is an error that gives
# the reason (select-providers.nix).
#
# Add a driver here when a channel's smoke test reports it `gone`; drop it
# from providers.nix (and provider-names.json) once no channel has it.
{
  latest = {
    # pingdotgg/t3code#46363.
    grok = {
      since = "0.1.14";
      why = "T3 Code removed it; Grok Build now runs through the cursor provider";
    };
  };
  nightly = {
    # pingdotgg/t3code#46363.
    grok = {
      since = "0.1.14-nightly.20261201.5530";
      why = "T3 Code removed it; Grok Build now runs through the cursor provider";
    };
  };
}
