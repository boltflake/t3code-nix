# Commands that update guards must refuse before the provider runs.
{
  guardTables,
  lib,
  packages,
  presentRows,
}:
let
  # Every self-update or self-install command must be refused before the
  # provider runs (see lib/guard.nix): message, exit 1, nothing written.
  # t3code's "update provider" button runs some of these.
  refused = lib.unique (
    presentRows (
      lib.concatMap (
        c:
        map (cmd: [
          c.pkg
          c.bin
          cmd
        ]) c.commands
      ) guardTables
    )
    ++ refusedRows
  );
  refusedRows = presentRows [
    [
      packages.claude-code
      "claude"
      "update"
    ]
    [
      packages.claude-code
      "claude"
      "install"
    ]
    [
      packages.claude-code
      "claude"
      "upgrade"
    ]
    [
      packages.claude-code
      "claude"
      "--verbose update"
    ]
    [
      packages.codex
      "codex"
      "--no-alt-screen update"
    ]
    [
      packages.codex
      "codex"
      "update"
    ]
    # Not a command since codex 0.171.0, so its next word is the command.
    [
      packages.codex
      "codex"
      "stdio-to-uds update"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon update"
    ]
    [
      packages.codex
      "codex"
      "app-server --mcp-launch-cwd dev /bin/tool /tmp daemon update --from-cli --yes"
    ]
    [
      packages.codex
      "codex"
      "app-server --plugin-mcp-launch-cwd sample@market dev /tmp daemon update --from-cli --yes"
    ]
    [
      packages.codex
      "codex"
      "app-server --forced-login-method api daemon update --from-cli --yes"
    ]
    [
      packages.codex
      "codex"
      "-c x=y app-server daemon bootstrap"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon --enable goals bootstrap"
    ]
    [
      packages.codex
      "codex"
      "app-server -c x=y daemon update --yes"
    ]
    [
      packages.codex
      "codex"
      "hello update"
    ]
    [
      packages.codex
      "codex"
      "-m x update"
    ]
    [
      packages.codex
      "codex"
      "--env exec update"
    ]
    [
      packages.codex
      "codex"
      "-i a.png b.png -c x=y update"
    ]
    [
      packages.codex
      "codex"
      "app-server --listen off daemon update"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon -c x=y update"
    ]
    [
      packages.codex
      "codex"
      "fix -c x=y app-server daemon update"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon pid-update-loop"
    ]
    [
      packages.codex
      "codex"
      "-ch update"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon update -yc h"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon update -y"
    ]
    [
      packages.pi
      "pi"
      "update ''"
    ]
    [
      packages.pi
      "pi"
      "update '' --force"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon -c x=y pid-update-loop"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon reinstall-someday"
    ]
    [
      packages.codex
      "codex"
      "remote-control --json reinstall-someday"
    ]
    [
      packages.claude-code
      "claude"
      "update -- --help"
    ]
    [
      packages.antigravity
      "agy"
      "update x --help"
    ]
    [
      packages.antigravity
      "agy"
      "update x -h"
    ]
    [
      packages.claude-code
      "claude"
      "--model --help update"
    ]
    [
      packages.antigravity
      "agy"
      "install --dir --help"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "update --model --help"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "upgrade --api-key -h"
    ]
    [
      packages.claude-code
      "claude"
      "update --force --help"
    ]
    [
      packages.claude-code
      "claude"
      "-- update --help"
    ]
    [
      packages.claude-code
      "claude"
      "-- install -h"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "-- install --help"
    ]
    [
      packages.pi
      "pi"
      "update self -h"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon start"
    ]
    [
      packages.codex
      "codex"
      "remote-control start"
    ]
    [
      packages.cursor-agent
      "agent"
      "update"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "update"
    ]
    [
      packages.cursor-agent
      "agent"
      "upgrade"
    ]
    [
      packages.cursor-agent
      "agent"
      "install 2026.11.11-b912975"
    ]
    [
      packages.cursor-agent
      "agent"
      "set-channel lab"
    ]
    [
      packages.grok
      "grok"
      "update"
    ]
    # What the broad rule refuses although upstream wouldn't update (the
    # cost of lib/guard.nix's refuse: a one-word prompt or an option's value
    # that is a refused name, an option before another command).
    [
      packages.claude-code
      "claude"
      "update -p"
    ]
    [
      packages.claude-code
      "claude"
      "install --print"
    ]
    [
      packages.claude-code
      "claude"
      "-vh update"
    ]
    [
      packages.claude-code
      "claude"
      "--resume update"
    ]
    [
      packages.claude-code
      "claude"
      "--betas a b update"
    ]
    [
      packages.claude-code
      "claude"
      "--verbose plugin install nonexistent-plugin"
    ]
    [
      packages.claude-code
      "claude"
      "-p update"
    ]
    [
      packages.claude-code
      "claude"
      "--name qa -p update"
    ]
    [
      packages.claude-code
      "claude"
      "--print install"
    ]
    [
      packages.grok
      "grok"
      "-p update"
    ]
    [
      packages.opencode
      "opencode"
      "--prompt update"
    ]
    [
      packages.antigravity
      "agy"
      "-p update"
    ]
    [
      packages.cursor-agent
      "agent"
      "fix the bug update"
    ]
    # Other options right after a refused command (afterRefused lists the
    # few that only print help or the version).
    [
      packages.grok
      "grok"
      "update --force-reinstall"
    ]
    [
      packages.grok
      "grok"
      "update --version 1.0.0"
    ]
    [
      packages.grok
      "grok"
      "update --check"
    ]
    [
      packages.grok
      "grok"
      "update --alpha"
    ]
    [
      packages.grok
      "grok"
      "--zz-not-an-option x update --force-reinstall"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "update -f"
    ]
    [
      packages.cursor-agent
      "agent"
      "install -w"
    ]
    [
      packages.cursor-agent
      "agent"
      "update -e x"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "update -H x"
    ]
    [
      packages.cursor-agent
      "agent"
      "upgrade --force"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--zz-not-an-option x update -f"
    ]
    # An option's value before the command (lib/guard.nix's refuse).
    [
      packages.claude-code
      "claude"
      "--update"
    ]
    [
      packages.claude-code
      "claude"
      "--upgrade"
    ]
    [
      packages.opencode
      "opencode"
      "--no-wizard"
    ]
    [
      packages.opencode
      "opencode"
      "run --no-wizard"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir --model --settings x update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir --help --model x update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir -p -c update"
    ]
    [
      packages.claude-code
      "claude"
      "--tools --model -n x upgrade"
    ]
    [
      packages.claude-code
      "claude"
      "--betas --model --effort x install"
    ]
    [
      packages.claude-code
      "claude"
      "-p update cc://x"
    ]
    [
      packages.claude-code
      "claude"
      "--print install stable cc://x"
    ]
    [
      packages.opencode
      "opencode"
      "--print-logs true upgrade --method curl"
    ]
    [
      packages.opencode
      "opencode"
      "--print-logs n update"
    ]
    [
      packages.claude-code
      "claude"
      "--agent-name --help update"
    ]
    [
      packages.claude-code
      "claude"
      "--agent-name --version install"
    ]
    [
      packages.claude-code
      "claude"
      "--agent-name -p update"
    ]
    [
      packages.claude-code
      "claude"
      "--agent-name --model update"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--http-version --help update"
    ]
    [
      packages.cursor-agent
      "agent"
      "--http-version -h update"
    ]
    [
      packages.grok
      "grok"
      "--harness --help hello update"
    ]
    [
      packages.antigravity
      "agy"
      "--undefok --help update"
    ]
    [
      packages.claude-code
      "claude"
      "--agent-name x update"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--http-version 1.1 update"
    ]
    [
      packages.grok
      "grok"
      "--harness x y update"
    ]
    [
      packages.grok
      "grok"
      "--print x y update"
    ]
    [
      packages.claude-code
      "claude"
      "--debug - update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir a - --verbose update"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--resume - update"
    ]
    [
      packages.grok
      "grok"
      "--resume - y update"
    ]
    [
      packages.antigravity
      "agy"
      "--undefok x update"
    ]
    [
      packages.claude-code
      "claude"
      "--zz-not-an-option x install"
    ]
    [
      packages.cursor-agent
      "agent"
      "--zz-not-an-option x update"
    ]
    [
      packages.grok
      "grok"
      "--zz-not-an-option x y update"
    ]
    [
      packages.antigravity
      "agy"
      "--zz-not-an-option x install"
    ]
    [
      packages.opencode
      "opencode"
      "--zz-not-an-option x upgrade"
    ]
    [
      packages.fx
      "fx"
      "--zz-not-an-option x update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "--zz-not-an-option x update"
    ]
    [
      packages.claude-code
      "claude"
      "--debug --model x update"
    ]
    [
      packages.claude-code
      "claude"
      "--resume --model x install"
    ]
    [
      packages.claude-code
      "claude"
      "-- update -p --help"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--resume --model x update"
    ]
    [
      packages.cursor-agent
      "agent"
      "--worktree --model x update"
    ]
    [
      packages.grok
      "grok"
      "--resume --model x hello update"
    ]
    [
      packages.grok
      "grok"
      "--effort high hello update"
    ]
    [
      packages.grok
      "grok"
      "--ref main hello update"
    ]
    [
      packages.grok
      "grok"
      "--system-prompt x hello update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir a mcp --verbose update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir a plugin -- update --help"
    ]
    [
      packages.claude-code
      "claude"
      "-dp update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir=a update"
    ]
    [
      packages.antigravity
      "agy"
      "-model x update"
    ]
    [
      packages.grok
      "grok"
      "-m x update"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir a b --verbose update"
    ]
    [
      packages.claude-code
      "claude"
      "--allowedTools a b --verbose install"
    ]
    [
      packages.claude-code
      "claude"
      "--add-dir a b -- update --help"
    ]
    [
      packages.claude-code
      "claude"
      "--model mcp update"
    ]
    [
      packages.grok
      "grok"
      "hello update"
    ]
    [
      packages.grok
      "grok"
      "--cwd /tmp fix update"
    ]
    [
      packages.grok
      "grok"
      "'' update"
    ]
    [
      packages.opencode
      "opencode"
      "--wizard"
    ]
    [
      packages.opencode
      "opencode"
      "run --wizard"
    ]
    [
      packages.claude-code
      "claude"
      "--model x update"
    ]
    [
      packages.claude-code
      "claude"
      "--model x install"
    ]
    [
      packages.claude-code
      "claude"
      "--model=x upgrade"
    ]
    [
      packages.claude-code
      "claude"
      "--model x --verbose update"
    ]
    [
      packages.claude-code
      "claude"
      "--settings a.json --model x install"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "--model x update"
    ]
    [
      packages.cursor-agent
      "agent"
      "--api-key k install 2026.11.11-b912975"
    ]
    [
      packages.cursor-agent
      "agent"
      "--model x set-channel lab"
    ]
    [
      packages.grok
      "grok"
      "--model x update"
    ]
    [
      packages.antigravity
      "agy"
      "--model x update"
    ]
    [
      packages.antigravity
      "agy"
      "--agent x install"
    ]
    [
      packages.opencode
      "opencode"
      "--log-level debug upgrade"
    ]
    [
      packages.opencode
      "opencode"
      "--log-level debug update"
    ]
    [
      packages.fx
      "fx"
      "--model x update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "--agent x update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "upgrade"
    ]
    [
      packages.opencode
      "opencode"
      "upgrade"
    ]
    [
      packages.opencode
      "opencode"
      "update --method curl"
    ]
    [
      packages.fx
      "fx"
      "update"
    ]
    [
      packages.fx
      "fx"
      "upgrade"
    ]
    [
      packages.antigravity
      "agy"
      "update"
    ]
    [
      packages.antigravity
      "agy"
      "install"
    ]
    [
      packages.pi
      "pi"
      "update"
    ]
    [
      packages.pi
      "pi"
      "update --self"
    ]
    [
      packages.pi
      "pi"
      "update self"
    ]
    [
      packages.pi
      "pi"
      "update --all"
    ]
    [
      packages.pi
      "pi"
      "update --force"
    ]
    [
      packages.pi
      "pi"
      "update -a"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir profile update"
    ]
    [
      packages.pi
      "pi"
      "update --agent-dir profile"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir 'first profile' update --agent-dir 'second profile'"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir profile update --self"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir profile update --all"
    ]
    [
      packages.pi
      "pi"
      "update --agent-dir profile --force"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir --help update"
    ]
    [
      packages.t3
      "t3"
      "update"
    ]
    [
      packages.t3
      "t3"
      "update 0.2.0"
    ]
    [
      packages.t3
      "t3"
      "--yes update"
    ]
    [
      packages.t3
      "t3"
      "service install"
    ]
    [
      packages.t3
      "t3"
      "service update"
    ]
    [
      packages.t3
      "t3"
      "--log-level debug update"
    ]
    [
      packages.t3
      "t3"
      "--log-level debug service install"
    ]
    [
      packages.t3
      "t3"
      "--log-level=debug service --log-level debug install"
    ]
    # The root command's options with a value, before the subcommand.
    [
      packages.t3
      "t3"
      "--base-dir /x update"
    ]
    [
      packages.t3
      "t3"
      "--port 3773 service install"
    ]
    [
      packages.t3
      "t3"
      "--mode web --host 0.0.0.0 update"
    ]
    [
      packages.t3
      "t3"
      "--tailscale-serve-port 443 --dev-url http://x service update"
    ]
    [
      packages.t3
      "t3"
      "--bootstrap-fd 3 --completions bash update"
    ]
    # `t3 up` and plain `t3 connect` install upstream's service too.
    [
      packages.t3
      "t3"
      "up"
    ]
    [
      packages.t3
      "t3"
      "up --lan --yes"
    ]
    [
      packages.t3
      "t3"
      "--base-dir /x up --connect"
    ]
    [
      packages.t3
      "t3"
      "connect"
    ]
    [
      packages.t3
      "t3"
      "connect --headless --base-dir /x"
    ]
    # `t3 connect --for <email>` installs upstream's service too; `--for` takes
    # a value, so a value matching a subcommand name is skipped.
    [
      packages.t3
      "t3"
      "connect --for you@example.com"
    ]
    [
      packages.t3
      "t3"
      "connect --for login"
    ]
    [
      packages.t3
      "t3"
      "--for work update"
    ]
    # A boolean option's value is never the subcommand.
    [
      packages.t3
      "t3"
      "connect --headless true"
    ]
    # A `connect` subcommand not let through (as a new one upstream adds).
    [
      packages.t3
      "t3"
      "connect enable"
    ]
    [
      packages.t3
      "t3"
      "--lan yes up"
    ]
    [
      packages.t3
      "t3"
      "--no-browser 0 update"
    ]
    # After `--`, `-h` is an argument (here a version), not help.
    [
      packages.t3
      "t3"
      "update -- -h"
    ]
    [
      (packages.t3-nightly or null)
      "t3"
      "up"
    ]
    [
      (packages.t3-nightly or null)
      "t3"
      "service install"
    ]
  ];
in
refused
