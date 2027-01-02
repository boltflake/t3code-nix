# t3code-nix doctor: why isn't T3 Code working? Read-only: it never writes
# outside a throwaway folder and never needs sudo. It runs no provider or
# t3 except claude's own `doctor`, in a throwaway HOME, to ask whether a
# machine policy keeps claude's updates off (claude may contact its servers
# there); versions come from store paths. Exit status 1 if there's a problem.
#
# What this build knows comes from its data file (sourced below): CHANNEL,
# NIXPKGS (unstable, or stable for the NixOS-stable set), ELECTRON (the
# desktop app's Electron and why, empty without one), VERSION, CLI (this
# build's t3), APP (the app as installed) and APP_INNER (the app Home
# Manager's nixGL wraps, empty without nixGL; both empty when the module
# installs no app, or the package has no store path), CLI_INSTALLED (yes, no
# or unknown: whether the module installs CLI), SERVER (on, off or unknown),
# SERVER_HOME (the server's T3CODE_HOME, empty for ~/.t3), SERVER_USERS
# (whose session runs it, space-separated; empty: every user that isn't a
# system one),
# CACHE_URL, CACHE_KEY (empty: no cache configured), PROVIDERS (lines "driver
# name version storepath command", storepath and command `-` when there's
# none), MODULE (nixos, home-manager, or empty for the flake's package),
# UNIT_DESCRIPTION (the Description= this flake's t3code-server units
# carry), and for Home Manager's doctor, USER_UNITS (the folder it writes
# units to), AS_NIXOS_MODULE (yes for Home Manager as a NixOS module) and
# NIXOS_MODULE (yes when this flake's NixOS module is in that system config
# too), and TELEMETRY_APP and TELEMETRY_CLI (on, off or unknown: whether the
# app's and the CLI's wrappers leave usage data on; the app's is none when the
# module installs no app), BROWSER_APP and BROWSER_CLI (on, off or unknown:
# whether the app's and the CLI's wrappers bundle the preview browser; the
# app's is none when the module installs no app), and CLI_UNWRAPPED (the CLI's
# unwrapped package: compared against a running t3code-server's binary to spot
# a server left on an earlier build, and to check whether it honours
# DO_NOT_TRACK, which T3 Code before 0.1.12 ignored), and CLI_ELECTRON and
# CLI_ENTRY (for a desktop app's CLI, the Electron and the server entry in
# CLI_UNWRAPPED's app.asar that it runs, so the two are compared apart; empty
# for the headless CLI).
# T3CODE_DOCTOR_ROOT (tests only) is prefixed to the system paths it reads;
# T3CODE_DOCTOR_USER and T3CODE_DOCTOR_UID (tests only) stand for `id -un`
# and `id -u`.
usage() {
  cat <<'EOF'
usage: t3code-nix doctor [--json]

Inspects this T3 Code installation and prints OK, WARN, or PROBLEM lines.
Read-only, never needs sudo, and exits 1 if any PROBLEM is found.

  --json       print the report as JSON instead of plain text
  -h, --help   show this help and exit
EOF
}

json=0
help=0
while [ $# -gt 0 ]; do
  case $1 in
    --json) json=1; shift ;;
    -h | --help) help=1; shift ;;
    *)
      printf 't3code-nix doctor: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done
if [ "$help" -eq 1 ]; then
  usage
  exit 0
fi

# shellcheck source=/dev/null
. @data@
root=${T3CODE_DOCTOR_ROOT:-}
home=${HOME:-}
# Who runs this, from `id`, not $USER, which the environment can change.
me=${T3CODE_DOCTOR_USER:-$(id -un 2>/dev/null || true)}
uid=${T3CODE_DOCTOR_UID:-$(id -u 2>/dev/null || true)}
MODULE=${MODULE:-}
NIXOS_MODULE=${NIXOS_MODULE:-no}
AS_NIXOS_MODULE=${AS_NIXOS_MODULE:-no}
# The options the fixes name: Home Manager's programs.t3code-nix, or the
# NixOS module's programs.t3code (also for the flake's package). The
# machine-wide ones are the NixOS module's either way.
if [ "$MODULE" = home-manager ]; then
  ns=programs.t3code-nix
  switched="a switch didn't stop it"
  norestart="a switch doesn't restart it"
else
  ns=programs.t3code
  switched="a rebuild doesn't stop it"
  norestart="a rebuild doesn't restart it"
fi
# This system is NixOS (its marker file).
nixos=''
[ ! -e "$root/etc/NIXOS" ] || nixos=1
# A fix for a machine setting the NixOS module makes (claudeCodePolicy,
# binaryCache): $1 the option, $2 what to do elsewhere. Home Manager can't
# make them. With Home Manager as a NixOS module, this flake's NixOS module
# does (it reads this user's config); standalone Home Manager on NixOS needs
# the README's lines in the NixOS config, as the NixOS module can't see it.
machinefix() {
  if [ "$MODULE" != home-manager ]; then
    printf 'on NixOS: programs.t3code.%s = true (the default) and rebuild; elsewhere: %s' "$1" "$2"
  elif [ "$NIXOS_MODULE" = yes ]; then
    printf "this flake's NixOS module does it for you: programs.t3code.%s = true (the default) in the NixOS config, and rebuild" "$1"
  elif [ "$AS_NIXOS_MODULE" = yes ]; then
    printf "Home Manager can't: import this flake's NixOS module in the NixOS config (it covers Home Manager users), and rebuild"
  elif [ -n "$nixos" ]; then
    printf "Home Manager can't, and the NixOS module can't see a standalone Home Manager: add the README's lines for the NixOS config (\"Home Manager on NixOS\") and rebuild"
  else
    printf "Home Manager can't (it's a machine setting): %s" "$2"
  fi
}
# This CPU in T3 Code's download folders, and its dynamic loader.
if [ "$(uname -m)" = aarch64 ]; then
  arch=arm64 ld=$root/lib/ld-linux-aarch64.so.1
else
  arch=x64 ld=$root/lib64/ld-linux-x86-64.so.2
