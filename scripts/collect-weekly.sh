#!/usr/bin/env bash
# collect-weekly.sh — Aggregate last 7 days of daily summaries into weekly summary
# Writes: data/summaries/weekly/{date}.json
set -euo pipefail

# Week start = last Monday
WEEK_START=$(date -u -v-Mon +"%Y-%m-%d" 2>/dev/null || date -u -d "last Monday" +"%Y-%m-%d" 2>/dev/null || date -u +"%Y-%m-%d")
OUTPUT_FILE="data/summaries/weekly/${WEEK_START}.json"

mkdir -p data/summaries/weekly

echo "Aggregating weekly metrics for week of $WEEK_START..."

python3 - <<PYEOF
import json, os, glob
from datetime import datetime, timezone, timedelta

daily_dir = "data/summaries/daily"
incidents_file = "data/incidents/history.json"
week_start_str = "${WEEK_START}"

# Parse week start
try:
    week_start = datetime.fromisoformat(f"{week_start_str}T00:00:00+00:00")
except Exception:
    week_start = datetime.now(timezone.utc) - timedelta(days=7)

week_end = week_start + timedelta(days=7)

# Find daily summaries for the past 7 days
daily_files = sorted(glob.glob(f"{daily_dir}/*.json"))
week_files = [
    f for f in daily_files
    if os.path.basename(f).replace(".json", "") >= week_start_str
]

print(f"Found {len(week_files)} daily summaries for the week")

# Aggregate per service across all days
services = {}

for filepath in week_files:
    try:
        with open(filepath) as f:
            daily = json.load(f)

        date = daily.get("date", os.path.basename(filepath).replace(".json", ""))

        for svc_data in daily.get("services", []):
            svc = svc_data["service"]
            if svc not in services:
                services[svc] = {
                    "service": svc,
                    "total_lines": 0,
                    "total_errors": 0,
                    "total_warnings": 0,
                    "daily_error_rates": [],
                    "days_elevated": 0,
                    "top_patterns": {},
                    "days_data": []
                }

            s = services[svc]
            s["total_lines"] += svc_data.get("total_lines", 0)
            s["total_errors"] += svc_data.get("error_count", 0)
            s["total_warnings"] += svc_data.get("warn_count", 0)

            er = svc_data.get("avg_error_rate_pct", 0)
            s["daily_error_rates"].append(er)
            if er > 4.0:  # >2x typical 2% baseline
                s["days_elevated"] += 1

            for p in svc_data.get("top_patterns", []):
                name = p.get("pattern", "")
                count = p.get("count", 0)
                s["top_patterns"][name] = s["top_patterns"].get(name, 0) + count

            s["days_data"].append({"date": date, "error_rate_pct": er})

    except Exception as e:
        print(f"Warning: could not read {filepath}: {e}")

# Read incident history for the week
week_incidents = []
if os.path.exists(incidents_file):
    try:
        with open(incidents_file) as f:
            history = json.load(f)
        week_incidents = [
            inc for inc in (history if isinstance(history, list) else [])
            if inc.get("opened_at", "") >= week_start_str
        ]
    except Exception as e:
        print(f"Warning: could not read incident history: {e}")

# Calculate MTTR
resolved = [i for i in week_incidents if i.get("resolved_at")]
if resolved:
    mttr_minutes = []
    for inc in resolved:
        try:
            opened = datetime.fromisoformat(inc["opened_at"].replace("Z", "+00:00"))
            resolved_at = datetime.fromisoformat(inc["resolved_at"].replace("Z", "+00:00"))
            mttr_minutes.append((resolved_at - opened).total_seconds() / 60)
        except Exception:
            pass
    avg_mttr = sum(mttr_minutes) / len(mttr_minutes) if mttr_minutes else 0
else:
    avg_mttr = 0

# Build weekly service summaries
weekly_services = []
for svc, s in services.items():
    rates = s["daily_error_rates"]
    avg_rate = sum(rates) / len(rates) if rates else 0

    top_patterns = sorted(s["top_patterns"].items(), key=lambda x: x[1], reverse=True)[:10]

    weekly_services.append({
        "service": svc,
        "total_lines": s["total_lines"],
        "total_errors": s["total_errors"],
        "total_warnings": s["total_warnings"],
        "avg_error_rate_pct": round(avg_rate, 2),
        "days_with_elevated_errors": s["days_elevated"],
        "daily_error_rates": s["days_data"],
        "top_patterns": [{"pattern": p, "count": c} for p, c in top_patterns]
    })

output = {
    "week_start": week_start_str,
    "week_end": week_end.strftime("%Y-%m-%d"),
    "generated_at": datetime.now(timezone.utc).isoformat(),
    "days_with_data": len(week_files),
    "services": weekly_services,
    "incidents": week_incidents,
    "incident_count": len(week_incidents),
    "resolved_count": len(resolved),
    "avg_mttr_minutes": round(avg_mttr, 1)
}

output_path = "data/summaries/weekly/${WEEK_START}.json"
with open(output_path, "w") as f:
    json.dump(output, f, indent=2)

print(f"Weekly summary written to {output_path}")
print(f"  Services tracked: {len(weekly_services)}")
print(f"  Incidents: {len(week_incidents)} total, {len(resolved)} resolved")
print(f"  Avg MTTR: {round(avg_mttr, 1)} minutes")
PYEOF

echo "Weekly aggregation complete: $OUTPUT_FILE"
