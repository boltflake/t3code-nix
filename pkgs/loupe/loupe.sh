#!/usr/bin/env bash
set -euo pipefail

name='loupe'
app_id='TUI.loupe'
title='Loupe'
program='@program@'

export LOUPE_INSTALL_NAME="${LOUPE_INSTALL_NAME:-$name}"
export PATH="${PATH:+$PATH:}@xdgUtils@/bin"

if [[ "${1:-}" == '--window' ]]; then
  shift
  # One dashboard window: focus it when it is already open, as upstream's launcher does.
  if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]] && command -v hyprctl >/dev/null && command -v jq >/dev/null; then
    address=$(hyprctl clients -j 2>/dev/null | jq -r --arg id "$app_id" 'first(.[] | select(.class == $id) | .address) // empty' 2>/dev/null || true)
    if [[ $address =~ ^0x[0-9a-f]+$ ]]; then
      # Current Hyprland takes a Lua dispatch; older releases take focuswindow.
      if hyprctl dispatch "hl.dsp.focus({ window = \"address:$address\" })" >/dev/null 2>&1 ||
        hyprctl dispatch focuswindow "address:$address" >/dev/null 2>&1; then
        exit 0
      fi
    fi
  fi
  if [[ -n ${WAYLAND_DISPLAY:-} ]] && command -v foot >/dev/null; then
    exec foot --app-id="$app_id" --title="$title" "$program" "$@"
  elif command -v xdg-terminal-exec >/dev/null; then
    exec xdg-terminal-exec --app-id="$app_id" --title="$title" -- "$program" "$@"
  elif [[ -n ${TERMINAL:-} ]]; then
    read -ra terminal <<<"$TERMINAL"
    if ((${#terminal[@]} > 0)); then
      exec "${terminal[@]}" -e "$program" "$@"
    fi
  fi
  message="$name --window needs foot, xdg-terminal-exec or a TERMINAL variable. Or run $name inside any terminal."
  printf '%s\n' "$message" >&2
  # Started from the app launcher, stderr goes nowhere anyone reads.
  if [[ ! -t 2 ]] && command -v notify-send >/dev/null; then
    notify-send "$title" "$message" || true
  fi
  exit 1
fi

exec "$program" "$@"