fi
# T3 Code's base folder, resolved as it does (resolveBaseDir): trimmed,
# blank is ~/.t3, and `~` or `~/…` is the home folder; trailing slashes
# dropped so one folder compares equal to itself.
base() {
  local b
  b=$(printf '%s' "$1" | sed -z -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [ -n "$b" ] || b=$home/.t3
  case $b in \~) b=$home ;; \~/* | \~\\*) b=$home/${b:2} ;; esac
  while [ "${b%/}" != "$b" ] && [ "$b" != / ]; do b=${b%/}; done
  printf '%s' "$b"
}
t3home=$(base "${T3CODE_HOME-}")
homes=("$t3home")
labels=("the app and CLI's")
if [ "$SERVER" = on ]; then
  # The server's (programs.t3code.server.home), where systemd expands %h
  # to the home folder and the server runs in it (WorkingDirectory=%h).
  # (The replacement is quoted, so an & in the home folder stays itself.)
  serverhome=$(base "${SERVER_HOME//%h/"$home"}")
  [ "${serverhome#/}" != "$serverhome" ] || serverhome=$home/$serverhome
  if [ "$serverhome" = "$t3home" ]; then
    labels=("the app's, CLI's and server's")
  else
    homes+=("$serverhome")
    labels+=("the server's")
  fi
fi
# $1/$2 as node's path.join makes it, into REPLY: "." and empty parts
# dropped and ".." taken back by text, before any link is followed.
joined() {
  local - IFS=/ p abs='' whole="$1/$2"
  local -a out=()
  set -f
  [ "${1#/}" = "$1" ] || abs=/
  for p in $whole; do
    case $p in
      '' | .) ;;
      ..)
        if [ ${#out[@]} -gt 0 ] && [ "${out[-1]}" != .. ]; then
          unset 'out[-1]'
        elif [ -z "$abs" ]; then out+=(..); fi
        ;;
      *) out+=("$p") ;;
    esac
  done
  REPLY="$abs${out[*]}"
  REPLY=${REPLY:-.}
}
# Every executable file called $1 on PATH, in order, as T3 Code searches it
# (resolveCommandPathForPlatform): each entry trimmed, then any double quotes
# at either end dropped (stripWrappingQuotes; single quotes stay), empty and
# repeated entries skipped, nothing glob-expanded.
on_path() {
  local rest="$PATH:" d f seen=:
  while [ -n "$rest" ]; do
    d=${rest%%:*}
    rest=${rest#*:}
    d=${d#"${d%%[![:space:]]*}"}
    d=${d%"${d##*[![:space:]]}"}
    while [ "${d#\"}" != "$d" ]; do d=${d#\"}; done
    while [ "${d%\"}" != "$d" ]; do d=${d%\"}; done
    [ -n "$d" ] || continue
    case $seen in *":$d:"*) continue ;; esac
    seen="$seen$d:"
    joined "$d" "$1"
    f=$REPLY
    if [ -f "$f" ] && [ -x "$f" ]; then printf '%s\n' "$f"; fi
  done
}
oks=0
warns=0
problems=0
section=''
chk_sec=()
chk_status=()
chk_msg=()
chk_fix=()
note_sec=()
note_msg=()

say() {
  if [ "$json" -eq 1 ]; then
    chk_sec+=("$section")
    chk_status+=("$1")
    chk_msg+=("$2")
    chk_fix+=("${3:-}")
  else
    printf '  %-8s %s\n' "$1" "$2"
    [ -z "${3:-}" ] || printf '  %-8s → %s\n' "" "$3"
  fi
}
ok() { oks=$((oks + 1)); say OK "$1" "${2:-}"; }
warn() { warns=$((warns + 1)); say WARN "$1" "$2"; }
problem() { problems=$((problems + 1)); say PROBLEM "$1" "$2"; }
note() {
  if [ "$json" -eq 1 ]; then
    note_sec+=("$section")
    note_msg+=("$1")
  else
    printf '  (%s)\n' "$1"
  fi
}
emit_json() {
  local i
  {
    for i in "${!chk_status[@]}"; do
      printf '%s\0%s\0%s\0%s\0' "${chk_sec[$i]}" "${chk_status[$i]}" "${chk_msg[$i]}" "${chk_fix[$i]}"
    done
    for i in "${!note_msg[@]}"; do
      printf '%s\0%s\0' "${note_sec[$i]}" "${note_msg[$i]}"
    done
  } | jq -MRs \
    --arg version "${VERSION:-}" \
    --arg channel "${CHANNEL:-}" \
    --arg nixpkgs "${NIXPKGS:-unstable}" \
    --arg module "${MODULE:-}" \
    --arg electron "${ELECTRON:-}" \
    --argjson okCount "$oks" \
    --argjson warnCount "$warns" \
    --argjson problemCount "$problems" \
    --argjson checkCount "${#chk_status[@]}" \
    '
      split("\u0000")[:-1] as $a
      | ($checkCount * 4) as $split
      | {
          schemaVersion: 1,
          version: $version,
          channel: $channel,
          nixpkgs: $nixpkgs,
          module: (if $module == "" then null else $module end),
          electron: (if $electron == "" then null else $electron end),
          ok: ($problemCount == 0),
          summary: {
            ok: $okCount,
            warn: $warnCount,
            problem: $problemCount
          },
          checks: [
            range(0; $split; 4)
            | {
                section: $a[.],
                status: $a[. + 1],
                message: $a[. + 2],
                fix: (if $a[. + 3] == "" then null else $a[. + 3] end)
              }
          ],
          notes: [
            range($split; ($a | length); 2)
            | {
                section: $a[.],
                message: $a[. + 1]
              }
          ]
        }
    '
}
# A value of T3CODE_TELEMETRY_ENABLED or DO_NOT_TRACK as a state, into REPLY,
# so a value itself is never printed: unset (also empty, as T3 Code takes
# it), blank (whitespace only, as the shell's locale reads [:space:]), true,
# false, or rejected (anything else).
# $2 says how it's read: exact (T3 Code's analytics: the ten lowercase
# literals only) or loose (DO_NOT_TRACK as T3 Code reads it: its ends
# trimmed, any case; true, or other).
tstate() { # value, exact|loose
  local v=$1
  if [ -z "$v" ]; then REPLY='unset'; return; fi
  case $v in *[![:space:]]*) ;; *) REPLY=blank; return ;; esac
  if [ "$2" = loose ]; then
    v=${v#"${v%%[![:space:]]*}"}
    v=${v%"${v##*[![:space:]]}"}
    case ${v,,} in 1 | true | yes | on | y) REPLY=true ;; *) REPLY=other ;; esac
    return
  fi
  case $v in
    true | yes | on | 1 | y) REPLY=true ;;
    false | no | off | 0 | n) REPLY=false ;;
    *) REPLY=rejected ;;
  esac
}
# Fixes in the installing module's terms (or package overrides when standalone).
if [ -n "$MODULE" ]; then
  telemetryfix="set $ns.telemetry.enable = false"
  browserfix="set $ns.previewBrowser.enable = true"
  providersfix="set $ns.providers = [ \"codex\" \"claude\" ]"
else
  telemetryfix="drop telemetry = true from the package's .override, or set T3CODE_TELEMETRY_ENABLED=false"
  browserfix="use the package with .override { withPreviewBrowser = true; }"
  providersfix="use the package with .override { providers = [ \"codex\" \"claude\" ]; }"
fi
# Whether this configuration turns usage data off (the app's or the CLI's),
# and what a t3code.service it doesn't configure is told.
telemetryoff=''
[ "${TELEMETRY_APP:-unknown}" != off ] && [ "${TELEMETRY_CLI:-unknown}" != off ] || telemetryoff=1
tsvc=''
switchname="$ns.telemetry.enable"
[ -n "$MODULE" ] || switchname="this build's telemetry setting"
[ -z "$telemetryoff" ] || tsvc="; $switchname doesn't configure that service, so it may send usage data"
tcli=''
[ -z "$telemetryoff" ] || tcli="; this build's telemetry setting may not apply to it"
# Whether $1 (a store path) is this configuration's app: as installed, or
# the app inside Home Manager's nixGL wrapper.
ourapp() { [ -n "${APP:-}" ] && { [ "$1" = "$APP" ] || { [ -n "${APP_INNER:-}" ] && [ "$1" = "$APP_INNER" ]; }; }; }
# DO_NOT_TRACK's state for a line: set (an opt-out), unset, or other.
dntname() { case $1 in true) REPLY='set' ;; unset) REPLY='unset' ;; *) REPLY="set, but not to an opt-out" ;; esac; }
# "name-1.2.3" from a store path's base name, without the hash.
store_name() { local b=${1#/nix/store/}; b=${b%%/*}; printf '%s' "${b#*-}"; }

if [ "$json" -eq 0 ]; then
  if [ "${NIXPKGS:-unstable}" = stable ]; then
    echo "t3code-nix doctor (T3 Code $VERSION, $CHANNEL channel, on NixOS stable)"
  else
    echo "t3code-nix doctor (T3 Code $VERSION, $CHANNEL channel)"
  fi
  [ -z "${ELECTRON:-}" ] || echo "$ELECTRON"
  echo
fi
# The flake's own doctor (no module) knows only its default packages.
standalone=''
[ -n "$MODULE" ] || standalone="; this doctor knows this flake's default packages, not one you overrode"
section=providers
if [ "$json" -eq 0 ]; then
  echo "Providers (looked up on this terminal's PATH; T3 Code takes yours from your login"
  echo "shell, which is usually the same, and falls back to the ones it bundles):"
fi
while read -r driver name pver path command; do
  [ -n "$driver" ] || continue
  if [ "$command" = - ]; then
    # Cursor: T3 Code drives it through its own SDK; no command is looked up.
    ok "$name: built into T3 Code (its SDK); nothing to find on PATH"
    continue
  fi
  # Antigravity: a runtime T3 Code downloaded itself (in a T3 home) comes
  # before PATH, for whatever uses that home.
  if [ "$driver" = antigravity ]; then
    left=0
    for i in "${!homes[@]}"; do
      if [ -e "${homes[$i]}/tools/antigravity-acp/linux-$arch/active.json" ]; then
        warn "$name: ${labels[$i]} T3 Code uses the runtime it downloaded into ${homes[$i]}/tools/antigravity-acp, not PATH or the bundled one" \
          "remove that download in T3 Code's provider settings (or delete the folder while T3 Code is stopped) to use the bundled one"
      else
        left=1
      fi
    done
    # Every home has its own: PATH doesn't matter to any of them.
    [ "$left" = 1 ] || continue
  fi
  # On PATH, the first candidate T3 Code accepts: for antigravity, only the
  # `agy` CLI itself (isAntigravityCli: the real file's name, in any case)
  # or a server with its localharness_external beside it.
  found=''
  while read -r candidate; do
    [ -n "$candidate" ] || continue
    if [ "$driver" = antigravity ]; then
      r=$(readlink -f -- "$candidate")
      h=$(dirname -- "$r")/localharness_external
      n=$(basename -- "$r")
      case ${n,,} in
        agy | antigravity | agy.exe | agy.cmd | agy.bat | antigravity.exe | antigravity.cmd | antigravity.bat) ;;
        *) [ -f "$h" ] && [ -x "$h" ] || continue ;;
      esac
    fi
    found=$candidate
    break
  done < <(on_path "$command")
  if [ -n "$found" ]; then
    real=$(readlink -f -- "$found")
    if [ "$path" != - ] && [ "${real#"$path"/}" != "$real" ]; then
      ok "$name $pver (bundled)"
      continue
    fi
    case $real in
      /nix/store/*)
        other=$(store_name "$real")
        what="from another Nix package ($other, $found)"
        [ "$other" != "$name-$pver" ] || what="from another build of the same version ($found)"
        fix="fine if you want that one; otherwise take it out of your packages so the bundled one is used" ;;
      *)
        what="installed outside Nix ($found; version not checked)"
        fix="if it's an old self-installed copy (a provider's own updater puts them in your home, for example in ~/.local/bin, ~/.grok/bin or ~/.opencode/bin), delete it so the bundled one is used" ;;
    esac
    if [ "$path" != - ]; then
      warn "$name: T3 Code uses your $command, $what, not the bundled $pver" "$fix"
    else
      ok "$name: your own $command, $what (not bundled in this build)"
    fi
  elif [ "$path" = - ]; then
    ok "$name: not bundled in this build, and no $command on PATH (T3 Code lists it as not installed)"
  elif [ -e "$path" ]; then
    ok "$name $pver (bundled)"
  else
    warn "$name $pver is bundled, but isn't installed here" \
      "install T3 Code ($ns.enable, or this flake's t3code package) and run the doctor that comes with it"
  fi
done <<< "$PROVIDERS"
if [ "${BUNDLED_COUNT:-0}" -eq 0 ]; then
  ok "no providers are bundled in this build; T3 Code uses the ones on your PATH$standalone" \
    "to bundle some, $providersfix"
fi
for h in "${homes[@]}"; do
  [ ! -e "$h/tools/codex/active.json" ] ||
    note "T3 Code also has its own Codex download in $h/tools/codex, used when the codex above doesn't fit it."
done
# A daemon package an unwrapped codex (0.157 or later, daemon auto-start on)
# set up, perhaps on another machine with this ~/.codex copied across. The
# TUI's /daemon menu can update it outside Nix (openai/codex#41188).
codexhome=${CODEX_HOME:-$home/.codex}
daemonpkg=$codexhome/packages/app-server-daemon
jstr() { grep -o "\"$2\":\"[^\"]*\"" <<< "$1" | head -1 | cut -d'"' -f4; } # json, key
jnum() { grep -o "\"$2\":[0-9]*" <<< "$1" | head -1 | cut -d: -f2; }        # json, key
# Such a package runs two processes, each recorded in app-server-daemon/:
# the daemon (daemon.pid) and its update loop (daemon-updater.pid, which
# outlives `codex app-server daemon stop`). codexproc prints the PID a record
# names when that PID is still the recorded process, checked as codex checks
# it, and is a codex from outside the Nix store running KIND. So a reused
# PID, even another codex home's daemon, or a record copied from another
# machine is never named.
codexproc() { # record file, daemon|loop
  local -a a f
  local rec pid boot ticks st legacy state started exe arg
  rec=$(< "$codexhome/app-server-daemon/$1") || return 1
  pid=$(jnum "$rec" pid)
  [ -n "$pid" ] || return 1
  boot=$(jstr "$rec" bootId)
  ticks=$(jnum "$rec" startTicks)
  if [ -n "$boot$ticks" ]; then
    # codex 0.156 and later: this boot's ID, and the start time in clock
    # ticks (field 22 of /proc/PID/stat).
    [ "$boot" = "$(< /proc/sys/kernel/random/boot_id)" ] || return 1
    st=$(< "/proc/$pid/stat") || return 1
    read -ra f <<< "${st##*) }"
    [ "${f[19]-}" = "$ticks" ] || return 1
  else
    # Older records: the start time as `ps -o lstart=` prints it, and not a
    # zombie. Only a process a codex before 0.156 started, still running,
    # has one; once none can be left, this branch (and procps) can go.
    legacy=$(jstr "$rec" processStartTime)
    [ -n "$legacy" ] || return 1
    read -r state started < <(ps -p "$pid" -o stat= -o lstart=) || return 1
    [ "${state#Z}" = "$state" ] && [ "$started" = "$legacy" ] || return 1
  fi
  # A codex executable outside the store (even once deleted), run with that
  # process's own arguments.
  exe=$(readlink "/proc/$pid/exe") || return 1
  exe=${exe% (deleted)}
  [ "${exe##*/}" = codex ] && [ "${exe#/nix/store/}" = "$exe" ] || return 1
  mapfile -d '' a < "/proc/$pid/cmdline" || return 1
  [ "${a[1]-}" = app-server ] || return 1
  if [ "$2" = loop ]; then
    [ "${a[2]-}" = daemon ] && [ "${a[3]-}" = pid-update-loop ] || return 1
  else
    for arg in "${a[@]:2}"; do [ "$arg" != --managed-daemon ] || break; done
    [ "${arg-}" = --managed-daemon ] || return 1
  fi
  echo "$pid"
}
# 2>/dev/null: a missing record, or a PID gone since it was recorded, is no
# error.
daemonpid=$(codexproc daemon.pid daemon 2>/dev/null)
loop=$(codexproc daemon-updater.pid loop 2>/dev/null)
if [ -n "$daemonpid" ]; then
  warn "codex: Codex's background server from outside Nix is running (PID $daemonpid, from $codexhome/app-server-daemon/daemon.pid)" \
    "\`codex app-server daemon stop\` (or \`kill $daemonpid\`)"
