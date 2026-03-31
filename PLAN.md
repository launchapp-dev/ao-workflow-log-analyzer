# Log Analyzer & Alerting Pipeline — Build Plan

## Overview

Log analysis and alerting pipeline — aggregate log files from configured directories,
parse structured (JSON) and unstructured (syslog, plain text) formats, detect patterns
and anomalies (error spikes, latency outliers, unusual access patterns), correlate events
across services, create GitHub issues for confirmed incidents, and generate daily log
health summaries with trending patterns.

All operations use real, existing tools: `grep`, `awk`, `wc`, `jq`, `sort`, `uniq` via
command phases for fast log parsing, filesystem MCP for reading log files and writing
reports, GitHub MCP for incident issue creation, sequential-thinking MCP for complex
anomaly correlation, and memory MCP for baseline metrics storage.

---

## Agents (4)

| Agent | Model | Role |
|---|---|---|
| **log-parser** | claude-haiku-4-5 | Fast extraction — parses raw log lines into structured events, normalizes formats |
| **anomaly-detector** | claude-sonnet-4-6 | Pattern analysis — detects error spikes, latency outliers, unusual access patterns, correlates across services |
| **incident-reporter** | claude-sonnet-4-6 | Incident management — creates/updates GitHub issues for detected anomalies, manages incident lifecycle |
| **summary-writer** | claude-sonnet-4-6 | Report generation — produces daily log health summaries, trending pattern reports, weekly digests |

### MCP Servers Used by Agents

- **filesystem** — all agents read log files from configured directories and write reports/data
- **github** (gh-cli-mcp) — incident-reporter creates/updates GitHub issues for incidents
- **sequential-thinking** — anomaly-detector uses for multi-service failure correlation and root cause reasoning
- **memory** (@modelcontextprotocol/server-memory) — anomaly-detector stores baseline error rates, normal log volume, known patterns

---

## Workflows (3)

### 1. `analyze-logs` (primary — scheduled every 15 minutes)

Core analysis loop: aggregate logs -> parse -> detect anomalies -> act on incidents.

**Phases:**

1. **collect-logs** (command)
   - Script: `scripts/collect-logs.sh`
   - Reads source directories from `config/log-sources.yaml`
   - For each configured log source:
     - Tracks last-read position in `data/cursors.json` (byte offset per file)
     - Reads new lines since last cursor position using `tail -c +{offset}`
     - Counts total new lines, error lines (grep -c), warning lines
     - Extracts structured fields with `jq` for JSON logs, `awk` for syslog
   - Writes raw collected data to `data/collections/{timestamp}.json`:
     - Per-source: `{source, file, new_lines, error_count, warn_count, sample_errors[]}`
   - Updates `data/cursors.json` with new byte offsets
   - Timeout: 60 seconds total
   - Exit 0 always (missing files or permission errors logged as data, not failures)

2. **parse-and-classify** (agent: log-parser)
   - Reads latest collection from `data/collections/`
   - For each log source, normalizes entries into canonical format:
     - `{timestamp, level, service, message, metadata{}}`
   - Classifies log entries by severity: `critical`, `error`, `warning`, `info`
   - Extracts key patterns: stack traces, HTTP status codes, latency values, IP addresses
   - Groups related entries (e.g., same stack trace, same error code)
   - Writes `data/parsed/{timestamp}.json` with normalized, classified entries
   - Writes `data/metrics/{timestamp}.json` with per-source counts:
     - `{source, total_lines, by_level: {critical, error, warning, info}, unique_errors, top_patterns[]}`

3. **detect-anomalies** (agent: anomaly-detector)
   - Reads latest parsed data from `data/parsed/` and `data/metrics/`
   - Reads recent history from `data/metrics/` (last 24 data points = 6 hours)
   - Reads baseline metrics from memory MCP (rolling averages)
   - Detection rules:
     - **Error spike**: error rate > 2x baseline over 3 consecutive intervals
     - **New error pattern**: error message/stack trace not seen in last 24h of baselines
     - **Volume anomaly**: log volume > 3x or < 0.3x baseline (burst or silence)
     - **Latency outlier**: extracted latency values > p99 of baseline
     - **Cross-service correlation**: multiple services showing errors in same time window
   - Uses sequential-thinking for complex multi-service correlation
   - Updates memory MCP with latest baseline calculations (exponential moving average)
   - Writes `data/anomalies/{timestamp}.json` with detected issues
   - Decision contract: `{verdict: "normal" | "warning" | "critical", anomalies[], reasoning}`

