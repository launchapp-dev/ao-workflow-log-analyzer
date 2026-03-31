#!/usr/bin/env bash
# collect-logs.sh — Read new log lines from configured sources, track byte offsets
# Writes: data/collections/{timestamp}.json, updates data/cursors.json
set -euo pipefail

TIMESTAMP=$(date -u +"%Y-%m-%dT%H-%M-%S")
CURSORS_FILE="data/cursors.json"
OUTPUT_FILE="data/collections/${TIMESTAMP}.json"

mkdir -p data/collections data/parsed data/metrics data/anomalies data/incidents data/summaries/daily data/summaries/weekly output/daily output/weekly

# Initialize cursors file if it doesn't exist
if [ ! -f "$CURSORS_FILE" ]; then
  echo '{}' > "$CURSORS_FILE"
fi

# Parse log-sources.yaml using python3 (no external deps)
SOURCES=$(python3 - <<'PYEOF'
import yaml, json, sys

with open("config/log-sources.yaml") as f:
    cfg = yaml.safe_load(f)

sources = []
for s in cfg.get("sources", []):
    sources.append({
        "name": s["name"],
        "path": s["path"],
        "format": s["format"],
        "service": s["service"]
    })

print(json.dumps(sources))
PYEOF
)

# Load cursors
CURSORS=$(cat "$CURSORS_FILE")

# Build collection entries
COLLECTION_ENTRIES="[]"

while IFS= read -r source_json; do
  NAME=$(echo "$source_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['name'])")
  PATH_VAL=$(echo "$source_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['path'])")
  FORMAT=$(echo "$source_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['format'])")
  SERVICE=$(echo "$source_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['service'])")

  if [ ! -f "$PATH_VAL" ]; then
    echo "WARN: Log file not found: $PATH_VAL — recording as empty" >&2
    ENTRY=$(python3 -c "import json; print(json.dumps({'source': '$NAME', 'service': '$SERVICE', 'format': '$FORMAT', 'file': '$PATH_VAL', 'status': 'not_found', 'new_lines': 0, 'error_count': 0, 'warn_count': 0, 'sample_errors': []}))")
    COLLECTION_ENTRIES=$(echo "$COLLECTION_ENTRIES" | python3 -c "import json,sys; entries=json.load(sys.stdin); entries.append(json.loads('$ENTRY'.replace(\"'\", ''))); print(json.dumps(entries))" 2>/dev/null || echo "$COLLECTION_ENTRIES")
    continue
  fi

  # Get cursor (byte offset) for this file
  CURSOR=$(echo "$CURSORS" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('$NAME', 0))")

  # Get file size
  FILE_SIZE=$(wc -c < "$PATH_VAL" | tr -d ' ')

  if [ "$CURSOR" -ge "$FILE_SIZE" ]; then
    NEW_LINES=0
    ERROR_COUNT=0
    WARN_COUNT=0
    SAMPLE_ERRORS="[]"
  else
    # Read new content from cursor position
    NEW_CONTENT=$(tail -c "+$((CURSOR + 1))" "$PATH_VAL")

    NEW_LINES=$(echo "$NEW_CONTENT" | wc -l | tr -d ' ')

    # Count errors (case-insensitive)
    ERROR_COUNT=$(echo "$NEW_CONTENT" | grep -ci '"level"\s*:\s*"error"\|"severity"\s*:\s*"error"\| ERROR \| CRITICAL \|"level"\s*:\s*"critical"' 2>/dev/null || echo 0)
    WARN_COUNT=$(echo "$NEW_CONTENT" | grep -ci '"level"\s*:\s*"warn"\| WARN \| WARNING ' 2>/dev/null || echo 0)

    # Extract up to 5 sample error lines
    SAMPLE_ERRORS=$(echo "$NEW_CONTENT" | grep -i 'error\|critical\|fatal\|panic' | head -5 | python3 -c "
import sys, json
lines = [l.rstrip() for l in sys.stdin.readlines()]
print(json.dumps(lines))
" 2>/dev/null || echo "[]")
  fi

  # Build entry
  ENTRY=$(python3 -c "
import json
entry = {
    'source': '$NAME',
    'service': '$SERVICE',
    'format': '$FORMAT',
    'file': '$PATH_VAL',
    'status': 'ok',
    'cursor_start': $CURSOR,
    'cursor_end': $FILE_SIZE,
    'new_lines': $NEW_LINES,
    'error_count': $ERROR_COUNT,
    'warn_count': $WARN_COUNT,
    'sample_errors': $SAMPLE_ERRORS
}
print(json.dumps(entry))
")

  # Update cursors
  CURSORS=$(echo "$CURSORS" | python3 -c "
import json, sys
d = json.load(sys.stdin)
d['$NAME'] = $FILE_SIZE
print(json.dumps(d))
")

  # Append entry to collection
  COLLECTION_ENTRIES=$(echo "$COLLECTION_ENTRIES" | python3 -c "
import json, sys
entries = json.load(sys.stdin)
entries.append($ENTRY)
print(json.dumps(entries))
")

done < <(echo "$SOURCES" | python3 -c "import json,sys; [print(json.dumps(s)) for s in json.load(sys.stdin)]")

# Write output files
python3 -c "
import json
output = {
    'timestamp': '$TIMESTAMP',
    'sources': $COLLECTION_ENTRIES
}
with open('$OUTPUT_FILE', 'w') as f:
    json.dump(output, f, indent=2)
print(f'Wrote {len(output[\"sources\"])} sources to $OUTPUT_FILE')
"

# Update cursors
echo "$CURSORS" > "$CURSORS_FILE"

echo "Cursors updated: $CURSORS_FILE"
echo "Collection complete: $OUTPUT_FILE"