fi
if [ -n "$loop" ]; then
  updates=''
  [ ! -e "$daemonpkg" ] || updates="; it keeps updating the copy in $daemonpkg"
  warn "codex: a Codex update loop from outside Nix is running (PID $loop, from $codexhome/app-server-daemon/daemon-updater.pid)$updates" \
    "\`kill $loop\` (\`codex app-server daemon stop\` leaves it running)"
fi
if [ -e "$daemonpkg" ] || [ -L "$daemonpkg" ]; then
  warn "codex: $daemonpkg is a Codex daemon package folder made outside this flake's wrapper (by another codex install, an app's own Codex download, or a ~/.codex copied from another machine); codex's /daemon menu can install a Codex into it" \
    "if nothing outside Nix uses it, end what runs from it first (above), then delete the folder"
fi
# claude reads its update switches from settings files too, so a project's
# .claude/settings.json can turn the wrapper's off; only its machine policy
# (under /etc/claude-code) holds them. claude itself says whether it does:
# its `doctor`, run without the wrapper's settings, reports DISABLE_UPDATES
# only when the policy sets it, and fails on a policy it can't read.
cpath=$(awk '$1 == "claudeAgent" && $4 != "-" { print $4 }' <<< "$PROVIDERS")
if [ -n "$cpath" ]; then
  exe=$(sed -n 's/^exec .*"\(\/nix\/store\/[^"]*\)".*/\1/p' "$cpath/bin/claude" 2> /dev/null | tail -1)
  [ -n "$exe" ] || exe=$cpath/bin/claude
  fixpolicy=$(machinefix claudeCodePolicy "put {\"env\":{\"DISABLE_UPDATES\":\"1\",\"DISABLE_AUTOUPDATER\":\"1\",\"DISABLE_INSTALLATION_CHECKS\":\"1\"}} in /etc/claude-code/managed-settings.d/10-t3code-nix.json")
  cantask="claude-code: couldn't ask claude whether a machine policy keeps its updates off"
  if [ ! -x "$exe" ]; then
    warn "$cantask: this doctor's claude ($exe) isn't on this machine" \
      "run the doctor of the build you use (t3code-nix doctor from your system, or nix run with the same revision)"
  elif ! tmp=$(mktemp -d 2> /dev/null); then
    warn "$cantask: no temporary folder for it" "check TMPDIR"
  else
    policyout=$(cd "$tmp" && env -i HOME="$tmp" PATH="$PATH" ${root:+T3CODE_DOCTOR_ROOT="$root"} timeout 30 "$exe" doctor < /dev/null 2>&1) || true
    rm -rf "$tmp"
    case $policyout in
      *"Auto-updates: disabled (set by env: DISABLE_UPDATES)"*)
        ok "claude-code: its machine policy keeps its updates off" ;;
      *"Auto-updates: "*)
        warn "claude-code: no machine policy turns its updates off, so a project's .claude/settings.json can turn the wrapper's update switches off and let claude update itself outside Nix" "$fixpolicy" ;;
      *"/etc/claude-code"* | *"anaged settings"* | *"anaged-settings"*)
        problem "claude-code: claude rejects its machine policy: $(grep -m1 -i 'managed\|/etc/claude-code' <<< "$policyout" | cut -c1-300)" \
          "fix or remove that file; $fixpolicy" ;;
      *)
        warn "$cantask: its doctor said $(grep -m1 -v '^[[:space:]]*$' <<< "$policyout" | cut -c1-200 || true)" \
          "run claude doctor yourself to see why" ;;
    esac
  fi
