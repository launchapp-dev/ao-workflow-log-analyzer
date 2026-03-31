# Log Analyzer — Project Context

## What This Project Does

This is an automated log analysis and alerting pipeline. It runs on a 15-minute schedule, reads
log files from configured sources, detects anomalies against learned baselines, and manages
GitHub issues for incidents. It also generates daily and weekly health reports.

## Key Data Flows

1. **collect-logs.sh** reads configured log sources from `config/log-sources.yaml`, tracks
   per-file byte offsets in `data/cursors.json`, and writes raw collection data to
   `data/collections/{timestamp}.json`. Only new lines since last run are processed.

2. **log-parser agent** normalizes the collection data into canonical format and writes:
   - `data/parsed/{timestamp}.json` — normalized log entries
   - `data/metrics/{timestamp}.json` — per-source counts and patterns

3. **anomaly-detector agent** compares current metrics against baselines stored in the
   memory MCP (exponential moving averages, entity name: "baseline:{service}"). Detects
   spikes, new patterns, and cross-service correlations. Writes anomalies to
   `data/anomalies/{timestamp}.json`.

4. **incident-reporter agent** reads `data/incidents/active.json` to deduplicate and manages
   GitHub issue lifecycle. Active incidents are keyed as "{service}:{type}".

5. **summary-writer agent** reads aggregated data from `data/summaries/` and writes reports
   to `output/daily/{date}.md`, `output/weekly/{date}.md`, and `output/dashboard.md`.

## Configuration Files

- `config/log-sources.yaml` — which log files to monitor, their formats, and field mappings
- `config/alerting.yaml` — GitHub repo for issues, severity thresholds, suppression rules
- `config/patterns.yaml` — known error patterns (regex) with severity labels
- `config/baselines.yaml` — initial baseline values before memory MCP learns real baselines

## Adding a New Log Source

Edit `config/log-sources.yaml` and add a new entry:
```yaml
- name: my-service
  path: "/var/log/my-service/app.log"
  format: json           # json | syslog | plain | nginx
  service: my-service
  tags: [backend]
  fields:                # Only needed for json format
    timestamp: "time"
    level: "level"
    message: "message"
```

## Timestamp Format

All output files use UTC timestamps. Filenames use `YYYY-MM-DDTHH-MM-SS` format (dashes
instead of colons to be filesystem-safe). The content inside files uses ISO 8601 with Z suffix.

## Incident Deduplication

Before creating a GitHub issue, `incident-reporter` checks `data/incidents/active.json` for
an existing incident keyed as `"{service}:{anomaly_type}"`. The cooldown is configurable in
`config/alerting.yaml` under `suppression.cooldown_minutes` (default: 30 minutes).

## Baseline Learning

The `anomaly-detector` stores learned baselines in the memory MCP as entities named
`"baseline:{service}"` with EMA values for error_rate_pct and lines_per_interval.
The first time the pipeline runs, it uses `config/baselines.yaml` defaults. After several
runs, it adapts to actual traffic patterns automatically (alpha=0.1, slow-adapting EMA).

## Sample Logs

The `sample-logs/` directory contains realistic example logs in all 4 supported formats.
These are the default sources in `config/log-sources.yaml` so the pipeline runs immediately
without external log infrastructure. The sample logs demonstrate several anomaly scenarios:
- JWT signature mismatch spike (auth service)
- LDAP outage causing auth failures (auth service)
- Database connection pool exhaustion (app-server)
- OOM kill and disk space warnings (system/syslog)
- 5xx spike correlated with database issues (nginx)
- SSH brute-force attempts (syslog)
