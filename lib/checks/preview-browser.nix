# Checks the preview browser's release pins, data link and opt-in wiring.
{
  coreutils,
  getent,
  lib,
  packages,
  pinOf,
  presentRows,
  runCommand,
  shellcheck,
  stdenv,
  writeClosure,
}:
{
  # The bundled server pins exactly the browser archive we ship: its
  # PreviewBrowser.ts version and SHA-256, compiled into the CLI and into the
  # desktop app's app.asar.
  preview-browser-pin =
    let
      pairs = presentRows [
        [
          packages.t3-unwrapped
          "t3"
          "libexec/t3/t3"
        ]
        [
          (packages.t3-unwrapped-nightly or null)
          "t3-nightly"
          "libexec/t3/t3"
        ]
        [
          packages.t3code-unwrapped
          "t3code"
          "libexec/t3code/resources/app.asar"
        ]
        [
          (packages.t3code-unwrapped-nightly or null)
          "t3code-nightly"
          "libexec/t3code-nightly/resources/app.asar"
        ]
      ];
      check =
        p:
        let
          b = (pinOf (builtins.elemAt p 1)).browser;
          file = "${builtins.elemAt p 0}/${builtins.elemAt p 2}";
          hex = builtins.convertHash {
            hash = b.assets.${stdenv.hostPlatform.system}.hash;
            toHashFormat = "base16";
          };
        in
        ''
          grep -qaF -e '"${b.version}"' -e "'${b.version}'" -e '`${b.version}`' ${file} \
            || { echo "${file} doesn't pin browser ${b.version}"; exit 1; }
          grep -qaF '${hex}' ${file} || { echo "${file} doesn't pin the archive ${hex}"; exit 1; }
        '';
    in
    runCommand "preview-browser-pin" { } (lib.concatMapStrings check pairs + "touch $out");

  # The wrapper's link script, against t3code's base-dir rules and an
  # earlier download (preview-browser.sh).
  preview-browser-link =
    runCommand "preview-browser-link"
      {
        nativeBuildInputs = [
          getent
          shellcheck
        ];
      }
      ''
        shellcheck ${packages.t3.passthru.linkPreviewBrowser}
        . ${packages.t3.passthru.linkPreviewBrowser}
        export HOME=$TMPDIR/home
        mkdir -p $HOME $TMPDIR/cwd $TMPDIR/target
        cd $TMPDIR/cwd
        target=$TMPDIR/target
        link() { t3codeLinkPreviewBrowser "$@"; }
        expect() { [ "$(readlink -- "$1/tools/chrome-headless-shell/p/1")" = "$target" ] || { echo "FAIL: $2"; exit 1; }; }

        # The setting is host-wide and visible here. On a host that restricts user
        # namespaces only the skip can be tested.
        if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
          link 1 $target p 1
          [ ! -e $HOME/.t3 ] || { echo "FAIL: linked on a host that restricts user namespaces"; exit 1; }
          echo "preview-browser-link: host restricts user namespaces; only the skip is tested"
          touch $out
          exit 0
        fi

        link 1 $target p 1;                         expect $HOME/.t3 "default ~/.t3"
        T3CODE_HOME=$TMPDIR/env link 1 $target p 1; expect $TMPDIR/env "T3CODE_HOME"
        T3CODE_HOME=$TMPDIR/env link 1 $target p 1 serve --base-dir $TMPDIR/flag
                                                    expect $TMPDIR/flag "--base-dir beats T3CODE_HOME"
        link 1 $target p 1 serve --base-dir=$TMPDIR/eq; expect $TMPDIR/eq "--base-dir=DIR"
        link 1 $target p 1 serve --base-dir rel;    expect $TMPDIR/cwd/rel "relative to the cwd"
        link 1 $target p 1 serve --base-dir "~/tilde"; expect $HOME/tilde "~/ expanded"
        link 1 $target p 1 serve --base-dir "$TMPDIR/with space"; expect "$TMPDIR/with space" "spaces"
        link 1 $target p 1 --base-dir $TMPDIR/a --base-dir $TMPDIR/b; expect $TMPDIR/b "the last one wins"
        link 1 $target p 1 run -- --base-dir $TMPDIR/after; [ ! -e $TMPDIR/after ] || { echo "FAIL: after --"; exit 1; }
        link 0 $target p 1 --base-dir $TMPDIR/desk; [ ! -e $TMPDIR/desk ] || { echo "FAIL: desktop has no --base-dir"; exit 1; }
        T3CODE_HOME=deskrel link 0 $target p 1;     expect $HOME/deskrel "desktop: relative to the home folder"

        # Trimmed like t3code; whitespace only means the default; "~\".
        link 1 $target p 1 serve --base-dir "  $TMPDIR/trim  "; expect $TMPDIR/trim "trimmed"
        T3CODE_HOME="   " link 1 $target p 1;     expect $HOME/.t3 "blank T3CODE_HOME"
        rm -rf $HOME/.t3
        link 1 $target p 1 serve --base-dir '~\bs'; expect $HOME/bs '"~\" expanded'
        # No HOME: the account's home folder, as t3code (os.homedir) uses.
        account=$(getent passwd "$(id -u)" | cut -d: -f6)
        ( unset HOME; link 1 $target p 1 );         expect "$account/.t3" "the account's home without HOME"
        ( unset HOME; link 1 $target p 1 serve --base-dir $TMPDIR/nohome ); expect $TMPDIR/nohome "absolute without HOME"

        # An earlier download is replaced; a correct link is left alone.
        d=$TMPDIR/dl/tools/chrome-headless-shell/p/1
        mkdir -p $d && touch $d/chrome-headless-shell
        T3CODE_HOME=$TMPDIR/dl link 1 $target p 1; expect $TMPDIR/dl "replaces a download"
        [ -z "$(ls -A $TMPDIR/dl/tools/chrome-headless-shell/p | grep -v '^1$')" ] || { echo "FAIL: leftovers"; exit 1; }
        before=$(stat -c %i $d)
        T3CODE_HOME=$TMPDIR/dl link 1 $target p 1
        [ "$(stat -c %i $d)" = "$before" ] || { echo "FAIL: relinked a correct link"; exit 1; }

        ln -sfn "$TMPDIR/cwd" "$d"
        T3CODE_HOME=$TMPDIR/dl link 1 $target p 1
        [ -z "$(find "$(dirname "$d")" -maxdepth 1 -name '1.link-*')" ] \
          || { echo "FAIL: stale link replacement left a temporary link"; exit 1; }
        expect $TMPDIR/dl "did not replace a link to the wrong browser"

        rm "$d"
        mkdir "$d"
        echo 'old browser' > "$d/chrome-headless-shell"
        (
          # Swap only the move command. Moving the download aside and restoring
          # it still use the real mv.
          move() {
            case "$3" in
              "$d".link-*) touch "$TMPDIR/final-move-failed"; return 1 ;;
            esac
            ${coreutils}/bin/mv "$@"
          }
          . <(sed 's|${coreutils}/bin/mv|move|g' ${packages.t3.passthru.linkPreviewBrowser})
          if T3CODE_HOME=$TMPDIR/dl link 1 $target p 1; then
            echo "FAIL: installing the browser succeeded after its final move failed"
            exit 1
          fi
          [ -f "$TMPDIR/final-move-failed" ] || { echo "FAIL: the fixture did not reach the final move"; exit 1; }
          [ "$(cat "$d/chrome-headless-shell")" = 'old browser' ] \
            || { echo "FAIL: the old browser was not restored after the final move failed"; exit 1; }
        )
        echo "preview-browser-link: all cases pass"
        touch $out
      '';

  # The preview browser is opt-in: absent from the default closure, present
  # with withPreviewBrowser = true.
  preview-browser-optional =
    let
      withBrowser = packages.t3.override { withPreviewBrowser = true; };
    in
    runCommand "preview-browser-optional" { } ''
      if grep -q chrome-headless-shell ${writeClosure [ packages.t3 ]}; then
        echo "the default t3 still has the browser in its closure"; exit 1
      fi
      grep -q chrome-headless-shell ${writeClosure [ withBrowser ]}
      touch $out
    '';
}