fi
note "A binary path set in T3 Code's own provider settings comes before all of this."
section=system
if [ "$json" -eq 0 ]; then
  echo
  echo "This system:"
fi

# The binary cache. An untrusted user's own nix.conf and NIX_CONFIG don't
# reach the daemon, so for them only the system's settings count.
if [ "${NIXPKGS:-unstable}" = stable ]; then
  # Informational: the cache holds only the default (unstable) packages.
  ok "binary cache: NixOS stable isn't in it, so it's built locally (nothing to do)"
elif [ -z "$CACHE_KEY" ]; then
  ok "binary cache: this build has none configured (nothing to do)"
elif ! command -v nix >/dev/null; then
  warn "binary cache: can't check, nix isn't on PATH" "run this from a shell where nix works"
else
  nixc() { nix --extra-experimental-features nix-command "$@" 2>/dev/null; }
  trusted=unknown
  if info=$(nixc store info --json); then
    if grep -q '"trusted": *\(true\|1\)' <<< "$info"; then trusted=yes; else trusted=no; fi
  fi
  system() { NIX_USER_CONF_FILES=/dev/null NIX_CONFIG='' nixc config show "$1"; }
  # $2 among the words of $1, ignoring a trailing slash and a ?query
  # (substituters are often written with ?priority=N).
  has() {
    local - x
    set -f
    for x in $1; do x=${x%%\?*}; [ "${x%/}" != "${2%/}" ] || return 0; done
    return 1
  }
  allowed='' mine=''
  read_conf() {
    if [ "$trusted" = yes ]; then
      subs=$(nixc config show substituters) && keys=$(nixc config show trusted-public-keys)
    else
      # The daemon takes an untrusted user's own substituters only when the
      # system lists them in trusted-substituters, and only the system's keys.
      subs=$(system substituters) && keys=$(system trusted-public-keys) \
        && allowed=$(system trusted-substituters) && mine=$(nixc config show substituters)
    fi
  }
  if ! read_conf; then
    warn "binary cache: can't check (\`nix config show\` failed)" "run \`nix config show substituters\` to see why"
  else
    has_url='' has_key='' allowed_url=''
    ! has "$subs" "$CACHE_URL" || has_url=1
    [ "$trusted" = yes ] || ! has "$allowed" "$CACHE_URL" || allowed_url=1
    [ -z "$allowed_url" ] || ! has "$mine" "$CACHE_URL" || has_url=1
    ! has "$keys" "$CACHE_KEY" || has_key=1
    # A multi-user Nix reads nix.conf at its daemon's start; a single-user one
    # at each command.
    daemonfix=''
    [ ! -S "$root/nix/var/nix/daemon-socket/socket" ] || daemonfix=", then restart the Nix daemon (\`sudo systemctl restart nix-daemon\`)"
    fix=$(machinefix binaryCache "add $CACHE_URL and its key to /etc/nix/nix.conf (extra-substituters, extra-trusted-public-keys)$daemonfix")
    if [ -n "$has_url" ] && [ -n "$has_key" ]; then
      ok "binary cache: $CACHE_URL is set up"
    elif [ -n "$allowed_url" ] && [ -n "$has_key" ]; then
      warn "binary cache: the system allows $CACHE_URL (trusted-substituters) and has its key, but you don't use it" \
        "accept the flake's own settings when Nix asks, or add it to extra-substituters in ~/.config/nix/nix.conf"
    elif [ "$trusted" = yes ]; then
      warn "binary cache: not set up; you're a trusted user, so the flake's own settings work when you accept them" "$fix"
    elif [ "$trusted" = no ]; then
      problem "binary cache: not set up for the system, and you aren't a trusted user, so the flake's own settings are ignored and everything builds locally" "$fix"
    else
      warn "binary cache: not set up for the system, and the Nix daemon couldn't be asked whether you're a trusted user" "$fix"
    fi
  fi
fi

# The dynamic loader: nix-ld's (runtimeCompat), NixOS's stub, or another
# Linux's own, where upstream's downloads run anyway.
link=$(readlink "$ld" 2>/dev/null) || link=''
if [ "${link#*nix-ld}" != "$link" ]; then
  loader=nix-ld
elif [ -e "$root/etc/NIXOS" ]; then
  loader=none
else
  loader=system
fi

