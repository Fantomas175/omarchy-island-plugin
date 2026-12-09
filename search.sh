#!/bin/bash
# Name search for the island's launcher. Prints one "d<TAB>/path" for a
# directory or "f<TAB>/path" for a file, at most a screenful, and gives up
# after two seconds so a huge tree cannot stall the launcher.
#
# Usage: search.sh <query> [root]
set -u

query=${1-}
root=${2:-${HOME:-/}}
term=$query
target=

[[ -n $query ]] || exit 0

# A path-shaped query searches within the named directory. Tilde expansion is
# explicit (not eval), so spaces and shell metacharacters stay ordinary text.
if [[ $query == "~" ]]; then
  query=${HOME:-/}
elif [[ $query == "~/"* ]]; then
  query=${HOME:-/}/${query#~/}
fi
if [[ $query == */* ]]; then
  if [[ -e $query ]]; then
    target=$query
  fi
  if [[ -d $query && $query == */ ]]; then
    root=${query%/}
    term=
  elif [[ -d $query ]]; then
    root=$query
    term=
  else
    term=${query##*/}
    root=${query%/*}
    [[ -n $root ]] || root=/
    [[ $root == /* ]] || root=${2:-${HOME:-/}}/$root
  fi
fi

[[ -d $root ]] || exit 0

emit() {
  local path
  while IFS= read -r path; do
    [[ -n $path ]] || continue
    if [[ -d $path ]]; then
      printf 'd\t%s\n' "$path"
    else
      printf 'f\t%s\n' "$path"
    fi
  done
}

if [[ -n $target ]]; then
  if [[ -d $target ]]; then
    printf 'd\t%s\n' "$target"
  else
    printf 'f\t%s\n' "$target"
  fi
fi

if command -v fd >/dev/null 2>&1; then
  timeout 2s fd \
    --ignore-case --fixed-strings --max-results 32 \
    --exclude .git --exclude .cache --exclude node_modules --exclude target \
    --exclude dist --exclude build --exclude .venv --exclude venv \
    --exclude .mozilla --exclude .npm --exclude .cargo \
    --exclude google-chrome --exclude chromium --exclude BraveSoftware \
    --type f --type d -- "$term" "$root" 2>/dev/null | emit
else
  escaped=$(printf '%s' "$term" | sed 's/[\\*?[]/\\&/g')
  [[ -n $escaped ]] || escaped='*'
  timeout 2s find "$root" \
    -mindepth 1 \( -type d \( -name '.*' -o -name .git -o -name .cache -o -name node_modules \
      -o -name target -o -name dist -o -name build -o -name .venv \
      -o -name venv -o -name .mozilla -o -name .npm -o -name .cargo \) -prune \) \
    -o \( ! -name '.*' -iname "*$escaped*" -print \) 2>/dev/null | head -n 32 | emit
fi
