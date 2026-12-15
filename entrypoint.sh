#!/bin/bash

set -euo pipefail

# A sync cycle must finish well inside the sleep window. timeout bounds the
# whole cycle (download + import + analyze); a hung run — e.g. the upstream
# headless MFA prompt — fails loudly instead of blocking forever, and the
# distinct exit code feeds the Datadog sync-heartbeat monitor in malazan.xyz.
readonly SYNC_TIMEOUT="${SYNC_TIMEOUT:-3600}"
readonly METRICS_TIMEOUT="${METRICS_TIMEOUT:-1800}"
readonly SLEEP_SECONDS="${SLEEP_SECONDS:-86400}"
# --simple-output is a 4.x CLI flag; the 4.0.1 pin accepts it if ASCII log
# noise becomes a problem
readonly SYNC_CMD=(garmindb_cli.py --all --download --import --analyze --latest)
# Endpoint-only metrics (training status/ACWR, training readiness, race
# predictions) that GarminDB does not import; incremental mode resumes from
# the last stored date. Backfills run manually: fetch_metrics.py --start-date.
readonly METRICS_CMD=(python3 /usr/local/bin/fetch_metrics.py)
# Databases the cycle must leave consistent. garmin_metrics.db does not exist
# until fetch_metrics.py creates it on the first cycle; missing files are skipped.
# sleep.db and hrv.db exist since the garmindb 4.0.1 move (the 3.x schema
# kept sleep tables in garmin.db and HRV in garmin_monitoring.db).
readonly INTEGRITY_DBS=(
  garmin.db
  garmin_activities.db
  garmin_monitoring.db
  garmin_summary.db
  summary.db
  sleep.db
  hrv.db
  garmin_metrics.db
)

# PRAGMA integrity_check on every database, one failure log line per corrupt
# database, non-zero exit if any failed. quick_check is cheaper but skips
# table/index consistency, which is exactly what the 2026-12 garmin incident
# produced: a corrupt monitoring autoindex stayed silent for two cycles
# (analyze passed by scanning the table instead of the garbled index) and
# then crashed every cycle in analyze.summary().
check_db_integrity() {
  local status=0 db out
  for db_name in "${INTEGRITY_DBS[@]}"; do
    db="${HOME}/HealthData/DBs/${db_name}"
    if [ ! -f "${db}" ]; then
      continue
    fi
    out="$(sqlite3 "${db}" 'PRAGMA integrity_check;' 2>&1)"
    if [ "${out}" != "ok" ]; then
      echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] GarminDB integrity check FAILED for ${db_name}: ${out}"
      status=1
    fi
  done
  return "${status}"
}

while true; do
  echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] Starting GarminDB sync"
  set +e
  timeout "${SYNC_TIMEOUT}" "${SYNC_CMD[@]}" 2>&1
  exit_code=$?
  set -e
  if [ "${exit_code}" -eq 0 ]; then
    if check_db_integrity; then
      # The completion line only fires on a verified database: the malazan.xyz
      # sync-heartbeat monitor keys on it, so a corrupt cycle cannot pass
      # silently and pages within 25h while the corruption is at most one
      # cycle old — inside the litestream restore window.
      echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] GarminDB sync completed"
      timeout "${METRICS_TIMEOUT}" "${METRICS_CMD[@]}" 2>&1
      metrics_exit=$?
      echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] Metrics fetch exited ${metrics_exit}"
    else
      echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] GarminDB sync failed: corrupt database after import"
    fi
  else
    echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") [entrypoint] GarminDB sync failed with exit code ${exit_code}"
  fi
  sleep "${SLEEP_SECONDS}"
done