# Upstream's own service, and ours.
# (Trailing slashes off: systemd reports paths with single ones.)
nosl() { local p=$1; while [ "${p%/}" != "$p" ] && [ "$p" != / ]; do p=${p%/}; done; printf '%s' "$p"; }
# The user manager's unit search path, in its order: systemd builds it to a
# fixed layout (path-lookup.c), so it names your own folders exactly, as the
# manager has them (a shell's XDG_* can differ). Its first two entries are
# your config and runtime folders' .control ones, and your data folder comes
# right after your runtime folder's generator one (when the list has it, and
# it's under your home folder). Without it (no user bus), or
# with an entry systemctl quoted (a space or a shell character in a path,
# which a plain split would break), this shell's folders stand in.
# Your home folder, for the patterns below: without its trailing slashes, and
# never empty (an empty one would make "$uhome"/* match every folder).
uhome=$(nosl "$home")
[ -n "$uhome" ] && [ "$uhome" != / ] || uhome=/nonexistent-home
unitpath=()
upanswer=$(systemctl --user show -p UnitPath --value 2>/dev/null || true)
case $upanswer in *[\"\'\\]*) upanswer='' ;; esac
read -r -a unitpath <<< "$upanswer"
shellunits=$(nosl "${XDG_CONFIG_HOME:-$uhome/.config}")/systemd/user
userunits=$shellunits
dataunits=$(nosl "${XDG_DATA_HOME:-$uhome/.local/share}")/systemd/user
# Your runtime folder.
rt=$(nosl "${XDG_RUNTIME_DIR:-/run/user/$uid}")
# (The shape: two .control entries, then the runtime folder's transient one,
# which systemd always adds for a user manager; a SYSTEMD_UNIT_PATH override
# doesn't have it.)
if [ "${#unitpath[@]}" -ge 3 ] && [ "${unitpath[0]%/systemd/user.control}" != "${unitpath[0]}" ] \
  && [ "${unitpath[1]%/systemd/user.control}" != "${unitpath[1]}" ] \
  && [ "${unitpath[2]}" = "${unitpath[1]%/user.control}/transient" ]; then
  userunits=${unitpath[0]%.control}
  rt=${unitpath[1]%/systemd/user.control}
  # Your data folder only from the list (this shell's may differ, and name
  # a shared one): none when the list has none under your home folder.
  dataunits=/nonexistent-data-home
  next=''
  for x in "${unitpath[@]}"; do
    if [ -n "$next" ]; then
      # Only under your home folder: when the data home is left out (a
      # duplicate, an older systemd), the next entry is an XDG_DATA_DIRS one,
      # perhaps shared.
      case $x in
        */flatpak/* | "$uhome"/.nix-profile/* | "$uhome"/.local/state/nix/profile/*) ;;
        "$uhome"/*) dataunits=$x ;;
      esac
      break
    fi
    [ "$x" != "$rt/systemd/generator" ] || next=1
  done
fi
# The folder Home Manager writes units to (USER_UNITS, its xdg.configHome;
# `~/` is the home folder), which can differ from systemd's config folder.
ownunits=${USER_UNITS:-$userunits}
case $ownunits in \~/*) ownunits=$uhome/${ownunits:2} ;; esac
ownunits=$(nosl "$ownunits")
# The kind of folder a unit file is in, by its folder exactly (REPLY):
# systemd's folders for every user first (an XDG folder can be one of them),
# then yours as systemd has them, then by what the folder is (a profile's,
# the system's, under your home folder), whatever XDG list holds it: a
# folder's place in a search list doesn't say who put a unit there. A system
# folder may sit under the tests' root.
unitkind() {
  local d sys
  d=$(nosl "${1%/*}")
  sys=${d#"$root"}
  case $sys in
    /etc/systemd/user) REPLY=global-config; return ;;
    /run/systemd/user) REPLY=global-runtime; return ;;
    /usr/lib/systemd/user | /usr/local/lib/systemd/user | /usr/share/systemd/user | /usr/local/share/systemd/user | /etc/xdg/systemd/user)
      REPLY=global-vendor; return ;;
  esac
  case $d in
    "$userunits") REPLY=own-config; return ;;
    "$userunits".control | "$rt"/systemd/user.control) REPLY=own-control; return ;;
    "$userunits".attached) REPLY=own-attached; return ;;
    "$rt"/systemd/user.attached) REPLY=own-attached-runtime; return ;;
    "$rt"/systemd/user) REPLY=own-runtime; return ;;
    "$rt"/systemd/transient) REPLY=own-transient; return ;;
    "$rt"/systemd/generator | "$rt"/systemd/generator.early | "$rt"/systemd/generator.late) REPLY=own-generator; return ;;
    "$dataunits") REPLY=own-data; return ;;
    # Home Manager's unit folder, and this shell's config folder (where
    # upstream's installer may write, if the manager's differs).
    "$ownunits") REPLY=own-hm; return ;;
    "$shellunits") REPLY=own-shell; return ;;
  esac
  case $sys in
    /etc/profiles/per-user/"$me"/*) REPLY=profile; return ;;
    /run/current-system/* | /nix/var/nix/profiles/default/* | /nix/store/*) REPLY=global-vendor; return ;;
  esac
  case $d in
    "$uhome"/.nix-profile/* | "$uhome"/.local/state/nix/profile/* | /nix/var/nix/profiles/per-user/"$me"/*) REPLY=own-profile ;;
    "$uhome"/*) REPLY=own-home ;;
    *) REPLY=unknown ;;
  esac
}
# One value a line, in systemd's order (LoadState, ActiveState, FragmentPath,
# whatever order they're asked in).
mapfile -t unitstate < <(systemctl --user show t3code-server.service -p LoadState -p ActiveState -p FragmentPath --value 2>/dev/null || true)
state="${unitstate[0]-} ${unitstate[1]-}"
fragment=${unitstate[2]-}
running=''
case "$state" in *" active" | *" activating") running=1 ;; esac
# t3code.service: upstream's, or a Nix module's. What counts is the unit
# systemd loaded (a copy elsewhere doesn't run): systemd is asked first, and
# only without an answer (no user bus) are the files in this shell's config
# folder and Home Manager's looked at (each file once, however its folder is
# spelt).
mapfile -t upstate < <(systemctl --user show t3code.service -p LoadState -p ActiveState -p FragmentPath --value 2>/dev/null || true)
upload=${upstate[0]-} upactive=${upstate[1]-} upfragment=${upstate[2]-}
upnotloaded=''
if [ "$upload" = masked ]; then
  units=()
  # A mask without --now leaves it running.
  case $upactive in
    active | activating) warn "t3code.service is masked, but still running" \
      "stop it with \`systemctl --user stop t3code.service\`" ;;
    *) ok "t3code.service is masked (not in use)" ;;
  esac
elif [ -n "$upfragment" ]; then
  # (A system path under the tests' root, as for t3code-server.)
  case $upfragment in /etc/*) upfragment=$root$upfragment ;; esac
  units=("$upfragment")
else
  units=("$userunits/t3code.service")
  for x in "$ownunits" "$shellunits"; do
    seen=''
    for u in "${units[@]}"; do [ ! "$u" -ef "$x/t3code.service" ] && [ "$u" != "$x/t3code.service" ] || seen=1; done
    [ -n "$seen" ] || units+=("$x/t3code.service")
  done
  # systemd answered and has none: a file there isn't loaded.
  [ "$upload" != not-found ] || upnotloaded=1
fi
found=''
[ "$upload" != masked ] || found=1
# Its file deleted and systemd reloaded while it ran: systemd has no unit by
# that name, and the process runs on.
if [ "$upload" = not-found ]; then
  case $upactive in
    active | activating)
      found=1
      warn "t3code.service is still running, though its unit file is gone$tsvc" \
        "stop it with \`systemctl --user stop t3code.service\`" ;;
  esac
fi
# Home Manager's own server beside this flake's: the Home Manager module
# allows only one of them; beside the NixOS module's, other ports and T3
# homes also do (a standalone doctor can't tell which: off only).
nixunitfix="turn one of them off (Home Manager's own programs.t3code.server, or the server.enable of the module whose t3code-server this is)"
[ "${MODULE:-}" != nixos ] || nixunitfix="$nixunitfix, or give them different ports and T3 homes"
for unit in "${units[@]}"; do
  if [ ! -e "$unit" ]; then
    # Loaded from a file removed since (no daemon-reload): still running.
    case "$unit $upactive" in
      "$upfragment active" | "$upfragment activating")
        found=1
        warn "t3code.service is still running, from a unit file that's gone ($unit)$tsvc" \
          "stop it with \`systemctl --user stop t3code.service\`, then \`systemctl --user daemon-reload\`" ;;
    esac
    continue
  fi
  found=1
  remove="\`t3 service uninstall\`, or \`systemctl --user disable --now t3code.service\` and delete $unit; $ns.server is the Nix-managed one"
  # By its folder's kind (unitkind): one in systemd's folders for every user
  # isn't yours to delete; a profile's is a package in a config, whoever put
  # it there; one in your runtime folder (systemd-run --user, edit --runtime)
  # is yours, gone at logout, or once disabled and deleted; a generator's
  # there comes back from it; your config and data folders' are yours.
  everyone="it's installed for every user ($unit): have it removed from the system's configuration; $ns.server is the Nix-managed one"
  unitkind "$unit"
  case $REPLY in
    # Where upstream's installer writes it.
    own-config) ;;
    own-control | own-data | own-hm | own-shell | own-home)
      remove="\`systemctl --user disable --now t3code.service\` and delete $unit; $ns.server is the Nix-managed one" ;;
    own-attached)
      remove="it's attached as a portable service of yours ($unit): \`portablectl --user detach --now\` its image (stopping it first); $ns.server is the Nix-managed one" ;;
    own-attached-runtime)
      remove="it's attached as a portable service of yours, until logout ($unit): \`portablectl --user detach --runtime --now\` its image (stopping it first); $ns.server is the Nix-managed one" ;;
    global-*) remove=$everyone ;;
    own-generator)
      remove="a generator writes it into your runtime folder ($unit), so it comes back at each daemon-reload: find the generator that writes it; $ns.server is the Nix-managed one" ;;
    own-runtime | own-transient)
      remove="it's a runtime unit of yours ($unit): \`systemctl --user disable --runtime --now t3code.service\`, delete it if it's still there, then \`systemctl --user daemon-reload\`; $ns.server is the Nix-managed one" ;;
    profile)
      remove="it comes from a package in your NixOS per-user profile ($unit): remove that package (users.users.<you>.packages in the NixOS config, or Home Manager's home.packages with useUserPackages; then rebuild); $ns.server is the Nix-managed one" ;;
    own-profile)
      remove="it comes from a package in your own Nix profile ($unit): remove that package (Home Manager's home.packages, or \`nix profile remove\`); $ns.server is the Nix-managed one" ;;
    *) remove="it's not in one of your folders or systemd's own for every user ($unit), so whose it is isn't known here: remove it wherever it was installed from; $ns.server is the Nix-managed one" ;;
  esac
  if [ -n "$upnotloaded" ]; then
    # Of either kind: systemd has no t3code.service, so this one doesn't run.
    ok "t3code.service ($unit) is there, but systemd hasn't loaded it (a copy left over, or not yet reloaded)"
  # Upstream's runs its own download in ~/.t3; one that runs from the store
  # is a Nix module's (Home Manager's own programs.t3code.server, most
  # likely): no uninstall advice for it. (Spaces around `=`, systemd's
  # prefixes -@:+! and quotes allowed.)
  elif grep -qsE "^[[:space:]]*ExecStart[[:space:]]*=[[:space:]]*[-@:+!]*[\"']?/nix/store/" "$unit"; then
    if [ "$SERVER" = on ] || [ -n "$running" ]; then
      warn "t3code.service ($unit) runs a T3 Code from Nix (Home Manager's own programs.t3code.server, likely), beside t3code-server: on the same port or T3 home, the two contend$tsvc" \
        "$nixunitfix"
    else
      ok "t3code.service ($unit) runs a T3 Code from Nix (Home Manager's own programs.t3code.server, likely), not upstream's download$tsvc"
    fi
  else
    # Judged by the unit file: a drop-in can change what it runs.
    checkfirst="check what it runs first (\`systemctl --user cat t3code.service\`; this goes by its unit file, not drop-ins); $remove"
    if [ "$loader" = none ]; then
      problem "upstream's service is installed ($unit), and without nix-ld its downloaded T3 Code can't start$tsvc" "$checkfirst"
    else
      warn "upstream's service is installed ($unit): it runs T3 Code's own download, updated outside Nix, without the bundled providers$tsvc" \
        "fine if you set it up on purpose (cli.allowUpstreamService); otherwise $checkfirst"
    fi
  fi
done
[ -n "$found" ] || ok "upstream's own service: not installed"

case $loader in
  nix-ld) ok "runtimeCompat (nix-ld): on" ;;
  none) ok "runtimeCompat (nix-ld): off (needed only for upstream's own service, or when another machine's T3 Code connects here over SSH and finds no t3 of its own version here)" ;;
  *) ok "runtimeCompat: not needed (not NixOS: this system's own loader runs T3 Code's downloads)" ;;
esac

# The two t3code-server units this flake writes: the NixOS module's, in /etc
# (for every user), and Home Manager's, in the folder Home Manager writes
# units to (USER_UNITS; else the config folder), which systemd reads first.
# Whose a unit is comes from the file itself: this flake's carry its
# Description (only that line is read, nothing printed); a file in the same
# place without it is someone else's.
sysunit=$root/etc/systemd/user/t3code-server.service
ownunit=$ownunits/t3code-server.service
ours() { grep -qsxF -- "Description=$UNIT_DESCRIPTION" "$1"; }
if ours "$sysunit"; then
  systemwide="the NixOS module's" sysfix="programs.t3code.server in the NixOS config"
elif [ -n "$nixos" ]; then
  systemwide="a system-wide one, not t3code-nix's" sysfix="whatever in the NixOS config writes it"
else
  systemwide="a system-wide one, not t3code-nix's" sysfix="remove $sysunit"
fi
if ours "$ownunit"; then
  ownlabel="your own, from Home Manager" ownfix="programs.t3code-nix.server in Home Manager's"
else
  ownlabel="your own, not t3code-nix's" ownfix="remove $ownunit"
fi
# Whose unit systemd loaded, from its file: "nixos" or "home-manager" (this
# flake's, in /etc or your folder), "system" or "user" (someone else's
# there), "foreign" (someone else's anywhere else), or empty (no user bus,
# or this flake's somewhere else).
loadedby=''
if [ -n "$fragment" ]; then
  unitkind "$fragment"
  case $REPLY in
    global-config) if ours "$root$fragment"; then loadedby=nixos; else loadedby=system; fi ;;
    own-config | own-hm) if ours "$fragment"; then loadedby="home-manager"; else loadedby=user; fi ;;
    *) ours "$fragment" || ours "$root$fragment" || loadedby=foreign ;;
  esac
fi
# A unit whose file is gone (removed while it ran, with no switch to stop
# it) can't be read: whose it was is unknown, so the usual checks apply
# (it's still running from before).
[ -z "$fragment" ] || [ -e "$root$fragment" ] || [ -e "$fragment" ] || loadedby=''
# The unit is there for every user, and skipped (by ConditionUser) for one
# it isn't for: one not in server.users, or with none named, a system user
# (UID below 1000, systemd's @system). Worked out here, not from systemd,
# which keeps a skipped condition's result until the next start (a rebuild
# included). (Who you are, $me and $uid, is set at the top.)
notyours='' forwhom=''
if [ "$MODULE" = home-manager ]; then
  # Home Manager's unit is yours alone: no ConditionUser.
  forwhom="you"
elif [ -n "$SERVER_USERS" ]; then
  forwhom="$SERVER_USERS (programs.t3code.server.users)"
  # By name, or as systemd does, by the UID a name stands for.
  notyours=1
  read -ra listed <<< "$SERVER_USERS"
  for u in "${listed[@]}"; do
    if [ "$u" = "$me" ] || { [ -n "$uid" ] && [ "$(id -u -- "$u" 2>/dev/null || true)" = "$uid" ]; }; then notyours=''; fi
  done
else
  forwhom="every user that isn't a system user (programs.t3code.server.users is empty)"
  case "$uid" in '' | *[!0-9]*) ;; *) [ "$uid" -ge 1000 ] || notyours=1 ;; esac
fi
[ -n "$me" ] || notyours=
# Inspect a running t3code-server once (when it is this flake's unit): its live
# binary (cmdline's first argument, and its second, the server entry when the
# binary is an app's Electron) and starting telemetry environment (only those
# two variables; nothing else is read out or printed, and its environmentFile
# never is), verified against a second MainPID read so a restarted process
# isn't misattributed. Its environment may hold secrets, so all reads and state
# classification stay out of a trace (bash -x).
serverours=''
case $loadedby in nixos | home-manager) serverours=1 ;; esac
server_mine=''
if [ -n "$serverours" ] && [ -n "$MODULE" ] && [ "$loadedby" = "$MODULE" ] && [ "$SERVER" = on ] && [ -z "$notyours" ]; then
  server_mine=1
fi
sread='' sstate='' sdntstate='' server_arg0='' server_arg1=''
xtrace=''
case $- in *x*) xtrace=1; set +x ;; esac
if [ -n "$running" ] && [ -n "$serverours" ]; then
  pid=$(systemctl --user show -p MainPID --value t3code-server.service 2>/dev/null || true)
  senv='' sdnt='' shas=''
  case $pid in
    '' | 0 | *[!0-9]*) ;;
    *)
      # Read once, whole or not at all (an unreadable one is unknown). A
      # process that is still the wrapper's shell, before its exec, hasn't
      # the server's environment or live binary yet: unknown too.
      environ=$root/proc/$pid/environ
      args=()
      if [ -r "$root/proc/$pid/cmdline" ]; then
        { mapfile -d '' -n 2 -t args < "$root/proc/$pid/cmdline"; } 2>/dev/null || true
      fi
      arg0=${args[0]-} arg1=${args[1]-} args=()
      # Only a t3code-unwrapped app's server entry; any other argument is dropped here.
      if [[ ! $arg1 =~ ^/nix/store/[0-9a-df-np-sv-z]{32}-t3code-unwrapped(-[0-9]+(\.[0-9]+)+([.-][0-9A-Za-z]+)*/libexec/t3code|-nightly-[0-9]+(\.[0-9]+)+([.-][0-9A-Za-z]+)*/libexec/t3code-nightly)/resources/app\.asar/apps/server/dist/bin\.mjs$ ]]; then
        arg1=''
      fi
      case ${arg0##*/} in
        bash | sh) ;;
        *)
          entries=()
          if mapfile -d '' -t entries < <(cat -- "$environ" 2> /dev/null) && wait $!; then
            sread=1
            for entry in "${entries[@]}"; do
              case $entry in
                T3CODE_TELEMETRY_ENABLED=*) senv=${entry#*=} shas=1 ;;
                DO_NOT_TRACK=*) sdnt=${entry#*=} ;;
              esac
            done
            tstate "$senv" exact
            sstate=$REPLY
            [ -n "$shas" ] || sstate=absent
            tstate "$sdnt" loose
            sdntstate=$REPLY
          fi
          entries=() entry='' senv='' sdnt=''
          if [ "$(systemctl --user show -p MainPID --value t3code-server.service 2>/dev/null || true)" = "$pid" ]; then
            server_arg0=$arg0 server_arg1=$arg1
          else
            sread='' sstate='' sdntstate=''
          fi
          ;;
      esac
      arg0='' arg1=''
      ;;
  esac
fi
if [ -n "$xtrace" ]; then set -x; fi
cli_unwrapped=${CLI_UNWRAPPED:-}
cli_unwrapped=${cli_unwrapped%/}
server_is_current() {
  [ -n "$cli_unwrapped" ] && [ -n "$server_arg0" ] || return 1
  if [ -n "${CLI_ELECTRON:-}" ]; then
    [ "$server_arg0" = "$CLI_ELECTRON" ] && [ "$server_arg1" = "${CLI_ENTRY:-}" ]
    return
  fi
  case $server_arg0 in "$cli_unwrapped"/*) return 0 ;; *) return 1 ;; esac
}
# The package a path is in, "name-1.2.3" without its hash, into REPLY: empty
# (and false) for one not in the store, or with a name not fit to print.
store_pkg() {
  REPLY=''
  case $1 in /nix/store/?*-?*/*) ;; *) return 1 ;; esac
  REPLY=${1#/nix/store/}
  REPLY=${REPLY%%/*}
  case $REPLY in ?*-?*) REPLY=${REPLY#*-} ;; *) REPLY='' ;; esac
  case $REPLY in '' | *[[:cntrl:]]*) REPLY=''; return 1 ;; esac
}
# Whether the running server is another build than this one, and what it runs
# instead, for the line, into REPLY. False when that can't be told. A desktop
# app's is an Electron running the server entry of an app.asar, each a store
# path of its own: the app's package says which T3 Code it is, and with the
# same one, the Electron alone may differ.
server_stale() {
  local running installed
  REPLY=''
  [ -n "$server_arg0" ] && ! server_is_current || return 1
  store_pkg "$cli_unwrapped/" || return 1
  installed=$REPLY
  # An Electron without that entry: not known what it runs.
  case $server_arg1:${server_arg0##*/} in :t3code) return 1 ;; esac
  store_pkg "${server_arg1:-$server_arg0}" || return 1
  running=$REPLY
  if [ "$running" != "$installed" ]; then
    REPLY="$running, not this build's $installed"
  elif [ -n "$server_arg1" ] && [ "$server_arg1" = "${CLI_ENTRY:-}" ]; then
    store_pkg "$server_arg0" || return 1
    running=$REPLY
    store_pkg "${CLI_ELECTRON:-}" || return 1
    if [ "$running" != "$REPLY" ]; then
      REPLY="$installed on $running, not this build's $REPLY"
    else
      REPLY="$installed on another build of $running"
    fi
  else
    REPLY="another build of $installed"
  fi
}
logs="see \`journalctl --user -u t3code-server\` and \`systemctl --user status t3code-server\`"
linger="at boot it needs users.users.<you>.linger = true"
[ "$MODULE" != home-manager ] || linger="at boot it needs lingering: \`loginctl enable-linger\` (on NixOS, users.users.<you>.linger = true)"
notloaded="check that you rebuilt and logged in again"
[ "$MODULE" != home-manager ] || notloaded="check that you switched with Home Manager's systemd integration on, then \`systemctl --user daemon-reload\`"
# A mask, as systemd takes one: a link to /dev/null, or an empty file.
ismask() { [ "$1" -ef /dev/null ] || { [ -f "$1" ] && ! [ -s "$1" ]; }; }
# One of them a mask isn't a second unit: the masked advice below says so.
# A mask elsewhere (--runtime) leaves both real ones.
if [ -e "$sysunit" ] && [ -e "$ownunit" ] && ! ismask "$sysunit" && ! ismask "$ownunit"; then
  # Which file systemd loaded, as it reports it (a folder it doesn't read can
  # hold a unit that shadows nothing).
  if [ -z "$fragment" ] && [ "${unitstate[0]-}" = not-found ]; then
    which="systemd has loaded neither yet (\`systemctl --user daemon-reload\`)"
  elif [ -z "$fragment" ]; then
    which="which one systemd uses couldn't be read"
  # Masked as systemd reports it, whatever is on disk now (a mask replaced
  # before a daemon-reload is still the one loaded).
  elif [ "${unitstate[0]-}" = masked ]; then
    which="systemd loaded a mask over both ($fragment; after replacing one, \`systemctl --user daemon-reload\`)"
  # The exact paths first: one may be a link to the other.
  elif [ "$fragment" = "$ownunit" ]; then
    which="yours shadows the system one for you"
  elif [ "$root$fragment" = "$sysunit" ]; then
    which="systemd loaded the system one, so yours isn't used"
  elif [ "$fragment" -ef "$ownunit" ]; then
    which="yours shadows the system one for you"
  elif [ "$root$fragment" -ef "$sysunit" ]; then
    which="systemd loaded the system one, so yours isn't used"
  else
    which="systemd loaded neither, but $fragment"
  fi
  warn "server: there are two t3code-server units, $systemwide ($sysunit) and $ownlabel ($ownunit); $which" \
    "turn one of them off: $sysfix, or $ownfix"
