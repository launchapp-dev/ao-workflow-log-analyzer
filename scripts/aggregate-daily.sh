#!/usr/bin/env bash
# aggregate-daily.sh — Aggregate last 24 hours of metrics into a daily summary
# Writes: data/summaries/daily/{date}.json
set -euo pipefail

DATE=$(date -u +"%Y-%m-%d")
OUTPUT_FILE="data/summaries/daily/${DATE}.json"

mkdir -p data/summaries/daily

echo "Aggregating daily metrics for $DATE..."

python3 - <<PYEOF
import json, os, glob
from datetime import datetime, timezone, timedelta

metrics_dir = "data/metrics"
incidents_file = "data/incidents/history.json"

# Find all metrics files from the last 24 hours
cutoff = datetime.now(timezone.utc) - timedelta(hours=24)
metrics_files = sorted(glob.glob(f"{metrics_dir}/*.json"))

# Filter to last 24h files
recent_files = []
for f in metrics_files:
    try:
        # Filename format: YYYY-MM-DDTHH-MM-SS.json
        ts_str = os.path.basename(f).replace(".json", "").replace("T", " ").replace("-", ":").replace(" ", "T")
        # Reformat for parsing
        parts = os.path.basename(f).replace(".json", "").split("T")
        if len(parts) == 2:
            date_part = parts[0]  # YYYY-MM-DD
            time_part = parts[1].replace("-", ":")  # HH:MM:SS
            ts = datetime.fromisoformat(f"{date_part}T{time_part}+00:00")
            if ts >= cutoff:
                recent_files.append(f)
    except Exception:
        recent_files.append(f)  # Include if we can't parse timestamp

if not recent_files:
    recent_files = metrics_files[-96:] if metrics_files else []

print(f"Processing {len(recent_files)} metrics files")

# Aggregate per service
services = {}
interval_count = 0

for filepath in recent_files:
    try:
        with open(filepath) as f:
            data = json.load(f)

        interval_count += 1
        sources = data if isinstance(data, list) else data.get("sources", [data])

        for source in sources:
            svc = source.get("service", source.get("source", "unknown"))
            if svc not in services:
                services[svc] = {
                    "service": svc,
                    "total_lines": 0,
                    "error_count": 0,
                    "warn_count": 0,
                    "intervals": 0,
                    "error_rates": [],
                    "top_patterns": {},
                    "hourly_errors": {}
                }

            s = services[svc]
            s["total_lines"] += source.get("total_lines", source.get("new_lines", 0))
            s["error_count"] += source.get("error_count", 0)
            s["warn_count"] += source.get("warn_count", 0)
            s["intervals"] += 1

            lines = source.get("total_lines", source.get("new_lines", 0))
            errors = source.get("error_count", 0)
            s["error_rates"].append(errors / max(lines, 1) * 100)

            for pattern in source.get("top_patterns", []):
                name = pattern.get("pattern", str(pattern))
                count = pattern.get("count", 1)
                s["top_patterns"][name] = s["top_patterns"].get(name, 0) + count

    except Exception as e:
        print(f"Warning: could not read {filepath}: {e}")

# Read incident history for today
today_incidents = []
if os.path.exists(incidents_file):
    try:
        with open(incidents_file) as f:
            history = json.load(f)
        date_str = "${DATE}"
        today_incidents = [
            inc for inc in (history if isinstance(history, list) else [])
            if inc.get("opened_at", "").startswith(date_str)
            or inc.get("resolved_at", "").startswith(date_str)
        ]
    except Exception as e:
        print(f"Warning: could not read incident history: {e}")

# Build output
summary_services = []
for svc, s in services.items():
    rates = s["error_rates"]
    avg_error_rate = sum(rates) / len(rates) if rates else 0.0
    top_patterns = sorted(s["top_patterns"].items(), key=lambda x: x[1], reverse=True)[:10]

    summary_services.append({
        "service": svc,
        "total_lines": s["total_lines"],
        "error_count": s["error_count"],
        "warn_count": s["warn_count"],
        "avg_error_rate_pct": round(avg_error_rate, 2),
        "max_error_rate_pct": round(max(rates, default=0), 2),
        "top_patterns": [{"pattern": p, "count": c} for p, c in top_patterns]
    })

output = {
    "date": "${DATE}",
    "generated_at": datetime.now(timezone.utc).isoformat(),
    "interval_count": interval_count,
    "services": summary_services,
    "incidents_today": today_incidents
}

output_path = "data/summaries/daily/${DATE}.json"
with open(output_path, "w") as f:
    json.dump(output, f, indent=2)

print(f"Daily summary written to {output_path}")
print(f"  Services: {len(summary_services)}")
print(f"  Incidents: {len(today_incidents)}")
PYEOF

echo "Daily aggregation complete: $OUTPUT_FILE"
