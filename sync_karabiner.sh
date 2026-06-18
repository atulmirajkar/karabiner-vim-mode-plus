#!/bin/bash
# Syncs vim rules from vim_mode_plus.json into ~/.config/karabiner/karabiner.json.
# Finds the profile that contains the "(Vim N/12)" rules, replaces them with
# the current version, and writes the file back.
# Karabiner-Elements watches karabiner.json and reloads automatically.
#
# Usage: bash sync_karabiner.sh [--dry-run]
set -e

KARABINER_CONFIG="$HOME/.config/karabiner/karabiner.json"
VIM_JSON="$(cd "$(dirname "$0")" && pwd)/vim_mode_plus.json"
DRY_RUN=0

for arg in "$@"; do
    [ "$arg" = "--dry-run" ] && DRY_RUN=1
done

if ! command -v jq &>/dev/null; then
    echo "Error: jq is required. Install with: brew install jq"
    exit 1
fi

if [ ! -f "$KARABINER_CONFIG" ]; then
    echo "Error: Karabiner config not found at $KARABINER_CONFIG"
    exit 1
fi

# Find which profile contains the vim rules
PROFILE_IDX=$(jq '
  [.profiles | to_entries[]
   | select(
       .value.complex_modifications.rules
       | map(select(.description // "" | startswith("(Vim ")))
       | length > 0
     )
  ] | first | .key
' "$KARABINER_CONFIG")

if [ -z "$PROFILE_IDX" ] || [ "$PROFILE_IDX" = "null" ]; then
    echo "Error: no profile with '(Vim N/12)' rules found in $KARABINER_CONFIG"
    exit 1
fi

PROFILE_NAME=$(jq -r ".profiles[$PROFILE_IDX].name" "$KARABINER_CONFIG")
OLD_COUNT=$(jq "[.profiles[$PROFILE_IDX].complex_modifications.rules[] | select(.description // \"\" | startswith(\"(Vim \"))] | length" "$KARABINER_CONFIG")
NEW_COUNT=$(jq '.rules | length' "$VIM_JSON")

echo "Profile : '$PROFILE_NAME' (index $PROFILE_IDX)"
echo "Rules   : replacing $OLD_COUNT with $NEW_COUNT"

if [ "$DRY_RUN" = "1" ]; then
    echo ""
    echo "-- New rule descriptions --"
    jq -r '.rules[].description' "$VIM_JSON"
    echo ""
    echo "(dry-run: no files written)"
    exit 0
fi

# Back up before writing
cp "$KARABINER_CONFIG" "$KARABINER_CONFIG.bak"
echo "Backup  : $KARABINER_CONFIG.bak"

# Replace: keep non-vim rules in their original position, append updated vim rules
jq --argjson idx "$PROFILE_IDX" \
   --slurpfile vim "$VIM_JSON" '
  .profiles[$idx].complex_modifications.rules = (
    [.profiles[$idx].complex_modifications.rules[]
     | select(.description // "" | startswith("(Vim ") | not)
    ]
    + $vim[0].rules
  )
' "$KARABINER_CONFIG" > "$KARABINER_CONFIG.tmp" \
  && mv "$KARABINER_CONFIG.tmp" "$KARABINER_CONFIG"

echo "Done    : Karabiner will reload automatically."
