#!/usr/bin/env bash
set -euo pipefail
[[ ${EUID} -eq 0 ]] || { echo 'با sudo اجرا کنید.' >&2; exit 1; }
base="${HAMMOJUD_HOME:-/opt/hammojud}"
[[ -f "$base/.env" ]] || { echo 'نصب قبلی پیدا نشد. ابتدا نصب اولیه را انجام دهید.' >&2; exit 1; }
command -v docker >/dev/null && docker compose version >/dev/null || { echo 'Docker Compose در دسترس نیست.' >&2; exit 1; }
command -v curl >/dev/null || { echo 'curl را نصب کنید.' >&2; exit 1; }
umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
url=https://raw.githubusercontent.com/amir456321/hammojud-linux/main
for file in install.sh hammojud-source.tar.gz; do
  curl -fsSL --retry 2 "$url/$file" -o "$tmp/$file"
done
bash -n "$tmp/install.sh"
expected=$(sed -n 's/^expected="\([a-f0-9]*\)"/\1/p' "$tmp/install.sh")
[[ ${#expected} -eq 64 && "$(sha256sum "$tmp/hammojud-source.tar.gz" | cut -d' ' -f1)" == "$expected" ]] || { echo 'بسته با checksum نصب‌کننده مطابقت ندارد.' >&2; exit 1; }
mapfile -t apps < <(docker ps -a --filter label=com.docker.compose.project=hammojud --filter label=com.docker.compose.service=app --format '{{.ID}}')
[[ ${#apps[@]} -eq 1 && -n "${apps[0]}" ]] || { echo 'کانتینر یکتای هم‌موجود پیدا نشد؛ پیش از به‌روزرسانی وضعیت را بررسی کنید.' >&2; exit 1; }
cid="${apps[0]}"
backup="$base/backups/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$backup/data"
cp -a "$base/.env" "$backup/.env"
[[ ! -f "$base/owner-password" ]] || cp -a "$base/owner-password" "$backup/owner-password"
running=$(docker inspect -f '{{.State.Running}}' "$cid")
restart_needed=0
restore_service() {
  if ((restart_needed)); then docker start "$cid" >/dev/null || echo 'راه‌اندازی مجدد کانتینر قبلی ناموفق بود.' >&2; fi
}
trap 'restore_service; rm -rf -- "$tmp"' EXIT
if [[ "$running" == true ]]; then
  docker stop "$cid" >/dev/null
  restart_needed=1
fi
docker cp "$cid:/data/." "$backup/data/"
if ((restart_needed)); then
  docker start "$cid" >/dev/null
  restart_needed=0
fi
echo "پشتیبان محلی در $backup ذخیره شد. آن را محرمانه نگه دارید."
bash "$tmp/install.sh"
echo 'به‌روزرسانی اجرا شد. صفحه ورود و گزارش سرویس را بررسی کنید.'