fi
# The unit systemd loaded is the other module's: say whose, and make none of
# this configuration's claims about it.
# A masked unit is the mask (its file a link to /dev/null or empty,
# whoever's), not another owner's unit: the masked advice below applies.
other=''
if [ -n "$loadedby" ] && [ -n "$MODULE" ] && [ "$loadedby" != "$MODULE" ] && [ "${unitstate[0]-}" != masked ]; then
  case $loadedby in
    nixos) other="the NixOS module's" ;;
    system) other="a system-wide (not t3code-nix's)" ;;
    user) other="your own (not t3code-nix's)" ;;
    foreign) other="another (not t3code-nix's)" ;;
    *) other="Home Manager's" ;;
  esac
fi
if [ -n "$other" ]; then
  # The unit file systemd loaded; a process started from an earlier one
  # (before a daemon-reload) keeps running as it was.
  if [ -n "$running" ]; then what="active"; else what="not running"; fi
  if [ "$SERVER" = on ]; then
    warn "server: systemd loaded $other t3code-server unit ($fragment, $what), not this configuration's" \
      "turn one of them off; if this configuration's should run, switch, then \`systemctl --user daemon-reload\` and restart t3code-server"
  else
    ok "server: systemd loaded $other t3code-server unit ($fragment, $what); $ns.server is off"
  fi
