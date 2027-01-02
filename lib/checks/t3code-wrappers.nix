# Checks the T3 Code wrappers' relay, telemetry and port settings.
{
  lib,
  packages,
  pkgs,
  present,
  runCommand,
  stdenv,
}:
let
  # t3-telemetry-sends and its nightly twin (below). The analytics host is
  # T3CODE_TELEMETRY_HOST from T3 Code 0.1.13 on, T3CODE_POSTHOG_HOST before
  # (the stable set's may be older): both are set.
  telemetrySends =
    t3:
    if t3 == null then
      null
    else
      let
        listen = pkgs.writeText "listen.py" ''
          import http.server, sys
          log = open(sys.argv[2], "ab", buffering=0)
          class H(http.server.BaseHTTPRequestHandler):
              # Every request is recorded once parsed, before its method is
              # dispatched (any method), but the probe, GET /__listening.
              def parse_request(self):
                  ok = super().parse_request()
                  if ok and (self.command, self.path) != ("GET", "/__listening"):
                      log.write(self.command.encode() + b" " + self.path.encode() + b"\n")
                  return ok
              def do_GET(self):
                  if self.path == "/__listening":
                      self.send_response(200)
                      self.end_headers()
                      self.wfile.write(b"listening")
                  else:
                      self.do_POST()
              def do_POST(self):
                  # The body read with a bound.
                  self.connection.settimeout(10)
                  body = self.rfile.read(int(self.headers.get("content-length", 0)))
                  log.write(self.path.encode() + b" " + body + b"\n")
                  self.send_response(200)
                  self.send_header("content-type", "application/json")
                  self.end_headers()
                  self.wfile.write(b'{"status":1}')
              do_PUT = do_PATCH = do_HEAD = do_OPTIONS = do_DELETE = do_POST
              def log_message(self, *a):
                  pass
          server = http.server.HTTPServer(("127.0.0.1", 0), H)
          open(sys.argv[1], "w").write(str(server.server_address[1]))
          server.serve_forever()
        '';
        on = t3.override { telemetry = true; };
      in
      runCommand "${lib.getName t3}-telemetry-sends"
        {
          nativeBuildInputs = [
            pkgs.python3
            pkgs.curl
          ];
        }
        ''
          # The listener answers (a GET it doesn't record).
          listening() { [ "$(curl -sf --noproxy '*' --max-time 2 http://127.0.0.1:$1/__listening)" = listening ]; }
          freeport() { python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
          # $1 the t3, $2 a name. Sets server, listener, lport, and ready (the
          # time, in s, the server first answered).
          start() {
            local home=$PWD/$2 port
            mkdir -p $home
            : > $home/sent
            python3 -I ${listen} $home/lport $home/sent &
            listener=$!
            for i in $(seq 100); do [ -s $home/lport ] && break; sleep 0.1; done
            lport=$(cat $home/lport)
            listening $lport || { echo "$2: the listener didn't start"; exit 1; }
            port=$(freeport)
            env -i HOME=$home PATH=${lib.makeBinPath [ pkgs.coreutils ]} T3CODE_HOME=$home/.t3 \
              T3CODE_PORT=$port T3CODE_NO_BROWSER=1 \
              T3CODE_TELEMETRY_HOST=http://127.0.0.1:$lport T3CODE_POSTHOG_HOST=http://127.0.0.1:$lport \
              $1/bin/t3 serve > $home/log 2>&1 &
            server=$!
            for i in $(seq 120); do
              if curl -sf --noproxy '*' --max-time 5 -o /dev/null http://127.0.0.1:$port/; then
                ready=$(date +%s)
                return
              fi
              kill -0 $server 2>/dev/null || { echo "$2: t3 serve exited"; cat $home/log; exit 1; }
              sleep 1
            done
            echo "$2: no answer on $port"; cat $home/log; exit 1
          }
          # Stopped as systemd stops it: SIGTERM, a clean exit (130, as the
          # unit's SuccessExitStatus, or 0), with the listener still up.
          stop() { # name
            listening $lport || { echo "$1: the listener stopped answering"; exit 1; }
            kill -TERM $server
            for i in $(seq 30); do kill -0 $server 2>/dev/null || break; sleep 0.5; done
            ! kill -0 $server 2>/dev/null || { echo "$1: t3 serve didn't stop"; exit 1; }
            rc=0; wait $server || rc=$?
            [ "$rc" = 0 ] || [ "$rc" = 130 ] || { echo "$1: t3 serve exited with $rc"; cat $1/log; exit 1; }
            # Still answering after the server's exit: anything it sent is in.
            listening $lport || { echo "$1: the listener stopped answering"; exit 1; }
            kill $listener; wait $listener 2>/dev/null || true
          }

          # On: something is sent (any request: an upstream rename of its
          # events doesn't fail this), and how long after the first answer.
          start ${on} on
          for i in $(seq 120); do [ -s on/sent ] && break; sleep 1; done
          [ -s on/sent ] || { echo "on: nothing sent in 120 s"; cat on/log; exit 1; }
          took=$(($(date +%s) - ready))
          stop on

          # Off (the default): up at least as long as the on run took to send,
          # plus a margin, and past the 10 s flush interval (15 s at least);
          # stopped (its shutdown flush); nothing sent.
          wait=$((took + 10)); [ "$wait" -ge 15 ] || wait=15
          echo "on: sent $took s after its first answer; off waits $wait s"
          start ${t3} off
          sleep $wait
          kill -0 $server 2>/dev/null || { echo "off: t3 serve exited"; cat off/log; exit 1; }
          stop off
          [ -e off/sent ] && [ ! -s off/sent ] || { echo "off: sent usage data:"; cut -c1-300 off/sent; exit 1; }
          touch $out
        '';
  # T3 Connect's relay client is nixpkgs' cloudflared: every wrapper names it
  # in T3CODE_CLOUDFLARED_PATH (looked at before t3's own downloads and PATH)
  # and puts it on PATH, and it is at least the version t3 asks for (older,
  # and t3 would refuse it rather than use it).
  relay-client =
    runCommand "relay-client"
      {
        nativeBuildInputs = [
          pkgs.cloudflared
          pkgs.jq
        ];
      }
      (
        lib.concatMapStrings
          (pkg: ''
            for bin in ${pkg}/bin/*; do
              grep -q -- "T3CODE_CLOUDFLARED_PATH.*${pkgs.cloudflared}/bin/cloudflared" "$bin" \
                || { echo "$bin: T3CODE_CLOUDFLARED_PATH doesn't name nixpkgs' cloudflared"; exit 1; }
              grep -q -- '-cloudflared-[^/]*/bin' "$bin" || { echo "$bin: no cloudflared on its PATH"; exit 1; }
            done
          '')
          (present [
            packages.t3
            (packages.t3-nightly or null)
            packages.t3code
            (packages.t3code.mkDesktopCli { })
          ])
        + ''
          have=$(cloudflared --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
        ''
        +
          lib.concatMapStrings
            (pkg: ''
              # What t3 itself picks: nixpkgs' cloudflared when the variable is unset,
              # empty or blank (t3 takes those as unset), the user's when it names one,
              # and nothing when an override is older than t3's minimum (whose refusal
              # also states the minimum, without relying on unminified bundle names).
              export HOME=$(mktemp -d)
              printf '#!${stdenv.shell}\necho "cloudflared version 2000.1.0"\n' > $HOME/old
              chmod +x $HOME/old
              refusal=$(T3CODE_CLOUDFLARED_PATH=$HOME/old ${pkg}/bin/t3 connect status --json 2>&1)
              status=$(sed -n '/^{/,/^}/p' <<< "$refusal" | jq -r '.relayClient.status' 2>/dev/null || true)
              [ "$status" = missing ] \
                || { echo "${pkg.name}: expected status=missing for old cloudflared (2000.1.0), got '$status':"; echo "$refusal"; exit 1; }
              min=$(grep -oE 'must point to cloudflared [0-9]+\.[0-9]+\.[0-9]+ or newer' <<< "$refusal" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
              [ -n "$min" ] || { echo "${pkg.name}: no minimum cloudflared version in its refusal:"; echo "$refusal"; exit 1; }
              [ "$(printf '%s\n' "$min" "$have" | sort -V | head -1)" = "$min" ] \
                || { echo "${pkg.name}: cloudflared $have is older than t3's minimum, $min"; exit 1; }
              echo "${pkg.name}: cloudflared $have, t3 asks for $min or newer"
              mkdir $HOME/mine && ln -s ${pkgs.cloudflared}/bin/cloudflared $HOME/mine/cloudflared
              for value in unset "" " " $HOME/mine/cloudflared; do
                if [ "$value" = unset ]; then unset T3CODE_CLOUDFLARED_PATH; else export T3CODE_CLOUDFLARED_PATH="$value"; fi
                want=${pkgs.cloudflared}/bin/cloudflared
                [ "$value" = $HOME/mine/cloudflared ] && want=$value
                got=$(${pkg}/bin/t3 connect status --json | jq -r '.relayClient | "\(.source) \(.executablePath)"')
                [ "$got" = "override $want" ] || { echo "${pkg.name}: T3CODE_CLOUDFLARED_PATH='$value': t3 picked $got"; exit 1; }
              done
              unset T3CODE_CLOUDFLARED_PATH
            '')
            (present [
              packages.t3
              (packages.t3-nightly or null)
              (packages.t3code.mkDesktopCli { })
            ])
        + "touch $out"
      );
  # T3 Code's usage data (pkgs/t3code/wrap.nix, `telemetry`). The line an
  # off build's wrappers run: unset, empty and blank become false, anything
  # else stays (tried under makeWrapper, as guard-environment does). Then the
  # wiring, as relay-client reads it: with the default every program has the
  # line on its own, before its (first) exec, the app with its CLI (withCli:
  # its t3 and t3code-desktop link) and that CLI alone (mkDesktopCli) too;
  # with `telemetry = true`, no wrapper mentions the variable.
  t3code-telemetry-wrapper =
    let
      run = packages.t3.passthru.telemetryRun;
      wrappers = present [
        packages.t3code
        (packages.t3code-nightly or null)
        packages.t3
        (packages.t3-nightly or null)
        (packages.t3code.override { withCli = true; })
      ];
      withClis = ps: ps ++ map (p: p.mkDesktopCli { }) (builtins.filter (p: p ? mkDesktopCli) ps);
      offs = withClis wrappers;
      ons = withClis (map (p: p.override { telemetry = true; }) wrappers);
      # The programs each must have: its own, and with withCli its t3 and, on
      # the latest channel, t3code-desktop.
      expected =
        p:
        [ p.meta.mainProgram ]
        ++ lib.optionals (p.passthru.withCli or false) (
          [ "t3" ] ++ lib.optional (p.meta.mainProgram == "t3code") "t3code-desktop"
        );
      programs = pkg: ''
        for name in ${toString (expected pkg)}; do
          [ -x ${pkg}/bin/$name ] || { echo "${pkg.name}: no bin/$name"; exit 1; }
        done
      '';
      cases = [
        [
          "unset"
          "false"
        ]
        [
          ""
          "false"
        ]
        [
          "  "
          "false"
        ]
        [
          "\t"
          "false"
        ]
        [
          "true"
          "true"
        ]
        [
          "0"
          "0"
        ]
        [
          "FALSE"
          "FALSE"
        ]
        [
          "maybe"
          "maybe"
        ]
      ];
    in
    runCommand "t3code-telemetry-wrapper" { nativeBuildInputs = [ pkgs.makeWrapper ]; } (
      ''
        makeWrapper ${pkgs.writeShellScript "print-telemetry" ''printf '%s\n' "''${T3CODE_TELEMETRY_ENABLED-<unset>}"''} w --run ${lib.escapeShellArg run}
      ''
      + lib.concatMapStrings (c: ''
        value=${lib.escapeShellArg (builtins.head c)}
        if [ "$value" = unset ]; then got=$(env -u T3CODE_TELEMETRY_ENABLED ./w); else got=$(T3CODE_TELEMETRY_ENABLED="$value" ./w); fi
        [ "$got" = ${lib.escapeShellArg (lib.last c)} ] || { echo "T3CODE_TELEMETRY_ENABLED='$value': got '$got', expected '${lib.last c}'"; exit 1; }
      '') cases
      + lib.concatMapStrings (pkg: ''
        ${programs pkg}
        for bin in ${pkg}/bin/*; do
          rc=0; grep -q T3CODE_TELEMETRY_ENABLED "$(readlink -f "$bin")" || rc=$?
          [ "$rc" = 1 ] || { echo "$bin (telemetry = true) mentions T3CODE_TELEMETRY_ENABLED, or can't be read"; exit 1; }
        done
      '') ons
      + lib.concatMapStrings (pkg: ''
        ${programs pkg}
        for bin in ${pkg}/bin/*; do
          f=$(readlink -f "$bin")
          at=$(grep -nxF -- ${lib.escapeShellArg run} "$f" | head -1 | cut -d: -f1 || true)
          first=$(grep -n '^exec ' "$f" | head -1 | cut -d: -f1 || true)
          [ -n "$at" ] && [ -n "$first" ] && [ "$at" -lt "$first" ] \
            || { echo "$bin (default, telemetry off): the line isn't before its exec"; exit 1; }
        done
      '') offs
      + "touch $out"
    );

  # The desktop app's pinned port (pkgs/t3code/wrap.nix, `port`; the NixOS
  # module's openFirewall). The line a pinned app's wrappers run: unset,
  # empty and blank become the port, anything else stays (tried under
  # makeWrapper, as t3code-telemetry-wrapper does). Then the wiring: with
  # the default no wrapper mentions T3CODE_PORT (nothing changes for anyone
  # who doesn't pin it); pinned, the app's programs (and its t3code-desktop
  # link) have the line on its own, before their exec, with telemetry off
  # too, and the app's CLI (withCli, mkDesktopCli) never mentions it, since
  # `t3 serve` would take it as its own port.
  t3code-port-wrapper =
    let
      apps = present [
        packages.t3code
        (packages.t3code-nightly or null)
        (packages.t3code.override { withCli = true; })
      ];
      clis = present [
        packages.t3
        (packages.t3-nightly or null)
      ];
      pinned = lib.concatMap (p: [
        (p.override { port = 3780; })
        (p.override {
          port = 3780;
          telemetry = false;
          withCli = true;
        })
      ]) apps;
      run = (builtins.head pinned).passthru.portRun;
      appPrograms =
        p:
        [ p.meta.mainProgram ]
        ++ lib.optional (p.passthru.withCli && p.meta.mainProgram == "t3code") "t3code-desktop";
      cases = [
        [
          "unset"
          "3780"
        ]
        [
          ""
          "3780"
        ]
        [
          "  "
          "3780"
        ]
        [
          "\t"
          "3780"
        ]
        [
          "4000"
          "4000"
        ]
        [
          "abc"
          "abc"
        ]
      ];
    in
    runCommand "t3code-port-wrapper"
      {
        nativeBuildInputs = [
          pkgs.makeWrapper
          pkgs.asar
        ];
      }
      (
        ''
          makeWrapper ${pkgs.writeShellScript "print-port" ''printf '%s\n' "''${T3CODE_PORT-<unset>}"''} w --run ${lib.escapeShellArg run}
        ''
        + lib.concatMapStrings (c: ''
          value=${lib.escapeShellArg (builtins.head c)}
          if [ "$value" = unset ]; then got=$(env -u T3CODE_PORT ./w); else got=$(T3CODE_PORT="$value" ./w); fi
          [ "$got" = ${lib.escapeShellArg (lib.last c)} ] || { echo "T3CODE_PORT='$value': got '$got', expected '${lib.last c}'"; exit 1; }
        '') cases
        + lib.concatMapStrings (pkg: ''
          for bin in ${pkg}/bin/*; do
            rc=0; grep -q T3CODE_PORT "$(readlink -f "$bin")" || rc=$?
            [ "$rc" = 1 ] || { echo "$bin (no port) mentions T3CODE_PORT, or can't be read"; exit 1; }
          done
        '') (apps ++ clis)
        + lib.concatMapStrings (
          pkg:
          lib.concatMapStrings (name: ''
            f=$(readlink -f ${pkg}/bin/${name})
            at=$(grep -nxF -- ${lib.escapeShellArg run} "$f" | head -1 | cut -d: -f1 || true)
            first=$(grep -n '^exec ' "$f" | head -1 | cut -d: -f1 || true)
            [ -n "$at" ] && [ -n "$first" ] && [ "$at" -lt "$first" ] \
              || { echo "${pkg.name} bin/${name} (port = 3780): the line isn't before its exec"; exit 1; }
          '') (appPrograms pkg)
          + lib.optionalString pkg.passthru.withCli ''
            rc=0; grep -q T3CODE_PORT "$(readlink -f ${pkg}/bin/t3)" || rc=$?
            [ "$rc" = 1 ] || { echo "${pkg.name} bin/t3 (withCli, port = 3780) mentions T3CODE_PORT, or can't be read"; exit 1; }
          ''
          + ''
            rc=0; grep -q T3CODE_PORT ${pkg.mkDesktopCli { }}/bin/t3 || rc=$?
            [ "$rc" = 1 ] || { echo "${pkg.name}'s CLI alone (port = 3780) mentions T3CODE_PORT, or can't be read"; exit 1; }
          ''
        ) pinned
        # The app still reads T3CODE_PORT as its port (DesktopConfig's
        # configuredBackendPort), in each channel's desktop main process: its
        # own file in app.asar, since the bundled server reads it too.
        + lib.concatMapStrings (pkg: ''
          asar=$(find ${pkg.passthru.unwrapped}/libexec -name app.asar | head -1)
          [ -n "$asar" ] || { echo "${pkg.name}: no app.asar"; exit 1; }
          rm -rf main && mkdir main
          (cd main && asar extract-file "$asar" apps/desktop/dist-electron/main.cjs) \
            || { echo "${pkg.name}: no apps/desktop/dist-electron/main.cjs in app.asar"; exit 1; }
          grep -qF 'Port("T3CODE_PORT")' main/main.cjs \
            || { echo "${pkg.name}: the desktop app no longer reads T3CODE_PORT as its port (Port(\"T3CODE_PORT\") in main.cjs); check DesktopConfig.ts"; exit 1; }
        '') apps
        + "touch $out"
      );
  # The resource monitor of the app's CLI (pkgs/t3code/desktop-cli.nix). The
  # line its wrappers run: unset, empty and blank become the app's own, a
  # program that is there, anything else stays. Then the wiring: the app's
  # `t3` (withCli) and its CLI alone (mkDesktopCli) have the line on its own,
  # before their exec; the app's other programs and the headless CLI, which
  # find theirs by themselves, never mention it.
  t3code-monitor-wrapper =
    let
      apps = present [
        packages.t3code
        (packages.t3code-nightly or null)
      ];
      check =
        app:
        let
          own = app.override { withCli = true; };
          cli = app.mkDesktopCli { };
          run = cli.resourceMonitorRun;
        in
        ''
          rm -f w
          makeWrapper ${pkgs.writeShellScript "print-monitor" ''printf '%s\n' "''${T3CODE_RESOURCE_MONITOR_PATH-<unset>}"''} w --run ${lib.escapeShellArg run}
          monitor=$(env -u T3CODE_RESOURCE_MONITOR_PATH ./w)
          case "$monitor" in
            ${app.unwrapped}/*/t3-resource-monitor) [ -x "$monitor" ] || { echo "${app.name}: no $monitor"; exit 1; } ;;
            *) echo "${app.name}: unset, the resource monitor is '$monitor'"; exit 1 ;;
          esac
          for value in "" "  " $'\t' /mine relative; do
            want=$monitor
            case "$value" in *[![:space:]]*) want=$value ;; esac
            got=$(T3CODE_RESOURCE_MONITOR_PATH="$value" ./w)
            [ "$got" = "$want" ] || { echo "T3CODE_RESOURCE_MONITOR_PATH='$value': got '$got', expected '$want'"; exit 1; }
          done
          for bin in ${own}/bin/t3 ${cli}/bin/t3; do
            at=$(grep -nxF -- ${lib.escapeShellArg run} "$bin" | head -1 | cut -d: -f1 || true)
            first=$(grep -n '^exec ' "$bin" | head -1 | cut -d: -f1 || true)
            [ -n "$at" ] && [ -n "$first" ] && [ "$at" -lt "$first" ] \
              || { echo "$bin: the line isn't before its exec"; exit 1; }
          done
          for bin in ${own}/bin/${app.meta.mainProgram} ${packages.t3}/bin/t3; do
            rc=0; grep -q T3CODE_RESOURCE_MONITOR_PATH "$bin" || rc=$?
            [ "$rc" = 1 ] || { echo "$bin mentions T3CODE_RESOURCE_MONITOR_PATH, or can't be read"; exit 1; }
          done
        '';
    in
    runCommand "t3code-monitor-wrapper" { nativeBuildInputs = [ pkgs.makeWrapper ]; } (
      lib.concatMapStrings check apps + "touch $out"
    );
  # What leaves the server, analytics only (relay traces need T3 Connect):
  # `t3 serve` with T3 Code's analytics host at a loopback listener. With
  # telemetry = true, something is sent (a server.boot.heartbeat batch,
  # today); with the default (telemetry off), a server that answers, runs as
  # long as the on run took to send plus a margin and past the 10 s flush
  # interval (FLUSH_INTERVAL_MS), and stops on SIGTERM (its shutdown flush)
  # sends nothing. Each run has its own HOME, free ports and listener, and
  # only the variables set here.
  t3-telemetry-sends = telemetrySends packages.t3;
  t3-nightly-telemetry-sends = telemetrySends (packages.t3-nightly or null);
in
{
  inherit
    relay-client
    t3code-telemetry-wrapper
    t3code-port-wrapper
    t3code-monitor-wrapper
    t3-telemetry-sends
    t3-nightly-telemetry-sends
    ;
}
