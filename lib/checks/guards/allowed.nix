# Commands that update guards must allow through.
{
  guardTables,
  lib,
  packages,
  presentRows,
}:
let
  # Not refused: a prompt that merely starts with "update", and extension
  # updates for pi. They may fail for other reasons in the sandbox (no
  # network, no login); only the refusal message matters here.
  allowed = lib.unique (
    presentRows (
      lib.concatMap (
        c:
        map (v: [
          c.pkg
          c.bin
          v
        ]) c.version
      ) guardTables
    )
    ++ allowedRows
  );
  allowedRows = presentRows [
    [
      packages.claude-code
      "claude"
      "-p 'update this function'"
    ]
    # The command is a plain word before any refused one.
    [
      packages.cursor-agent
      "agent"
      "upgrade --version"
    ]
    [
      packages.cursor-agent
      "agent"
      "set-channel -v"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "install --version"
    ]
    [
      packages.cursor-agent
      "cursor-agent"
      "update --version"
    ]
    [
      packages.cursor-agent
      "agent"
      "install -v"
    ]
    [
      packages.cursor-agent
      "agent"
      "update -vh"
    ]
    [
      packages.grok
      "grok"
      "workspace update"
    ]
    [
      packages.claude-code
      "claude"
      "--version update"
    ]
    [
      packages.grok
      "grok"
      "-V update"
    ]
    [
      packages.cursor-agent
      "agent"
      "-v update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "-V update"
    ]
    [
      packages.opencode
      "opencode"
      "--version update"
    ]
    [
      packages.antigravity
      "agy"
      "--version update"
    ]
    [
      packages.fx
      "fx"
      "--version update"
    ]
    [
      packages.grok
      "grok"
      "sessions update"
    ]
    [
      packages.cursor-agent
      "agent"
      "mcp list update"
    ]
    [
      packages.kiro-cli
      "kiro-cli"
      "chat update"
    ]
    [
      packages.claude-code
      "claude"
      "plugin install nonexistent-plugin"
    ]
    [
      packages.claude-code
      "claude"
      "mcp get update"
    ]
    [
      packages.opencode
      "opencode"
      "run update"
    ]
    [
      packages.fx
      "fx"
      "replay update"
    ]
    [
      packages.pi
      "pi"
      "update --extensions"
    ]
    [
      packages.pi
      "pi"
      "update --extension self"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir profile update --extensions"
    ]
    [
      packages.pi
      "pi"
      "update --extensions --agent-dir profile"
    ]
    [
      packages.pi
      "pi"
      "--agent-dir profile update --models"
    ]
    [
      packages.pi
      "pi"
      "update --models --agent-dir profile"
    ]
    # pi reports a missing or empty directory before it dispatches update.
    [
      packages.pi
      "pi"
      "update --agent-dir"
    ]
    [
      packages.pi
      "pi"
      "update --agent-dir ''"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon stop"
    ]
    # The rest of `t3 service` acts on upstream's service, if there is one.
    [
      packages.t3
      "t3"
      "service status"
    ]
    [
      packages.t3
      "t3"
      "service uninstall"
    ]
    # An option's value is never the subcommand.
    [
      packages.t3
      "t3"
      "--base-dir update service status"
    ]
    # codex's daemon commands that don't install anything.
    [
      packages.codex
      "codex"
      "app-server daemon version"
    ]
    [
      packages.codex
      "codex"
      "app-server --mcp-launch-cwd daemon /bin/tool /tmp generate-json-schema --out schema"
    ]
    # A hidden command's own words, the version, help below the daemon.
    [
      packages.codex
      "codex"
      "execpolicy check --rules r.rules apt update"
    ]
    [
      packages.codex
      "codex"
      "tcp-tunnel update"
    ]
    [
      packages.codex
      "codex"
      "git-credential update"
    ]
    [
      packages.codex
      "codex"
      "-V update"
    ]
    [
      packages.codex
      "codex"
      "-i a.png - update"
    ]
    [
      packages.codex
      "codex"
      "app-server daemon help update"
    ]
    [
      packages.codex
      "codex"
      "remote-control help start"
    ]
    # pi reads a command only from its first argument: these are prompts.
    [
      packages.pi
      "pi"
      "--offline update"
    ]
    [
      packages.pi
      "pi"
      "--verbose update"
    ]
    [
      packages.pi
      "pi"
      "--verbose update --self"
    ]
    [
      packages.pi
      "pi"
      "-p update"
    ]
    # Words that only look like a refused codex command: an option's value,
    # a prompt after another command, images, help, a prompt after `--`.
    [
      packages.codex
      "codex"
      "-- update"
    ]
    [
      packages.codex
      "codex"
      "exec --output-last-message remote-control start"
    ]
    [
      packages.codex
      "codex"
      "exec --output-schema app-server --output-last-message daemon update"
    ]
    [
      packages.codex
      "codex"
      "app-server --cloud-skills-snapshot daemon generate-json-schema --out start"
    ]
    [
      packages.codex
      "codex"
      "-i a.png update"
    ]
    [
      packages.codex
      "codex"
      "help update"
    ]
    # T3 Connect's own subcommands (sign-in, link) and any help.
    [
      packages.t3
      "t3"
      "connect status"
    ]
    [
      packages.t3
      "t3"
      "connect --headless true status"
    ]
    [
      packages.t3
      "t3"
      "connect --base-dir /x link --help"
    ]
    [
      (packages.t3-nightly or null)
      "t3"
      "connect request status"
    ]
    [
      (packages.t3-nightly or null)
      "t3"
      "connect request cancel"
    ]
    [
      (packages.t3-nightly or null)
      "t3"
      "environment name"
    ]
    # The guard turned off.
    [
      (packages.t3.override { allowUpstreamService = true; })
      "t3"
      "update"
    ]
  ];
in
allowed
