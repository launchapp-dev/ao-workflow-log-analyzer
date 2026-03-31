# Log Analysis & Alerting Pipeline

Automatically aggregates log files, detects anomalies and error spikes across services, creates GitHub issues for incidents, and generates daily and weekly health reports — all running on a 15-minute schedule with no human intervention.

## Workflow Diagram

```
Every 15 minutes (analyze-logs):
┌──────────────┐    ┌───────────────────┐    ┌──────────────────┐
│ collect-logs │───▶│ parse-and-classify│───▶│ detect-anomalies │
│  (command)   │    │   (log-parser)    │    │(anomaly-detector)│
└──────────────┘    └───────────────────┘    └────────┬─────────┘
                                                       │
                                           verdict: normal ──▶ [done]
                                           verdict: warning ─┐
                                           verdict: critical ┘
                                                       │
                                              ┌────────▼─────────┐
                                              │ report-incidents  │
                                              │(incident-reporter)│
                                              │ → GitHub Issues   │
                                              └──────────────────┘

Every day at 8am (daily-summary):
┌─────────────────┐    ┌──────────────────┐
│ aggregate-daily │───▶│ write-daily-report│
│   (command)     │    │  (summary-writer) │
└─────────────────┘    └──────────────────┘
                               │ writes: output/daily/{date}.md
                               │ writes: output/dashboard.md

Every Monday 9am (weekly-digest):
┌──────────────────┐    ┌────────────────────┐
│  collect-weekly  │───▶│ write-weekly-digest │
│   (command)      │    │  (summary-writer)   │
└──────────────────┘    └──────────┬──────────┘
                                   │
                       verdict: healthy ──▶ [done]
                       verdict: degraded ─┐
                       verdict: needs-attention ┘
                                   │
                          ┌────────▼──────────┐
                          │ file-weekly-issues │
                          │(incident-reporter) │
                          └───────────────────┘
```

## Quick Start

```bash
cd examples/log-analyzer

# Configure your GitHub repo for incident issues
edit config/alerting.yaml   # set github.repo

# Set required environment variable
export GITHUB_TOKEN=your-token-here

# Start the daemon — schedules activate automatically
ao daemon start --autonomous

# Or run workflows manually
ao workflow run analyze-logs      # analyze current logs
ao workflow run daily-summary     # generate today's report
ao workflow run weekly-digest     # generate weekly digest

# Watch live
ao daemon stream --pretty
```

## Agents

| Agent | Model | Role |
|---|---|---|
| **log-parser** | claude-haiku-4-5 | Fast format normalization — parses JSON/nginx/syslog/plaintext into canonical form, extracts error fingerprints |
| **anomaly-detector** | claude-sonnet-4-6 | Pattern analysis — detects error spikes vs baseline EMA, new patterns, volume anomalies, cross-service correlations |
| **incident-reporter** | claude-sonnet-4-6 | GitHub lifecycle — creates/updates/closes issues with structured incident data, deduplicates alerts |
| **summary-writer** | claude-sonnet-4-6 | Report generation — daily health reports, weekly digests, live dashboard with trend analysis |

## AO Features Demonstrated

- **Scheduled workflows** — three independent schedules (15min, daily, weekly) with `schedules.yaml`
- **Command phases** — bash scripts handle bulk log collection/aggregation using `grep`, `awk`, `wc`, `jq`
- **Decision contracts** — `detect-anomalies` and `write-weekly-digest` emit structured verdicts that route workflow execution
- **Conditional routing** — `on_verdict` skips `report-incidents` when everything is normal, preventing noise
- **Multi-model pipeline** — Haiku for fast parsing, Sonnet for reasoning and report writing
- **Memory MCP** — `anomaly-detector` learns baseline error rates via exponential moving averages across runs
- **Sequential-thinking MCP** — used for multi-service failure correlation and root cause reasoning
- **GitHub MCP** — `incident-reporter` manages full issue lifecycle (create, comment, resolve, close)
- **Cursor-based collection** — tracks byte offsets in `data/cursors.json` to process only new log lines each run
- **Configurable thresholds** — error patterns in `config/patterns.yaml`, alert rules in `config/alerting.yaml`

## Requirements

### API Keys / Tokens

| Variable | Required For |
|---|---|
| `GITHUB_TOKEN` | Creating/updating incident issues via gh-cli-mcp |

### Configuration

Edit `config/alerting.yaml` before first run:
```yaml
github:
  repo: "your-org/your-repo"   # Where incident issues will be created
```

### Log Sources

Configured in `config/log-sources.yaml`. Ships with sample logs in `sample-logs/` for immediate testing:
- `app-server.log` — JSON-structured application logs
- `nginx-access.log` — Nginx Combined Log Format access logs
- `syslog.log` — Syslog format system logs
- `auth-service.jsonl` — JSONL auth service logs

Add your own log files by editing `config/log-sources.yaml`.

## Directory Layout

```
config/
├── log-sources.yaml      # Log file paths, formats, service names
├── alerting.yaml         # GitHub repo, severity thresholds, suppression
├── patterns.yaml         # Known error patterns to track
└── baselines.yaml        # Initial baseline values (learned baselines live in memory MCP)

scripts/
├── collect-logs.sh       # Cursor-based log collection, byte offset tracking
├── aggregate-daily.sh    # Aggregate 24h of metrics into daily summary
└── collect-weekly.sh     # Aggregate 7 daily summaries into weekly

sample-logs/              # Realistic sample logs in 4 formats for testing

data/
├── cursors.json          # Per-file byte offset tracking
├── collections/          # Raw collected data per 15-min run
├── parsed/               # Normalized, classified log entries
├── metrics/              # Per-source counts and pattern frequencies
├── anomalies/            # Detected anomalies per run
└── incidents/
    ├── active.json       # Currently open GitHub issues
    └── history.json      # All historical incidents

output/
├── dashboard.md          # Live status dashboard
├── daily/                # Daily health reports
└── weekly/               # Weekly digest reports
```

## Sample Output

After running `analyze-logs` on the included sample logs, you will see:

**Anomalies detected:**
- `auth` service: JWT signature mismatch spike (5 failures in 5 seconds → critical)
- `auth` service: LDAP backend down (47 failed auth requests → critical)
- `system`: OOM kill event, disk space warning at 92%, SSH brute-force attempts
- `nginx`: 5xx spike (4 errors in 2 minutes during db connection failure window)

**Cross-service correlation:** Database connection pool exhaustion in `app-server` correlates with 503 errors in `nginx` — same 2-minute window.