# Not for this user, but running (from before server.users changed: a
# rebuild doesn't stop it, and it holds the port): say so. A failed one is
# reported as failed below.
elif [ "$SERVER" = off ] && [ -n "$running" ]; then
  warn "server: $ns.server is off, but t3code-server is still running from before ($switched), and holds its port" \
    "stop it with \`systemctl --user stop t3code-server\`"
elif [ "$SERVER" = on ] && [ -n "$notyours" ] && [ -n "$running" ]; then
  warn "server: t3code-server is still running for you ($me), from before; it runs for $forwhom now, and holds its port" \
    "stop it with \`systemctl --user stop t3code-server\`"
# (A mask elsewhere is reported below either way: it stops the server for
# everyone. One in your own folders or your per-user profile only stops
# yours, which doesn't run for you anyway. The folders for every user are ruled out first: an XDG folder can
# be one of them.)
elif [ "$SERVER" = on ] && [ -n "$notyours" ] && [ "$state" != "loaded failed" ] \
  && { [ "${unitstate[0]-}" != masked ] || { unitkind "$fragment"; case $REPLY in own-* | profile) true ;; *) false ;; esac; }; }; then
  ok "server: t3code-server runs for $forwhom, not for you ($me); name yourself in programs.t3code.server.users to run it too"
else
  # Where the mask is, as systemd reports it (unitkind): each unmask removes
  # a mask from one folder only.
  if [ -z "$fragment" ]; then REPLY=own-config; else unitkind "$fragment"; fi
  case $REPLY in
    own-config)
      unmaskfix="unmask it with \`systemctl --user unmask t3code-server\`" ;;
    own-runtime)
      unmaskfix="it's a runtime mask ($fragment): unmask it with \`systemctl --user unmask --runtime t3code-server\`" ;;
    global-runtime)
      unmaskfix="it's a runtime mask for every user ($fragment): \`sudo systemctl --global unmask --runtime t3code-server\`, then \`systemctl --user daemon-reload\`" ;;
    global-config)
      if [ -n "$nixos" ]; then
        # /etc/systemd/user is the system config's, read-only: nothing to
        # unmask by hand.
        unmaskfix="it's masked for every user ($fragment), from the NixOS config (systemd.user.services.t3code-server.enable = false writes that mask, or an environment.etc entry can): undo it there and rebuild, then \`systemctl --user daemon-reload\`"
      else
        unmaskfix="it's masked for every user ($fragment): \`sudo systemctl --global unmask t3code-server\`, then \`systemctl --user daemon-reload\`"
      fi ;;
    *) unmaskfix="it's masked by $fragment, a folder none of systemctl's unmask commands works on (a generator's, or elsewhere): find what puts it there" ;;
  esac
  case "$SERVER $state" in
    "off "*) ok "server ($ns.server): not enabled" ;;
    *" loaded active")
      stale=''
      if [ -n "$server_mine" ] && server_stale; then
        stale=1
        warn "server: t3code-server is running $REPLY ($norestart)" \
          "\`systemctl --user daemon-reload\`, then \`systemctl --user restart t3code-server\`"
      fi
      [ -n "$stale" ] || ok "server: t3code-server is running"
      ;;
    *" loaded failed") problem "server: t3code-server has failed" "$logs" ;;
    *" loaded activating") warn "server: t3code-server is starting or restarting (several in a row mean it keeps failing)" "$logs" ;;
    *" masked active" | *" masked activating") warn "server: t3code-server is masked, but still running" "$unmaskfix (or stop it)" ;;
    *" masked "*) warn "server: t3code-server is masked, so it can't start" "$unmaskfix" ;;
    "on error "* | "on bad-setting "*) problem "server: t3code-server's unit couldn't be loaded" "$logs" ;;
    *" loaded "*) warn "server: t3code-server isn't running" "start it with \`systemctl --user start t3code-server\`; $linger" ;;
    "on "*) warn "server: enabled, but its unit isn't loaded for you (or systemd couldn't be asked)" "$notloaded" ;;
    *) ok "server: there's no t3code-server unit ($ns.server isn't in use)" ;;
  esac
fi

# Is `t3` on PATH ours? t3code-nix's wraps a t3-unwrapped build, or runs the
# server entry in a t3code-unwrapped build's app.asar (a desktop app's CLI),
# itself or through one more wrapper (nixGL's, Home Manager) that runs another
# store build's bin/t3.
runs_unwrapped() {
  local inner mine='-t3-unwrapped|-t3code-unwrapped-[^/" ]+/libexec/[^/" ]+/resources/app\.asar/apps/server/dist/bin\.mjs'
  grep -qsE -- "$mine" "$1" && return 0
  inner=$(grep -aoE '/nix/store/[^/" ]+/bin/t3' "$1" 2>/dev/null | grep -vF "${1%/bin/t3}/" | head -1)
  [ -n "$inner" ] && grep -qsE -- "$mine" "$inner"
}
if ! t3=$(command -v t3 2>/dev/null); then
  ok "t3: not on PATH ($ns.cli.enable or server.enable installs it)"
