#!/bin/bash
# Bar-widget discovery and invocation for OmaIsland.
#
#   bar-widgets.sh list       Print a JSON array describing every widget that
#                             sits on the bar right now. Each entry carries the
#                             widget's id, display name, category and whether it
#                             can be opened from outside (a panel, a popup, or
#                             its own IPC method).
#   bar-widgets.sh open <id>  Open that widget's panel. Summoning through the
#                             shell covers panels and widgets that expose
#                             open/close/opened; the widget's own IPC is the
#                             fallback for the rest, and a shell-level toggle
#                             is the last resort.
#
# The effective bar layout comes from the running shell (so defaults count),
# with shell.json as a fallback when the shell is not answering yet.
set -u

OMARCHY_PATH=${OMARCHY_PATH:-/usr/share/omarchy}
CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
PLUGINS_DIR=$CONFIG_HOME/omarchy/plugins
FIRST_PARTY_DIR=$OMARCHY_PATH/shell/plugins

bar_config() {
  local config
  config=$(omarchy-shell shell listShellConfig 2>/dev/null)
  if [[ -z $config ]]; then
    config=$(cat "$CONFIG_HOME/omarchy/shell.json" 2>/dev/null)
  fi
  printf '%s' "$config"
}

bar_ids() {
  bar_config | jq -r '
    (.bar.layout // {}) | to_entries[] | (.value // [])[] |
    if type == "object" then (.id // empty) else . end
  ' 2>/dev/null | awk 'NF && !seen[$0]++'
}

# id -> manifest path. Third-party manifests win over first-party ones, so a
# cloned plugin can carry its own entry point and metadata. Only `list` needs
# the scan, so `open` stays a straight IPC call.
declare -A MANIFEST
scan_manifests() {
  local manifest id
  while IFS= read -r manifest; do
    [[ -r $manifest ]] || continue
    id=$(jq -r '.id // empty' "$manifest" 2>/dev/null)
    [[ -n $id ]] && MANIFEST[$id]=$manifest
  done < <(
    find "$FIRST_PARTY_DIR" -mindepth 2 -maxdepth 3 -type f \
      \( -name manifest.json -o -name '*.manifest.json' \) -print 2>/dev/null
    find "$PLUGINS_DIR" -mindepth 2 -maxdepth 2 -type f -name manifest.json -print 2>/dev/null
  )
}

# A widget is reachable if it is a Panel (which owns open/show), declares its
# own open(), or publishes an IPC handler with show/toggle/open. Plain
# indicators (keyboard layout, update badge, night-light switch) do not, and
# have nothing for the Island to open.
is_interactive() {
  local dir=$1 bar=$2 service=$3 entry file
  for entry in "$bar" "$service"; do
    [[ -n $entry && -f $dir/$entry ]] || continue
    file=$dir/$entry
    grep -qE '^[[:space:]]*Panel[[:space:]]*\{' "$file" && return 0
    grep -qE '^[[:space:]]*function[[:space:]]+open[[:space:]]*\(' "$file" && return 0
    if grep -qE 'IpcHandler|ShellIpc' "$file" \
        && grep -qE '^[[:space:]]*function[[:space:]]+(show|toggle|open)[[:space:]]*\(' "$file"; then
      return 0
    fi
  done
  return 1
}

list_widgets() {
  local id manifest dir name category bar service interactive
  scan_manifests
  bar_ids | while IFS= read -r id; do
    manifest=${MANIFEST[$id]-}
    name=$id
    category=""
    bar=""
    service=""
    interactive=false
    if [[ -n $manifest ]]; then
      dir=${manifest%/*}
      mapfile -t fields < <(jq -r '[
        (.barWidget.displayName // .name // .id // ""),
        (.barWidget.category // ""),
        (.entryPoints.barWidget // ""),
        (.entryPoints.service // "")
      ] | .[]' "$manifest" 2>/dev/null)
      name=${fields[0]:-$id}
      category=${fields[1]:-}
      bar=${fields[2]:-}
      service=${fields[3]:-}
      if is_interactive "$dir" "$bar" "$service"; then interactive=true; fi
    fi
    jq -cn --arg id "$id" --arg name "$name" --arg category "$category" \
      --argjson interactive "$interactive" \
      '{id: $id, name: $name, category: $category, interactive: $interactive}'
  done | jq -s -c .
}

open_widget() {
  local id=${1-}
  [[ -n $id ]] || exit 1

  local out
  out=$(omarchy-shell shell summon "$id" 2>/dev/null)
  [[ $out == ok ]] && exit 0

  # Widgets without an `opened` property fail the shell's summon path, but
  # most still publish their own open/show/toggle over IPC.
  local method
  for method in show open toggle; do
    if omarchy-shell "$id" "$method" >/dev/null 2>&1; then exit 0; fi
  done

  out=$(omarchy-shell shell toggle "$id" 2>/dev/null)
  [[ $out == ok ]] && exit 0
  exit 1
}

case ${1:-list} in
  list) list_widgets ;;
  open) shift; open_widget "${1-}" ;;
  *) echo "usage: bar-widgets.sh [list | open <id>]" >&2; exit 2 ;;
esac