4. **report-incidents** (agent: incident-reporter)
   - Only runs when verdict is "warning" or "critical"
   - Reads `data/anomalies/{timestamp}.json` and `data/incidents/active.json`
   - For each detected anomaly:
     - **New incident**: creates GitHub issue with labels `log-alert`, `severity:{level}`, `service:{name}`
       - Issue body: affected service, error pattern, frequency, sample log lines, timeline
     - **Existing incident (still active)**: adds comment with latest data
     - **Existing incident (now resolved)**: adds resolution comment, closes issue
   - Uses gh-cli-mcp for all GitHub operations
   - Writes updated `data/incidents/active.json`
   - Appends to `data/incidents/history.json`

**Routing:**
- `detect-anomalies` verdict "normal" -> skip report-incidents, end
- `detect-anomalies` verdict "warning" or "critical" -> proceed to report-incidents

### 2. `daily-summary` (scheduled daily at 8am)

Aggregates 24h of log data into a comprehensive daily health summary.

**Phases:**

1. **aggregate-daily** (command)
   - Script: `scripts/aggregate-daily.sh`
   - Reads all metrics files from `data/metrics/` for the last 24 hours
   - Calculates per-source:
     - Total log volume, error count, warning count
     - Error rate trend (by hour)
     - Top 10 most frequent error patterns
     - Quietest and busiest hours
   - Reads incident history from `data/incidents/history.json` for last 24h
   - Writes `data/summaries/daily/{date}.json`

2. **write-daily-report** (agent: summary-writer)
   - Reads daily summary from `data/summaries/daily/{date}.json`
   - Reads active incidents from `data/incidents/active.json`
   - Reads previous daily summaries for trend comparison (last 7 days)
   - Produces `output/daily/{date}.md`:
     - **Health overview**: per-service health indicator (healthy/degraded/critical)
     - **Key metrics**: total volume, error rates, top errors by frequency
     - **Anomalies detected**: list of anomalies with timestamps and resolution status
     - **Trending patterns**: errors increasing/decreasing over the week
     - **Active incidents**: currently open GitHub issues with age
     - **Recommendations**: services needing attention based on trends
   - Produces `output/dashboard.md` — updated live dashboard

### 3. `weekly-digest` (scheduled every Monday 9am)

Weekly trend analysis and pattern report.

**Phases:**

1. **collect-weekly** (command)
   - Script: `scripts/collect-weekly.sh`
   - Reads all daily summaries from `data/summaries/daily/` for the past 7 days
   - Reads all incident history for the week
   - Calculates:
     - Weekly error volume and rates per service
     - New vs recurring error patterns
     - Incident count, MTTR, most-affected services
     - Day-over-day trend for each service
   - Writes `data/summaries/weekly/{date}.json`

2. **write-weekly-digest** (agent: summary-writer)
   - Reads weekly summary and incident history
   - Produces `output/weekly/{date}.md`:
     - **Executive summary**: overall log health, biggest issues, improvements
     - **Per-service breakdown**: volume, error rates, incidents, trends
     - **Pattern analysis**: recurring vs transient errors, new error types
     - **Incident recap**: all incidents with root cause, duration, resolution
     - **Week-over-week comparison**: this week vs previous
     - **Action items**: services needing investigation or cleanup
   - Decision contract: `{verdict: "healthy" | "degraded" | "needs-attention", services_flagged[], reasoning}`

3. **file-weekly-issues** (agent: incident-reporter)
   - Only runs when verdict is "degraded" or "needs-attention"
   - Creates a GitHub issue summarizing weekly log health concerns
   - Labels: `weekly-digest`, `log-health`, `priority:{level}`
   - Lists services needing attention with specific recommendations

---

## Decision Contracts

