#!/usr/bin/env bash
set -euo pipefail
[[ ${EUID} -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
base=/opt/hammojud
purge=0
case "${1:-}" in
  "") ;;
  --purge) purge=1 ;;
  *) echo 'Usage: bash uninstall.sh [--purge]' >&2; exit 2 ;;
esac
[[ -f "$base/.env" ]] || { echo 'HamMojud configuration not found.' >&2; exit 1; }
release=$(find "$base/releases" -mindepth 1 -maxdepth 2 -type f -name compose.yaml -printf '%T@ %h\n' | sort -nr | sed -n '1p' | cut -d' ' -f2-)
[[ -n "$release" && -f "$release/compose.yaml" ]] || { echo 'Compose release not found.' >&2; exit 1; }
if ((purge)); then
  [[ -r /dev/tty ]] || { echo 'Interactive confirmation required.' >&2; exit 1; }
  read -r -p 'تمام داده‌ها، توکن‌ها و گواهی هم‌موجود حذف می‌شوند. برای تأیید DELETE را وارد کنید: ' answer </dev/tty
  [[ "$answer" == DELETE ]] || { echo 'Cancelled.'; exit 1; }
  docker compose --project-name hammojud --env-file "$base/.env" -f "$release/compose.yaml" down --volumes
  rm -rf -- "$base"
  echo 'هم‌موجود و داده‌های آن حذف شدند.'
else
  docker compose --project-name hammojud --env-file "$base/.env" -f "$release/compose.yaml" down
  echo 'سرویس حذف شد. فایل‌های تنظیمات و حجم داده حفظ شدند.'
fi
