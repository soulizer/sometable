#!/bin/bash
# disk-guard.sh - prevent the root filesystem from filling up.
# Safe-by-design: never touches website files, databases, running containers or live swap.
# Log: /var/log/disk-guard.log   Alerts: /var/log/disk-guard.alert
# Installed in root crontab to run every 10 minutes.

LOG=/var/log/disk-guard.log
ALERT=/var/log/disk-guard.alert
WARN=85
HIGH=92
SNAPSHOT_DIR=/www/backups/sometable
KEEP_SNAPSHOTS=6
LOG_MAX_BYTES=$((5*1024*1024))

ts() { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*" >> "$LOG"; }
used() { df -P / | awk 'NR==2 {gsub("%","",$5); print $5}'; }
avail() { df -h / | awk 'NR==2 {print $4}'; }

# keep our own log bounded
if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt "$LOG_MAX_BYTES" ]; then
  tail -c $((LOG_MAX_BYTES/2)) "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

U=$(used)
if [ "$U" -lt "$WARN" ]; then
  exit 0
fi

log "WARN: root filesystem ${U}% used (avail $(avail)) - starting safe cleanup"

# 1) Thin automatic Baserow snapshots, keep newest N directories only.
if [ -d "$SNAPSHOT_DIR" ]; then
  ls -1dt "$SNAPSHOT_DIR"/*/ 2>/dev/null | tail -n +$((KEEP_SNAPSHOTS + 1)) |
  while IFS= read -r d; do
    rm -rf -- "$d" 2>/dev/null && log "removed old snapshot ${d}"
  done
fi

# 2) Docker: dangling images + build cache only (volumes and containers untouched).
if command -v docker >/dev/null 2>&1; then
  docker image prune -f >/dev/null 2>&1 && log "docker image prune done"
  docker builder prune -f >/dev/null 2>&1 && log "docker builder prune done"
fi

# 3) systemd journal: cap at 200M.
journalctl --vacuum-size=200M >/dev/null 2>&1 && log "journal vacuum done"

# 4) Old rotated logs only (never the active *.log files).
find /www/wwwlogs -maxdepth 1 -type f -name '*.log-*' -mtime +14 -delete 2>/dev/null
find /var/log -maxdepth 1 -type f -name '*.gz' -mtime +30 -delete 2>/dev/null

# 5) Emergency measures when still above HIGH.
U2=$(used)
if [ "$U2" -ge "$HIGH" ]; then
  yum clean all >/dev/null 2>&1 && log "yum clean all done"
  # Guards against a runaway syslog: truncate active system logs above 1G.
  # (Only truncates; rsyslog keeps its file descriptors valid.)
  find /var/log -maxdepth 1 -type f -size +1G \
       \( -name messages -o -name maillog -o -name secure -o -name cron \) \
       -exec truncate -s 0 {} \; 2>/dev/null && log "truncated oversized system logs"
  # Remove dangling opencode/puppeteer binary caches that are safe to regenerate.
  rm -rf /tmp/opencode_install_* 2>/dev/null
fi

U3=$(used)
log "after cleanup: ${U3}% used (avail $(avail))"
if [ "$U3" -ge "$HIGH" ]; then
  echo "[$(ts)] CRITICAL root still ${U3}% used, avail $(avail) - manual action needed" >> "$ALERT"
fi

exit 0