### detect-anomalies verdict
```json
{
  "verdict": "normal | warning | critical",
  "anomalies": [
    {
      "type": "error_spike | new_pattern | volume_anomaly | latency_outlier | cross_service",
      "service": "auth-service",
      "description": "Error rate 5x baseline in last 3 intervals",
      "severity": "critical",
      "sample_entries": ["2026-03-31T12:00:01Z ERROR auth failed: token expired"]
    }
  ],
  "reasoning": "Auth service showing sustained error spike correlated with user-api timeout increase"
}
```

### write-weekly-digest verdict
```json
{
  "verdict": "healthy | degraded | needs-attention",
  "services_flagged": ["auth-service", "payment-api"],
  "total_incidents": 4,
  "reasoning": "Auth service had 3 incidents this week, up from 0 last week — investigate token refresh logic"
}
```

---

## Directory Layout

```
config/
├── log-sources.yaml          # Log file paths, formats, and service names
├── alerting.yaml             # GitHub repo, severity thresholds, suppression rules
├── patterns.yaml             # Known error patterns to track (regex + labels)
└── baselines.yaml            # Initial baseline values (overridden by learned baselines)

scripts/
├── collect-logs.sh           # Read new log lines, track cursors, extract counts
├── aggregate-daily.sh        # Aggregate 24h of metrics into daily summary
└── collect-weekly.sh         # Aggregate 7 days of daily summaries into weekly

data/
├── cursors.json              # Per-file byte offset tracking (last read position)
├── collections/{ts}.json     # Raw collected data per analysis run
├── parsed/{ts}.json          # Normalized, classified log entries
├── metrics/{ts}.json         # Per-source counts and pattern frequencies
├── anomalies/{ts}.json       # Detected anomalies per run
├── incidents/
│   ├── active.json           # Currently open incidents (service -> issue#)
│   └── history.json          # All incidents with resolution data
└── summaries/
    ├── daily/{date}.json     # Daily aggregated metrics
    └── weekly/{date}.json    # Weekly aggregated metrics

output/
├── dashboard.md              # Live dashboard (updated daily)
├── daily/{date}.md           # Daily log health reports
└── weekly/{date}.md          # Weekly log health digests

sample-logs/                  # Sample log files for testing
├── app-server.log            # JSON-structured application logs
├── nginx-access.log          # Nginx access log format
├── syslog.log                # Syslog format system logs
└── auth-service.jsonl        # JSONL auth service logs
```

---

## Config Files

### config/log-sources.yaml
```yaml
sources:
  - name: app-server
    path: "sample-logs/app-server.log"
    format: json                        # json | syslog | plain | nginx
    service: app-server
    tags: [critical, backend]
    fields:                             # For JSON logs: field mapping
      timestamp: "ts"
      level: "level"
      message: "msg"
      service: "service"

  - name: nginx-access
    path: "sample-logs/nginx-access.log"
    format: nginx
    service: nginx
    tags: [standard, proxy]

  - name: system-logs
    path: "sample-logs/syslog.log"
    format: syslog
    service: system
    tags: [standard, infra]

  - name: auth-service
    path: "sample-logs/auth-service.jsonl"
    format: json
    service: auth
    tags: [critical, auth]
    fields:
      timestamp: "timestamp"
      level: "severity"
      message: "message"
      service: "component"
```

### config/alerting.yaml
```yaml
github:
  repo: "your-org/log-incidents"
  labels_prefix: "log-alert"

thresholds:
  warning:
    error_rate_multiplier: 2.0          # >2x baseline error rate
    volume_multiplier: 3.0              # >3x baseline volume
    new_pattern_count: 3                # 3+ new error patterns in one interval
  critical:
    error_rate_multiplier: 5.0          # >5x baseline error rate
    consecutive_error_intervals: 3     # 3 consecutive intervals with elevated errors
    volume_silence_multiplier: 0.1     # <10% of baseline volume (service may be down)

suppression:
  ignore_patterns:                      # Regex patterns to ignore
    - "health.?check"
    - "favicon.ico"
    - "robots.txt"
  cooldown_minutes: 30                  # Don't re-alert for same service within 30 min

incident_rules:
  create_after_consecutive_warnings: 2
  auto_resolve_after_normal_intervals: 4
```

