#!/usr/bin/env bash
# One-screen health summary. Exit status 0 = everything fine, 1 = a problem.
#
#   scripts/status.sh
#
# Checks: container health, the public storefront and its link to Laravel,
# free disk space, and how old the newest backup is. Safe to run from cron.
# Thresholds (override in the environment): DISK_WARN_PERCENT=80, BACKUP_MAX_AGE_HOURS=48.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

problems=0
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; problems=$((problems + 1)); }

require_env_file
echo "Containers"
for svc in db api queue scheduler frontend gateway; do
    state="$(service_health "$svc")"
    if [ "$state" = "healthy" ] || [ "$state" = "running" ]; then ok "$svc ($state)"; else bad "$svc ($state)"; fi
done

echo "Endpoints"
if dc exec -T gateway wget -qO- http://127.0.0.1:8080/api/health >/dev/null 2>&1; then ok "Laravel /api/health (internal)"; else bad "Laravel /api/health (internal)"; fi
if curl -fsS -m 10 -o /dev/null http://127.0.0.1/healthz 2>/dev/null; then ok "storefront /healthz via gateway"; else bad "storefront /healthz via gateway"; fi
if curl -fsS -m 15 -o /dev/null http://127.0.0.1/health 2>/dev/null; then ok "/health page (Next.js reaches Laravel)"; else bad "/health page (Next.js reaches Laravel)"; fi

echo "Disk"
used="$(df -P "$DEPLOY_DIR" | awk 'NR==2 {gsub("%","",$5); print $5}')"
if [ "${used:-100}" -lt "${DISK_WARN_PERCENT:-80}" ]; then ok "${used}% used"; else bad "${used}% used (limit ${DISK_WARN_PERCENT:-80}%)"; fi

echo "Backups"
newest="$(ls -1 "$BACKUP_DIR"/eshop-*-db.sql.gz 2>/dev/null | sort | tail -n 1 || true)"
if [ -z "$newest" ]; then
    bad "no backup yet in $BACKUP_DIR"
else
    age_h=$(( ($(date +%s) - $(stat -c %Y "$newest")) / 3600 ))
    if [ "$age_h" -le "${BACKUP_MAX_AGE_HOURS:-48}" ]; then ok "newest is ${age_h}h old"; else bad "newest is ${age_h}h old (limit ${BACKUP_MAX_AGE_HOURS:-48}h)"; fi
fi

echo
if [ "$problems" -eq 0 ]; then echo "All checks passed."; else echo "$problems problem(s) found."; fi
[ "$problems" -eq 0 ]
