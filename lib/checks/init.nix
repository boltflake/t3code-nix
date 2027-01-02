# Exercises init against simulated systems and evaluates the NixOS flake template.
{
  conditions,
  git,
  lib,
  packages,
  path,
  pkgs,
  runCommand,
  self,
  stdenv,
}:
{
  # `t3code-nix init` (pkgs/init) against fake systems: which branch and
  # host name it picks, what it writes (the template with just those two
  # lines and their comments changed), and what it refuses to do. Fake
  # nix-channel, nixos-version and nix answer from the scenario.
  init-scenarios =
    runCommand "init-scenarios"
      {
        nativeBuildInputs = [
          git
          pkgs.nix
        ];
      }
      ''
        set -u
        init=${packages.init}/bin/t3code-nix-init
        tpl=${../../templates/default/flake.nix}
        cat=${pkgs.coreutils}/bin/cat
        work=$(mktemp -d)
        mkdir -p $work/bin $work/extra $work/root/proc/sys/kernel $work/home $work/roothome
        # nix-channel lists $HOME's channels, as the real one does.
        cat > $work/bin/nix-channel <<SH
        #!${stdenv.shell}
        [ ! -e $work/channel-fails ] || { echo broken >&2; exit 1; }
        $cat "\$HOME/channels" 2> /dev/null || true
        SH
        cat > $work/bin/nixos-version <<SH
        #!${stdenv.shell}
        [ ! -e $work/version-fails ] || exit 1
        $cat $work/version
        SH
        cat > $work/bin/nix <<SH
        #!${stdenv.shell}
        [ ! -e $work/nix-fails ] || { echo "no config show here" >&2; exit 1; }
        case "\$*" in
          *"config show experimental-features") $cat $work/features ;;
          *) exit 1 ;;
        esac
        SH
        chmod +x $work/bin/*
        export HOME=$work/home GIT_CONFIG_NOSYSTEM=1 NIX_STATE_DIR=$work/nix-state
        git config --global user.email t@example.org
        git config --global user.name t
        # The build user owns everything here: it stands for the folder's
        # and repository's owner.
        self=$(id -u)

        # Scenario defaults: a release channel build, flakes on, this
        # user, configuration.nix in the default folder ($root/etc/nixos).
        etc=$work/root/etc/nixos
        reset() {
          chmod -R u+w $work/root/etc $work/top 2> /dev/null || true
          rm -rf $work/root/etc $work/top $work/link "$work/with space" $work/*-fails $work/extra/*
          mkdir -p $etc
          echo '{ }' > $etc/configuration.nix
          d=$etc
          rm -f $work/roothome/channels $work/home/channels
          echo '26.05.13936.ac588ef1c914 (Yarara)' > $work/version
          echo 'fetch-closure flakes nix-command' > $work/features
          echo my-box > $work/root/proc/sys/kernel/hostname
          uid=$self
          path="$work/extra:$work/bin:$PATH"
        }
        run() { # name, expected exit status, init's arguments (--dir unless default)
          local name=$1 want=$2 got=0
          shift 2
          [ "$d" = "$etc" ] || set -- --dir "$d" "$@"
          T3CODE_INIT_ROOT=$work/root T3CODE_INIT_UID=$uid T3CODE_INIT_ROOT_HOME=$work/roothome \
            PATH="$path" $init "$@" > $work/out 2>&1 || got=$?
          echo "== $name (exit $got)"; cat $work/out
          [ "$got" = "$want" ] || { echo "$name: exit $got, expected $want"; exit 1; }
        }
        has() { grep -qF -- "$1" $work/out || { echo "missing: $1"; exit 1; }; }
        hasLine() { grep -qxF -- "$1" $work/out || { echo "missing line: $1"; exit 1; }; }
        hasnt() { if grep -qF -- "$1" $work/out; then echo "unexpected: $1"; exit 1; fi; }
        wrote() { grep -qxF -- "$1" "$d/flake.nix" || { echo "flake.nix lacks: $1"; exit 1; }; }
        # Nothing written, and no temporary file left behind.
        clean() {
          [ ! -e "$d/flake.nix" ] || { echo "flake.nix written"; exit 1; }
          [ -z "$(find "$d/" -maxdepth 1 -name '.flake.nix.*')" ] || { echo "temporary file left"; exit 1; }
        }

        # The usual case: /etc/nixos, a release from nixos-version, this
        # host's name, so a plain rebuild.
        reset
        run release 0
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";'
        wrote '      nixosConfigurations."my-box" = nixpkgs.lib.nixosSystem {'
        wrote '      # Build it with `sudo nixos-rebuild switch`.'
        wrote '    #   the running system'"'"'s version (26.05.13936.ac588ef1c914).'
        has 'nixpkgs: nixos-26.05, from the running system'"'"'s version (26.05.13936.ac588ef1c914)'
        hasLine '  sudo nixos-rebuild switch'
        has 'providers'
        has 'previewBrowser.enable'
        grep -qF 'previewBrowser.enable = true;' $etc/flake.nix || { echo "flake.nix lacks previewBrowser.enable comment"; exit 1; }
        grep -qF 'telemetry.enable = true;' $etc/flake.nix || { echo "flake.nix lacks telemetry.enable comment"; exit 1; }
        has "To go back before rebuilding, delete $etc/flake.nix."
        hasnt "Flakes aren't"
        hasnt "configuration's name"
        [ "$(stat -c %a $etc/flake.nix)" = 644 ]
        [ -z "$(find $etc -name '.flake.nix.*')" ]
        # Nix parses it.
        nix-instantiate --parse $etc/flake.nix > /dev/null
        # Everything else is the template's: only its opening comment (5
        # lines), the comment over the nixpkgs line (2), that line, the
        # comment over the configuration (2) and its first line are gone.
        [ "$(grep -vxFf $etc/flake.nix $tpl | wc -l)" = 11 ] || { echo "more of the template changed"; exit 1; }
        grep -vxFf $tpl $etc/flake.nix > $work/added
        [ "$(wc -l < $work/added)" = 6 ] || { echo "more lines added than expected"; cat $work/added; exit 1; }

        # Run again: flake.nix exists, nothing changes.
        cp $etc/flake.nix $work/before
        run exists 0
        has 'exists already'
        has 'providers = [ "antigravity" "claude" "codex" ];'
        has 'previewBrowser.enable = true;'
        cmp $work/before $etc/flake.nix

        reset
        ln -s missing.nix $etc/flake.nix
        run dangling-flake-link 0
        has 'exists already'
        [ "$(readlink $etc/flake.nix)" = missing.nix ] && [ ! -e $etc/flake.nix ] \
          || { echo "init did not preserve the dangling flake.nix link"; exit 1; }

        reset
        (
          # The wrapper prepends its own coreutils to PATH.
          ln() {
            echo 'created by another writer' > "$d/flake.nix"
            command ln "$@"
          }
          export -f ln
          export d
          run flake-created-before-link 1
          has "couldn't create $etc/flake.nix"
          wrote 'created by another writer'
        )

        reset
        (
          # Duplicate the line in a copy of the template the packaged init reads.
          sed '/^    nixpkgs\.url = /p' "$tpl" > "$work/duplicate.nix"
          sed "s|^template=.*|template=$work/duplicate.nix|" "$init" > "$work/init-duplicate"
          chmod +x "$work/init-duplicate"
          init=$work/init-duplicate
          run duplicate-template-field 1
          has 'the template changed shape'
          clean
        )

        # nixos-unstable, from a channel build's version.
        reset
        echo '26.11pre912345.0123456789ab (Zebra)' > $work/version
        run unstable 0
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";'

        # A flake build's or a git checkout's version doesn't tell: stop.
        for v in '26.05.20261113.f1e5c35 (Yarara)' '26.11pre-git (Zebra)' 'garbage'; do
          reset
          echo "$v" > $work/version
          run "version $v" 1
          has '--branch'
          clean
        done
        # nixos-version failing: stop, saying what was tried.
        reset
        touch $work/version-fails
        uid=0
        run version-fails 1
        has 'root has no nixos channel; nixos-version says nothing'
        clean

        # Root: the system's nixos channel wins over the version, read from
        # root's home even when sudo kept the caller's HOME.
        reset
        uid=0
        printf 'home-manager https://example.org/hm\nnixos https://nixos.org/channels/nixos-25.11-small/\n' > $work/roothome/channels
        echo 'nixos https://nixos.org/channels/nixos-unstable' > $work/home/channels
        run channel 0
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11-small";'
        has 'the system'"'"'s nixos channel (https://nixos.org/channels/nixos-25.11-small)'
        for c in https://channels.nixos.org/nixos-unstable https://nixos.org/channels/nixpkgs-unstable; do
          reset
          uid=0
          echo "nixos $c" > $work/roothome/channels
          run "channel $c" 0
          wrote "    nixpkgs.url = \"github:NixOS/nixpkgs/''${c##*/}\";"
        done
        # A channel that isn't one of NixOS's own: stop, don't guess;
        # suggest its name when that's a branch.
        reset
        uid=0
        echo "nixos https://example.org/my-nixpkgs" > $work/roothome/channels
        run other-channel 1
        has "your system's nixos channel is https://example.org/my-nixpkgs"
        has '--branch nixos-26.05.'
        clean
        reset
        uid=0
        echo "nixos https://mirror.example.org/nix-channels/nixos-25.11" > $work/roothome/channels
        run mirror-channel 1
        has '--branch nixos-25.11.'
        clean
        # nix-channel failing: the version instead.
        reset
        uid=0
        touch $work/channel-fails
        run channel-fails 0
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";'
        # Not root: another user's channels aren't the system's.
        reset
        echo 'nixos https://nixos.org/channels/nixos-unstable' > $work/home/channels
        run user-channel 0
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";'

        # --branch and --host: the command to build it names the host, in
        # the file and the output.
        reset
        run flags 0 --branch nixos-unstable --host other_box
        wrote '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";'
        wrote '    # The branch given with --branch when init ran.'
        wrote '      nixosConfigurations."other_box" = nixpkgs.lib.nixosSystem {'
        wrote "      # Build it with \`sudo nixos-rebuild switch --flake $etc#other_box\`."
        has 'nixpkgs: nixos-unstable, from --branch.'
        hasLine "  sudo nixos-rebuild switch --flake $etc#other_box"
        hasnt "configuration's name"
        reset
        run bad-branch 1 --branch master
        clean
        reset
        run bad-host 1 --host 'a"b'
        clean

        # A dotted host name is kept (quoted); one that can't be a name
        # becomes `nixos`, said so; only then.
        reset
        echo 'my.box' > $work/root/proc/sys/kernel/hostname
        run dotted-host 0
        wrote '      nixosConfigurations."my.box" = nixpkgs.lib.nixosSystem {'
        hasLine '  sudo nixos-rebuild switch'
        nix-instantiate --parse $etc/flake.nix > /dev/null
        reset
        echo 'my box' > $work/root/proc/sys/kernel/hostname
        run bad-hostname 0
        wrote '      nixosConfigurations."nixos" = nixpkgs.lib.nixosSystem {'
        has 'Your host name, my box, can'"'"'t be'
        hasLine "  sudo nixos-rebuild switch --flake $etc#nixos"
        reset
        echo nixos > $work/root/proc/sys/kernel/hostname
        d=$work/top
        mkdir -p $d && echo '{ }' > $d/configuration.nix
        run host-nixos-elsewhere 0
        hasnt "configuration's name"

        # Printed commands are quoted for pasting.
        reset
        d="$work/with space"
        mkdir -p "$d" && echo '{ }' > "$d/configuration.nix"
        run spaces 0
        has "--flake $(printf '%q' "$d#my-box")"

        # A relative folder is printed absolute; one with # or ? is refused.
        reset
        mkdir -p $work/top/conf && echo '{ }' > $work/top/conf/configuration.nix
        (cd $work/top && run relative 0 --dir conf)
        hasLine "  sudo nixos-rebuild switch --flake $work/top/conf#my-box"
        # Not another conf found through CDPATH.
        rm $work/top/conf/flake.nix
        mkdir -p $work/cdpath/conf && echo '{ }' > $work/cdpath/conf/configuration.nix
        (cd $work/top && CDPATH=$work/cdpath run cdpath 0 --dir conf)
        hasLine "  sudo nixos-rebuild switch --flake $work/top/conf#my-box"
        [ ! -e $work/cdpath/conf/flake.nix ]
        rm -rf $work/cdpath
        reset
        d="$work/my#conf"
        mkdir -p "$d" && echo '{ }' > "$d/configuration.nix"
        run hash-in-dir 1
        has 'has a # or ? in it'
        clean
        rm -rf "$d"

        # --dry-run prints and writes nothing.
        reset
        run dry-run 0 --dry-run
        has '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";'
        clean

        # Refusals: no configuration.nix; a folder it can't write to.
        reset
        rm $etc/configuration.nix
        run no-configuration 1
        has 'no configuration.nix'
        reset
        chmod a-w $etc
        run read-only 1
        has "can't write to"
        clean
        # Flakes off: written (nixos-rebuild turns them on itself), and
        # said; the check failing is said differently.
        reset
        echo 'nix-command' > $work/features
        run flakes-off 0
        has 'Flakes aren'"'"'t turned on'
        has 'nix.settings.experimental-features = [ "nix-command" "flakes" ];'
        reset
        touch $work/nix-fails
        run nix-fails 0
        has "Couldn't check whether flakes are turned on (nix said: no config show here)"
        # Channel paths in configuration.nix: a flake can't use them.
        reset
        echo '{ imports = [ <home-manager/nixos> ./hardware-configuration.nix ]; }' > $etc/configuration.nix
        printf '{\n  "%s" = 1;\n}\n' "\''${toString <nixpkgs>}" > $etc/other.nix
        echo '{ imports = [ <nixpkgs/nixos/modules/installer/scan/not-detected.nix> ]; }' > $etc/hardware-configuration.nix
        run channel-paths 0
        has 'These files use <…> paths'
        hasLine '  configuration.nix'
        hasLine '  hardware-configuration.nix'
        hasLine '  other.nix'
        # The same through a linked --dir.
        reset
        echo '{ imports = [ <home-manager/nixos> ]; }' > $etc/configuration.nix
        ln -s $etc $work/link
        d=$work/link
        run channel-paths-linked-dir 0
        hasLine '  configuration.nix'
        reset
        # Text that only looks like one, in a string and a comment.
        printf '{\n  # press <Enter>\n  x = "<uuid>";\n  y = "(__findFile __nixPath \\"z\\")";\n  z = "(__findFile __nixPath ";\n  w = "x (__findFile __nixPath ''${"q"}";\n}\n' > $etc/configuration.nix
        run no-channel-paths 0
        hasnt '<…>'
        # A quote in the folder's name doesn't turn the scan around.
        reset
        d="$work/one\"q"
        mkdir -p "$d"
        echo '{ a = ./p; b = <nixpkgs>; }' > "$d/configuration.nix"
        echo '{ a = ./p; b = "(__findFile __nixPath "; c = ")"; }' > "$d/other.nix"
        run quote-in-folder 0
        hasLine '  configuration.nix'
        hasnt '  other.nix'
        rm -rf "$d"
        # A big file (about 1 MB) is scanned in seconds, not minutes.
        reset
        { echo '{ x = ['; for i in $(seq 60000); do echo "\"item $i {\""; done; echo ']; }'; } > $etc/big.nix
        start=$(date +%s)
        run big-file 0
        [ $(( $(date +%s) - start )) -lt 60 ] || { echo "the scan took a minute or more"; exit 1; }
        hasnt '<…>'
        # configuration.nix linked from outside the folder: said.
        reset
        mkdir -p $work/top
        mv $etc/configuration.nix $work/top/configuration.nix
        ln -s $work/top/configuration.nix $etc/configuration.nix
        run linked-configuration 0
        has "configuration.nix goes through an absolute link ($etc/configuration.nix -> $work/top/configuration.nix)"
        # Absolute, even to a file in the folder: the store copy can't follow
        # it.
        reset
        mkdir -p $etc/hosts
        mv $etc/configuration.nix $etc/hosts/box.nix
        ln -s $etc/hosts/box.nix $etc/configuration.nix
        run absolute-link-inside 0
        has "configuration.nix goes through an absolute link ($etc/configuration.nix -> $etc/hosts/box.nix)"
        # A chain: relative, then absolute.
        reset
        mkdir -p $etc/hosts
        mv $etc/configuration.nix $etc/hosts/box.nix
        ln -s $etc/hosts/box.nix $etc/current.nix
        ln -s current.nix $etc/configuration.nix
        run absolute-in-chain 0
        has "configuration.nix goes through an absolute link ($etc/current.nix -> $etc/hosts/box.nix)"
        # A link to a file in the folder that isn't named .nix: scanned.
        reset
        echo '{ imports = [ <home-manager/nixos> ]; }' > $etc/box.conf
        rm $etc/configuration.nix
        ln -s box.conf $etc/configuration.nix
        run linked-not-nix 0
        has "  configuration.nix (that is, $etc/box.conf)"
        hasnt 'is a link to'
        # Relative, out of the folder (no repository).
        reset
        mkdir -p $work/root/etc/shared
        mv $etc/configuration.nix $work/root/etc/shared/configuration.nix
        ln -s ../shared/configuration.nix $etc/configuration.nix
        run relative-link-outside 0
        has "configuration.nix is a link to $work/root/etc/shared/configuration.nix, outside $etc"
        # A link within the same repository is fine (the flake sees it).
        reset
        mkdir -p $work/top/hosts/box $work/top/shared
        echo '{ imports = [ <home-manager/nixos> ]; }' > $work/top/shared/configuration.nix
        ln -s ../../shared/configuration.nix $work/top/hosts/box/configuration.nix
        git -C $work/top init -q
        git -C $work/top add .
        d=$work/top/hosts/box
        run linked-in-repo 0
        hasnt 'link'
        has "  configuration.nix (that is, $work/top/shared/configuration.nix)"
        hasnt "git doesn't track yet"
        # The same, the linked file untracked: said, with the command.
        reset
        mkdir -p $work/top/hosts/box $work/top/shared
        echo '{ }' > $work/top/shared/configuration.nix
        ln -s ../../shared/configuration.nix $work/top/hosts/box/configuration.nix
        git -C $work/top init -q
        d=$work/top/hosts/box
        run linked-untracked 0
        has "configuration.nix links through files git doesn't track yet"
        hasLine "  git -C $work/top add $work/top/shared/configuration.nix"
        # Ignored: add -f. And a link in the chain git doesn't track.
        reset
        mkdir -p $work/top/hosts/box $work/top/shared
        echo '{ }' > $work/top/shared/real.nix
        ln -s real.nix $work/top/shared/current.nix
        ln -s ../../shared/current.nix $work/top/hosts/box/configuration.nix
        echo shared/real.nix > $work/top/.gitignore
        git -C $work/top init -q
        git -C $work/top add .gitignore hosts
        d=$work/top/hosts/box
        run linked-chain-untracked 0
        hasLine "  git -C $work/top add $work/top/shared/current.nix"
        hasLine "  git -C $work/top add -f $work/top/shared/real.nix"
        # A linked folder on the way: untracked, it's listed; absolute, said.
        reset
        mkdir -p $work/top/hosts/box $work/top/shared
        echo '{ }' > $work/top/shared/configuration.nix
        ln -s shared $work/top/sl
        ln -s ../../sl/configuration.nix $work/top/hosts/box/configuration.nix
        git -C $work/top init -q
        git -C $work/top add hosts shared
        d=$work/top/hosts/box
        run linked-folder-untracked 0
        hasLine "  git -C $work/top add $work/top/sl"
        hasnt 'absolute link'
        reset
        mkdir -p $work/top/hosts/box $work/top/shared
        echo '{ }' > $work/top/shared/configuration.nix
        ln -s $work/top/shared $work/top/sl
        ln -s ../../sl/configuration.nix $work/top/hosts/box/configuration.nix
        git -C $work/top init -q
        git -C $work/top add .
        d=$work/top/hosts/box
        run linked-folder-absolute 0
        has "configuration.nix goes through an absolute link ($work/top/sl -> $work/top/shared)"
        # Out of the folder and back: said.
        reset
        mkdir -p $work/root/etc/outside
        ln -s ../nixos $work/root/etc/outside/back
        mv $etc/configuration.nix $etc/real.nix
        ln -s ../outside/back/real.nix $etc/configuration.nix
        run out-and-back 0
        has "configuration.nix's links go through $work/root/etc, outside $etc"
        has "point the link at $etc/real.nix by a path that stays inside."
        # An ignored link in the folder, not named .nix: listed, add -f.
        reset
        git -C $etc init -q
        echo '{ }' > $etc/real.conf
        ln -s real.conf $etc/hop
        rm $etc/configuration.nix
        ln -s hop $etc/configuration.nix
        printf 'hop\nreal.conf\n' > $etc/.gitignore
        git -C $etc add configuration.nix .gitignore
        run ignored-hop 0
        hasLine "  git -C $etc add -f $etc/hop"
        hasLine "  git -C $etc add -f $etc/real.conf"
        # Untracked (not ignored) in the folder: listed once, with the rest.
        reset
        git -C $etc init -q
        mv $etc/configuration.nix $etc/real.nix
        ln -s real.nix $etc/configuration.nix
        run untracked-once 0
        [ "$(grep -c 'real.nix' $work/out)" = 1 ] || { echo "real.nix listed more than once"; exit 1; }
        hasnt "git doesn't track yet. Run:"

        # A git repository: flake.nix staged; untracked and ignored files
        # listed.
        reset
        git -C $etc init -q
        echo hardware-configuration.nix > $etc/.gitignore
        git -C $etc add configuration.nix .gitignore
        echo '{ }' > $etc/hardware-configuration.nix
        echo '{ }' > $etc/extra.nix
        run git 0
        [ "$(git -C $etc diff --cached --name-only)" = "$(printf '.gitignore\nconfiguration.nix\nflake.nix')" ]
        has '  extra.nix'
        has 'These .nix files are ignored:'
        has '  hardware-configuration.nix'
        has "git -C $etc add -f <file>"
        # The repository above the folder, reached through a link.
        reset
        mkdir -p $work/top/sub
        echo '{ }' > $work/top/sub/configuration.nix
        git -C $work/top init -q
        git -C $work/top add sub/configuration.nix
        ln -s $work/top/sub $work/link
        d=$work/link
        run nested-git 0
        has "Added flake.nix to the git repository in $work/top."
        [ "$(git -C $work/top diff --cached --name-only)" = "$(printf 'sub/configuration.nix\nsub/flake.nix')" ]
        # Root, in a repository someone else owns: not staged (it would
        # leave root's files in their .git); the owner is told what to run.
        reset
        uid=0
        git -C $etc init -q
        run others-repo 0
        has "As the repository's owner, run:"
        hasLine "  git -C $etc add flake.nix"
        [ -z "$(git -C $etc diff --cached --name-only)" ]
        # git add failing: its reason, and what to run.
        reset
        git -C $etc init -q
        echo flake.nix > $etc/.gitignore
        run git-fails 0
        has 'adding flake.nix failed:'
        has 'ignored by one of your .gitignore files'
        has "git -C $etc add flake.nix"
        # git refusing to look (say, safe.directory): its reason.
        reset
        printf '#!${stdenv.shell}\necho "fatal: detected dubious ownership in repository" >&2\nexit 128\n' > $work/extra/git
        chmod +x $work/extra/git
        run git-refuses 0
        has "git couldn't check whether"
        has 'detected dubious ownership'
        # No git, but a .git folder.
        reset
        mkdir $etc/.git
        path=$work/bin
        run no-git 0
        has "is a git repository, and the flake only sees files git tracks"

        touch $out
      '';

  # The flake template, instantiated with this flake as its t3code-nix
  # input (as `nix flake init` would leave it, with a stand-in for the
  # user's configuration.nix): it must evaluate to a whole NixOS system.
  # Its commented examples aren't evaluated; they were checked by hand when
  # written (all of them on except the nightly channel, which NixOS stable
  # doesn't allow, and each providers line alone).
  template =
    let
      dir = ../../templates/default;
      tpl = import (dir + "/flake.nix");
      system = stdenv.hostPlatform.system;
      configuration = {
        nixpkgs.hostPlatform = system;
        fileSystems."/" = {
          device = "/dev/sda1";
          fsType = "ext4";
        };
        boot.loader.grub.device = "nodev";
        system.stateVersion = "26.05";
      };
      # nixpkgs as the template sees it: lib.nixosSystem (eval-config, as
      # nixpkgs' flake defines it), with the stand-in swapped in.
      withConfiguration = {
        lib = lib // {
          nixosSystem =
            args:
            import (path + "/nixos/lib/eval-config.nix") (
              {
                system = null;
              }
              // args
              // {
                modules = map (m: if m == dir + "/configuration.nix" then configuration else m) args.modules;
              }
            );
        };
      };
      outputs = tpl.outputs {
        self = outputs;
        nixpkgs = withConfiguration;
        t3code-nix = self;
      };
      host = outputs.nixosConfigurations.nixos.config;
    in
    conditions "template" {
      "the flake exports it, and it holds only flake.nix (init never overwrites a file)" =
        self.templates.default.path == dir && builtins.attrNames (builtins.readDir dir) == [ "flake.nix" ];
      "its inputs are this flake and nixos-unstable, not following each other" =
        tpl.inputs.t3code-nix.url == "github:boltflake/t3code-nix"
        && tpl.inputs.nixpkgs.url == "github:NixOS/nixpkgs/nixos-unstable"
        && !(tpl.inputs.t3code-nix ? inputs);
      "it imports the user's configuration.nix and enables T3 Code, providers and browser, with telemetry off" =
        host.programs.t3code.enable
        &&
          host.programs.t3code.providers == [
            "antigravity"
            "claude"
            "codex"
          ]
        && host.programs.t3code.previewBrowser.enable
        && host.programs.t3code.cli.enable
        && !host.programs.t3code.telemetry.enable
        && host.fileSystems."/".device == "/dev/sda1";
      "the whole system evaluates" = lib.hasSuffix ".drv" host.system.build.toplevel.drvPath;
      "the desktop template leaves the server off" = !host.programs.t3code.server.enable;
    } "";
}