### config/patterns.yaml
```yaml
# Known error patterns to track — matched against normalized messages
patterns:
  - name: auth-failure
    regex: "(auth|authentication|login).*(fail|denied|reject|expire)"
    severity: error
    tags: [security, auth]

  - name: db-connection
    regex: "(database|db|sql).*(connect|timeout|refuse|pool)"
    severity: critical
    tags: [infrastructure, database]

  - name: oom-error
    regex: "(out of memory|oom|heap|memory.*(exceed|limit|full))"
    severity: critical
    tags: [infrastructure, memory]

  - name: rate-limit
    regex: "(rate.?limit|throttl|too many request|429)"
    severity: warning
    tags: [api, capacity]

  - name: ssl-error
    regex: "(ssl|tls|certificate).*(error|expire|invalid|verify)"
    severity: error
    tags: [security, network]

  - name: disk-space
    regex: "(disk|storage|volume).*(full|space|quota|exceed)"
    severity: critical
    tags: [infrastructure, storage]

  - name: timeout
    regex: "(timeout|timed.?out|deadline.*(exceed|expire))"
    severity: warning
    tags: [performance, network]
```

### config/baselines.yaml
```yaml
# Initial baseline values — these are overridden by learned baselines in memory MCP
# Provide reasonable defaults for the first few runs before enough history exists
defaults:
  lines_per_interval: 500              # Expected log lines per 15-min interval
  error_rate_pct: 2.0                  # Expected ~2% of lines are errors
  warning_rate_pct: 5.0                # Expected ~5% of lines are warnings

per_service:
  app-server:
    lines_per_interval: 1000
    error_rate_pct: 1.5
  nginx:
    lines_per_interval: 5000
    error_rate_pct: 0.5
  auth:
    lines_per_interval: 300
    error_rate_pct: 3.0
  system:
    lines_per_interval: 200
    error_rate_pct: 1.0
```

---

## Schedules

```yaml
schedules:
  - id: analyze-logs-loop
    cron: "*/15 * * * *"
    workflow_ref: analyze-logs
    enabled: true

  - id: daily-log-summary
    cron: "0 8 * * *"
    workflow_ref: daily-summary
    enabled: true

  - id: weekly-log-digest
    cron: "0 9 * * 1"
    workflow_ref: weekly-digest
    enabled: true
```

---

## Key Design Decisions

1. **Cursor-based collection** — tracks byte offsets per file so each 15-minute run only
   processes new log lines. No duplicate processing, no missed lines. The cursor file
   persists across runs in `data/cursors.json`.

2. **Haiku for parsing, Sonnet for reasoning** — the log-parser agent uses Haiku because
   log parsing is pattern matching that doesn't need deep reasoning. The anomaly-detector
   and summary-writer use Sonnet for correlation analysis and insightful reporting.

3. **Command phases for heavy lifting** — `grep`, `awk`, `wc`, `jq` handle the bulk data
   extraction in the collect-logs script. LLM agents handle classification, correlation,
   and natural language output where they add real value.

4. **Configurable patterns** — known error patterns are defined in `patterns.yaml` so users
   can customize what to watch for without modifying agent logic. The anomaly-detector also
   discovers NEW patterns not in the config.

5. **Memory MCP for learned baselines** — rather than static thresholds, the anomaly-detector
   learns normal behavior over time using exponential moving averages stored in the memory
   MCP. This adapts to changing load patterns automatically.

6. **Three-tier scheduling** — 15-minute analysis catches issues quickly, daily summaries
   provide trend visibility, weekly digests surface systemic problems. Each has its own
   workflow to keep concerns clean.

7. **Sample logs included** — the repo ships with realistic sample log files in multiple
   formats so users can run the pipeline immediately without configuring external log sources.

8. **Suppression and deduplication** — alerting config includes pattern suppression (ignore
   health checks, favicon) and cooldown periods to prevent alert storms. Incidents are
   deduplicated by checking active.json before creating new GitHub issues.
