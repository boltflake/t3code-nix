# A NixOS system with T3 Code, from t3code-nix. It imports your
# configuration.nix. Build it with
#   sudo nixos-rebuild switch --flake /etc/nixos#nixos
# which works whatever your host name is. Optional: rename `nixos` below to
# your host name (`hostname`), and a plain `sudo nixos-rebuild switch` works.
{
  inputs = {
    # Check this line. It says nixos-unstable. If `sudo nix-channel --list`
    # shows a stable release, for example nixos-26.05, change it to
    # nixos-26.05, so your system stays on the release it's on now. If it
    # shows no `nixos` channel, find out which release your system follows
    # before you rebuild, because left as it is this line moves it to
    # unstable. `nix-instantiate --find-file nixpkgs` shows where
    # <nixpkgs> comes from now; trace that to its channel or revision, and
    # use that branch.
    # (This flake's packages bring their own nixpkgs either way.)
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Don't make it follow your nixpkgs: the binary cache holds builds made
    # on t3code-nix's own pinned nixpkgs.
    t3code-nix.url = "github:boltflake/t3code-nix";
  };

  # The binary cache, for the first build (the module adds it for later
  # ones).
  nixConfig = {
    extra-substituters = [ "https://t3code-nix.cachix.org" ];
    extra-trusted-public-keys = [
      "t3code-nix.cachix.org-1:FwZvqgRcnUjCSEUmdosysof1pTedbm/TTmlk8IeDsJA="
    ];
  };

  outputs =
    { nixpkgs, t3code-nix, ... }:
    {
      # `nixos` is NixOS's default host name: `--flake /etc/nixos#nixos`
      # builds it whatever yours is.
      nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
        modules = [
          ./configuration.nix
          t3code-nix.nixosModules.default
          {
            programs.t3code = {
              enable = true; # the desktop app and `t3code-nix doctor`

              # Optional: uncomment what you need. All the options are
              # under "The NixOS module" in t3code-nix's README.
              # providers = [ "codex" "claude" ];   # the agents T3 Code bundles (none by default; yours on PATH still work)
              # excludeProviders = [ "muse" ];      # leave some of that list out
              # previewBrowser.enable = true;       # recommended: HTML previews and recordings (unfree Chrome build, ~290 MB)
              # telemetry.enable = true;            # send T3 Code's usage data (off by default)
              # channel = "nightly";                # T3 Code nightly (built on your machine)
              # nixpkgs = "stable";                 # NixOS stable's libraries, not with nightly (built locally)
              # cli.enable = true;                  # the headless `t3` CLI too
              # openFirewall = true;                # pins the desktop app to `port` (default 3773) and opens that TCP port in the firewall for Network access
              # port = 3780;                        # desktop app port with `openFirewall` (must differ from `server.port` when running both)
              # server.enable = true;               # keep T3 Code running in the background for your phone, laptop or browser
              # server.home = "%h/.t3-server";      # its own T3 home, beside the desktop app's ~/.t3 (see docs/server.md)
              # server.lan = true;                  # reachable on your local network and tailnet
              # server.openFirewall = true;         # open `server.port` (default 3773) in the firewall
              # loupe.enable = true;                # Loupe, a live terminal dashboard for T3 Code agents
            };
          }
        ];
      };
    };
}
