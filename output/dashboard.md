# Log Health Dashboard

**Last Updated**: _(run daily-summary workflow to populate)_

**Overall Status**: UNKNOWN — no data yet

## Service Health

| Service | Volume | Error Rate | Trend | Status |
|---|---|---|---|---|
| _(run analyze-logs to populate)_ | — | — | — | — |

## Active Incidents

None recorded yet.

## Quick Start

```bash
cd examples/log-analyzer
ao daemon start
ao workflow run analyze-logs     # or wait for 15-min schedule
ao workflow run daily-summary    # generate today's report
```
