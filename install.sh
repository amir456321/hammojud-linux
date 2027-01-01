#!/usr/bin/env bash
set -euo pipefail

# Use color only on interactive terminals that support it.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]]; then
  C_TITLE=$'\033[1;36m'; C_OK=$'\033[1;32m'; C_WARN=$'\033[1;33m'; C_ERR=$'\033[1;31m'; C_END=$'\033[0m'
else
  C_TITLE=; C_OK=; C_WARN=; C_ERR=; C_END=
fi
stage="آغاز نصب"
heading() { stage="$1"; printf '\n%s========== %s ==========%s\n' "$C_TITLE" "$stage" "$C_END"; }
ok() { printf '%s[OK]%s %s\n' "$C_OK" "$C_END" "$1"; }
warn() { printf '%s[!]%s %s\n' "$C_WARN" "$C_END" "$1" >&2; }
fail() { printf '%s[خطا]%s %s\n' "$C_ERR" "$C_END" "$1" >&2; }
trap 'fail "نصب در مرحله «$stage» ناموفق بود. خروجی بالاتر را بررسی کنید."' ERR
heading "هم‌موجود | نصب و راه‌اندازی"
[[ ${EUID} -eq 0 ]] || { fail 'نصب را با sudo یا کاربر root اجرا کنید.' >&2; exit 1; }
src="$(cd "$(dirname "$0")" && pwd)"
base="${HAMMOJUD_HOME:-/opt/hammojud}"
archive="$src/hammojud-source.tar.gz"
expected="3cad3b1fe4c02a69263111bc9f2a5bc756de6e6087d335cab6b79df63430cacf"
heading "۱ | بررسی بسته و پیش‌نیازها"
[[ -f "$archive" ]] || { fail "بسته منبع پیدا نشد."; exit 1; }
[[ "$(sha256sum "$archive" | cut -d ' ' -f 1)" == "$expected" ]] || { fail "اثر انگشت بسته با نصب‌کننده مطابقت ندارد."; exit 1; }
ok "صحت بسته تأیید شد."
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  . /etc/os-release
  case "${ID:-}" in ubuntu|debian) distro="$ID";; *) fail 'نصب خودکار Docker فقط برای Ubuntu و Debian پشتیبانی می‌شود.' >&2; exit 1;; esac
  [[ "$(ps -p 1 -o comm=)" == systemd ]] || { fail 'برای نصب خودکار Docker وجود systemd لازم است.'; exit 1; }
  if command -v docker >/dev/null; then
    fail 'Docker موجود است. افزونه Compose را نصب کنید و دوباره تلاش کنید. بسته‌های موجود حذف نمی‌شوند.' >&2
    exit 1
  fi
  for pkg in docker.io docker-doc docker-compose podman-docker containerd runc; do
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
      fail "بسته $pkg با نصب خودکار تداخل دارد. Docker موجود را بررسی کنید." >&2; exit 1
    fi
  done
  warn "Docker و Compose نصب می‌شوند. ممکن است چند دقیقه زمان ببرد."
  apt-get update
  apt-get install -y ca-certificates curl
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/$distro/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  arch="$(dpkg --print-architecture)"
  printf 'Types: deb\nURIs: https://download.docker.com/linux/%s\nSuites: %s\nComponents: stable\nArchitectures: %s\nSigned-By: /etc/apt/keyrings/docker.asc\n' "$distro" "${VERSION_CODENAME:?}" "$arch" > /etc/apt/sources.list.d/hammojud-docker.sources
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
docker info >/dev/null
ok "Docker و Compose آماده‌اند."
heading "۲ | تنظیمات دامنه و دسترسی"
umask 077
install -d -m 0700 "$base" "$base/releases"
created=0
if [[ ! -f "$base/.env" ]]; then
  domain="${1:-}"
  if [[ -z "$domain" ]]; then
    [[ -r /dev/tty ]] || { echo 'A terminal is required to enter the domain.' >&2; exit 1; }
    read -r -p 'دامنه عمومی سامانه (بدون https): ' domain </dev/tty
  fi
  [[ "$domain" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { fail 'نام دامنه معتبر نیست.'; exit 1; }
  read_port() {
    local label="$1" default="$2" answer
    [[ -r /dev/tty ]] || { printf '%s' "$default"; return; }
    while true; do
      read -r -p "$label [$default]: " answer </dev/tty
      answer="${answer:-$default}"
      if [[ "$answer" =~ ^[0-9]{1,5}$ ]] && (( 10#$answer >= 1 && 10#$answer <= 65535 )); then
        printf '%s' "$((10#$answer))"; return
      fi
      echo 'پورت باید بین ۱ و ۶۵۵۳۵ باشد.' >&2
    done
  }
  http_port="$(read_port 'پورت HTTP روی سرور' 80)"
  while true; do
    https_port="$(read_port 'پورت HTTPS روی سرور' 443)"
    [[ "$https_port" != "$http_port" ]] && break
    [[ -r /dev/tty ]] || { fail 'پورت‌های HTTP و HTTPS باید متفاوت باشند.'; exit 1; }
    echo 'پورت‌های HTTP و HTTPS باید متفاوت باشند.' >&2
  done
  public_https_port="$(read_port 'پورت HTTPS در نشانی عمومی (در صورت فوروارد ممکن است ۴۴۳ باشد)' "$https_port")"
  authority="$domain"
  [[ "$public_https_port" == 443 ]] || authority="$domain:$public_https_port"
  heading "۳ | ایجاد اطلاعات ورود اولیه"
  docker pull node:22-bookworm-slim
  # All generated values stay on this server.
  values=$(docker run --rm node:22-bookworm-slim node -e 'const c=require("crypto"),p=c.randomBytes(24).toString("base64url"),s=c.randomBytes(16).toString("hex");console.log(JSON.stringify({p,hash:s+":"+c.scryptSync(p,s,64).toString("hex"),session:c.randomBytes(32).toString("hex"),store:c.randomBytes(32).toString("base64")}))')
  webzi=""
  if [[ -r /dev/tty ]]; then
    read -r -p 'Webzi API hostname (blank to configure later): ' webzi </dev/tty || true
  fi
  [[ -z "$webzi" || "$webzi" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { fail 'نام میزبان وبزی معتبر نیست.'; exit 1; }
  printf 'DOMAIN=%s\nHTTP_PORT=%s\nHTTPS_PORT=%s\nPUBLIC_HTTPS_PORT=%s\nAPP_ORIGIN=https://%s\nWEBZI_HOST=%s\nALLOW_LIVE_WRITES=0\n' "$domain" "$http_port" "$https_port" "$public_https_port" "$authority" "$webzi" > "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>{const a=JSON.parse(x);process.stdout.write(["PASSWORD_HASH="+a.hash,"SESSION_KEY="+a.session,"STORE_KEY="+a.store].join("\n"))})' >> "$base/.env"
  printf '\n' >> "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>process.stdout.write(JSON.parse(x).p+"\n"))' > "$base/owner-password"
  unset values
  created=1
  ok "اطلاعات ورود و کلیدهای رمزگذاری به‌صورت محلی ساخته شدند."
else
  ok "تنظیمات نصب قبلی حفظ می‌شوند."
fi
heading "۴ | ساخت و راه‌اندازی سرویس"
release="$base/releases/$expected"
if [[ ! -d "$release" ]]; then
  tmp="$(mktemp -d "$base/releases/.new.XXXXXX")"
  tar -xzf "$archive" -C "$tmp"
  mv "$tmp" "$release"
fi
[[ -e "$release/.env" ]] || ln -s "$base/.env" "$release/.env"
cd "$release"
docker compose --project-name hammojud --env-file "$base/.env" up -d --build
docker compose --project-name hammojud --env-file "$base/.env" ps
ok "فرمان راه‌اندازی Docker Compose با موفقیت پایان یافت."
origin="$(sed -n 's/^APP_ORIGIN=//p' "$base/.env")"
heading "۵ | بررسی HTTPS"
https_ok=0
if command -v curl >/dev/null; then
  printf 'در انتظار پاسخ صفحه ورود و گواهی HTTPS...\n'
  for attempt in $(seq 1 30); do
    if curl -fsS --max-time 5 "$origin/login" >/dev/null 2>&1; then
      https_ok=1
      ok "صفحه ورود با HTTPS پاسخ داد."
      break
    fi
    if (( attempt % 5 == 0 )); then printf 'بررسی %s از ۳۰...\n' "$attempt"; fi
    sleep 4
  done
else
  warn "curl موجود نیست و HTTPS بررسی نشد."
fi
if (( ! https_ok )); then
  warn "HTTPS هنوز تأیید نشده است. DNS، پورت‌های عمومی و گواهی Caddy را بررسی کنید."
  printf 'گزارش پراکسی: sudo docker compose --project-name hammojud --env-file %q -f %q logs proxy\n' "$base/.env" "$release/compose.yaml"
fi
heading "اطلاعات نهایی هم‌موجود"
printf 'آدرس ورود          %s/login\n' "$origin"
printf 'مسیر تنظیمات        %s/.env\n' "$base"
if [[ "$created" == 1 ]]; then
  if ( : >/dev/tty ) 2>/dev/null; then
    printf '%sرمز اولیه مالک     ' "$C_OK" >/dev/tty
    cat "$base/owner-password" >/dev/tty
    printf '%s' "$C_END" >/dev/tty
  else
    warn "رمز برای جلوگیری از ثبت در لاگ نمایش داده نشد."
  fi
  printf 'فایل رمز اولیه      %s/owner-password (فقط root)\n' "$base"
  warn "رمز را محرمانه نگه دارید. پس از تغییر رمز، فایل فقط رمز اولیه را دارد."
else
  printf 'رمز ورود           رمز قبلی حفظ شد.\n'
fi
printf 'حذف با حفظ داده    sudo bash %q\n' "$release/scripts/uninstall.sh"
printf 'حذف کامل          sudo bash %q --purge\n' "$release/scripts/uninstall.sh"
printf 'وضعیت HTTPS        %s\n' "$([[ "$https_ok" == 1 ]] && echo 'تأیید شد' || echo 'در انتظار تأیید')"
printf '%s\n' '----------------------------------------'