else
  real=$(readlink -f -- "$t3")
  if [ "${real%/bin/t3}" = "$CLI" ]; then
    ok "t3: this build's ($t3)"
  # A t3code-nix desktop app with its own t3 (withCli: the overlay's
  # pkgs.t3code), known by its shape: a t3code build whose t3 is one of ours.
  elif app_t3=$(store_name "$real") && case $app_t3 in t3code-*) true ;; *) false ;; esac \
    && runs_unwrapped "$real"; then
    if [ "$CLI_INSTALLED" = yes ]; then
      # This configuration's app's own carries the app's setting; another's
      # (or one the doctor can't place) may not.
      shadow=$tcli shadowfix="put the profile with $ns's t3 first on PATH, or remove the app with withCli from the other profile"
      if ourapp "${real%/bin/t3}"; then
        shadow='' shadowfix="put the profile with $ns's t3 first on PATH"
      fi
      warn "t3: $t3 is the app's own t3 (withCli, $app_t3), ahead of the t3 this configuration installs$shadow" \
        "$shadowfix"
    elif [ -n "$telemetryoff" ] && [ -n "${APP:-}" ] && ! ourapp "${real%/bin/t3}"; then
      # Another app's (its own wrapper's setting), not this configuration's.
      warn "t3: $t3 is another t3code-nix app's own t3 (withCli, $app_t3), not this configuration's app$tcli" \
        "remove the other app from your profile, or put this configuration's first on PATH"
    else
      ok "t3: the app's own ($t3, withCli)"
    fi
  elif [ "${real#/nix/store/}" = "$real" ]; then
    warn "t3: $t3 isn't from Nix (upstream's install script, or the desktop app's own t3 launcher, puts one in ~/.local/bin); it isn't this flake's wrapper (no bundled providers; upstream's updates itself)$tcli" \
      "delete it, or put t3code-nix's t3 first on PATH"
  elif runs_unwrapped "$real"; then
    warn "t3: $t3 is t3code-nix's, but another build ($(store_name "$real"))$tcli" \
      "fine if you meant it; otherwise remove the other one from your packages"
  else
    warn "t3: $t3 comes from another Nix package ($(store_name "$real")), not t3code-nix$tcli" \
      "remove that package, or set $ns.cli.enable so t3code-nix's t3 is installed instead"
  fi
fi

section=usage_data
if [ "$json" -eq 0 ]; then
  echo
  echo "Usage data (product events and relay traces T3 Code sends; warnings only):"
fi
# This build's setting, for the app and the CLI apart (they can differ).
progs=()
[ "${TELEMETRY_APP:-unknown}" = none ] || progs+=(app)
# The CLI only when this configuration installs one (or may: the flake's
# doctor); without, a t3 is the app's own (withCli, the app's setting) or
# another's.
[ "${CLI_INSTALLED:-unknown}" = no ] || progs+=(cli)
for prog in "${progs[@]}"; do
  if [ "$prog" = app ]; then what="the app" b=${TELEMETRY_APP:-unknown}; else what="t3 (the CLI and server)" b=${TELEMETRY_CLI:-unknown}; fi
  case $b in
    off) ok "$what: off (this build's telemetry setting)$standalone" ;;
    on) ok "$what: on (this build's telemetry setting)" "to turn it off, $telemetryfix" ;;
    *) ok "$what: unknown (a package without t3code-nix's telemetry setting)" ;;
  esac
done
# This shell's environment, for programs started from it, judged per
# program: an off build's wrapper turns unset, empty and blank into false.
# The two values (whatever they hold) stay out of a trace (bash -x).
xtrace=''
case $- in *x*) xtrace=1; set +x ;; esac
tstate "${T3CODE_TELEMETRY_ENABLED-}" exact
envstate=$REPLY
tstate "${DO_NOT_TRACK-}" loose
dnt=$REPLY
if [ -n "$xtrace" ]; then set -x; fi
dntname "$dnt"
shellline="this shell: T3CODE_TELEMETRY_ENABLED $envstate, DO_NOT_TRACK $REPLY"
[ "$dnt" != true ] || shellline="$shellline (asks programs started from here to send no usage data, which T3 Code 0.1.12 and later honour)"
ok "$shellline"
rejects=() turnson=()
for prog in "${progs[@]}"; do
  if [ "$prog" = app ]; then what="the app" b=${TELEMETRY_APP:-unknown}; else what="t3" b=${TELEMETRY_CLI:-unknown}; fi
  eff=$envstate
  if [ "$b" = off ]; then
    case $envstate in unset | blank) eff=false ;; esac
  elif [ "$envstate" = blank ]; then
    eff=rejected
  fi
  if [ "$eff" = rejected ]; then
    rejects+=("$what")
  elif [ "$b" = off ] && [ "$eff" = true ] && [ "$dnt" != true ]; then
    turnson+=("$what")
  fi
done
# "a", "a and b".
names() { if [ "$#" -gt 1 ]; then printf '%s and %s' "$1" "$2"; else printf '%s' "$1"; fi; }
if [ "${#rejects[@]}" -gt 0 ]; then
  warn "this shell's T3CODE_TELEMETRY_ENABLED is a value T3 Code rejects ($envstate): $(names "${rejects[@]}") started from here won't start its server" \
    "unset it, or set it to false or true (lowercase)"
fi
if [ "${#turnson[@]}" -gt 0 ]; then
  warn "this shell sets T3CODE_TELEMETRY_ENABLED to true: $(names "${turnson[@]}") started from here can send usage data, though this build turns it off" \
    "unset it (look in your shell profile), or set DO_NOT_TRACK=1"
fi
# The running server, when it is this flake's t3code-server: report the
# starting telemetry state read above.
if [ -n "$running" ] && [ -n "$serverours" ]; then
  # DO_NOT_TRACK keeps usage data off only for a server that honours it:
  # one running this build's t3 (T3 Code before 0.1.12 ignored it; another
  # build may be that old).
  dnthonoured() {
    [ "$sdntstate" = true ] && server_is_current
  }
  if [ -z "$sread" ]; then
    ok "server: its usage data setting is unknown (its environment couldn't be read)"
  else
    dntname "$sdntstate"
    line="server: started with T3CODE_TELEMETRY_ENABLED $sstate, DO_NOT_TRACK $REPLY"
    # Only the doctor of the module that made the unit compares it with its
    # build; a standalone doctor, or the other module's, reports it.
    # Not for a server this configuration doesn't run for you (off, or not
    # in server.users): the server section above says to stop that one.
    if [ -n "$server_mine" ] && [ "${TELEMETRY_CLI:-unknown}" = off ] \
      && [ "$sstate" != false ] && ! dnthonoured; then
      case $sstate in
        absent | unset | blank)
          warn "$line, but this build turns usage data off: it started from an older build" \
            "\`systemctl --user daemon-reload\`, then \`systemctl --user restart t3code-server\`" ;;
        *)
          warn "$line, but this build turns usage data off: the server's environment sets it" \
            "remove T3CODE_TELEMETRY_ENABLED from its environmentFile, from the user manager's environment (\`systemctl --user show-environment\`), or from the unit or a drop-in for it (\`systemctl --user cat t3code-server\` shows both; after changing one, \`systemctl --user daemon-reload\`), then restart t3code-server" ;;
      esac
    else
      ok "$line"
    fi
  fi
fi

section=preview_browser
if [ "$json" -eq 0 ]; then
  echo
  echo "Preview browser (HTML previews, screenshots and recordings):"
fi
bprogs=()
[ "${BROWSER_APP:-unknown}" = none ] || bprogs+=(app)
[ "${CLI_INSTALLED:-unknown}" = no ] || bprogs+=(cli)
for prog in "${bprogs[@]}"; do
  if [ "$prog" = app ]; then what="the app" b=${BROWSER_APP:-unknown}; else what="t3 (the CLI and server)" b=${BROWSER_CLI:-unknown}; fi
  case $b in
    on) ok "$what: bundled" ;;
    off) ok "$what: not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld$standalone" "to bundle it (recommended), $browserfix" ;;
    *) ok "$what: unknown (a package without t3code-nix's preview browser setting)" ;;
  esac
done

if [ "$json" -eq 1 ]; then
  emit_json || exit 1
  [ "$problems" -eq 0 ] || exit 1
  exit 0
fi

echo
if [ "$problems" -gt 0 ]; then
  echo "$problems problem(s) found."
  exit 1
fi
echo "No problems found."
