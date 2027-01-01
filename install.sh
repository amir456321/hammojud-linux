#!/usr/bin/env bash
set -euo pipefail
[[ ${EUID} -eq 0 ]] || { echo 'Run with sudo or as root.' >&2; exit 1; }
src="$(cd "$(dirname "$0")" && pwd)"
base="${HAMMOJUD_HOME:-/opt/hammojud}"
archive="$src/hammojud-source.tar.gz"
expected="00750ea985b2f12456907d87f7741c31f7f9e171fe440072c8830e8579ad2431"
[[ "$(sha256sum "$archive" | cut -d ' ' -f 1)" == "$expected" ]] || { echo 'Checksum mismatch'; exit 1; }
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  . /etc/os-release
  case "${ID:-}" in ubuntu|debian) distro="$ID";; *) echo 'Automatic Docker installation supports Ubuntu and Debian only.' >&2; exit 1;; esac
  [[ "$(ps -p 1 -o comm=)" == systemd ]] || { echo 'systemd required'; exit 1; }
  if command -v docker >/dev/null; then
    echo 'Existing Docker installation detected. Install its Compose plugin before continuing; existing packages will not be removed.' >&2
    exit 1
  fi
  for pkg in docker.io docker-doc docker-compose podman-docker containerd runc; do
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
      echo "Existing conflicting package $pkg; review Docker installation manually." >&2; exit 1
    fi
  done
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
umask 077
install -d -m 0700 "$base" "$base/releases"
created=0
if [[ ! -f "$base/.env" ]]; then
  domain="${1:-}"
  if [[ -z "$domain" ]]; then
    [[ -r /dev/tty ]] || { echo 'A terminal is required to enter the domain.' >&2; exit 1; }
    read -r -p 'دامنه عمومی سامانه (بدون https): ' domain </dev/tty
  fi
  [[ "$domain" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { echo 'Invalid domain'; exit 1; }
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
    [[ -r /dev/tty ]] || { echo 'Ports must differ'; exit 1; }
    echo 'پورت‌های HTTP و HTTPS باید متفاوت باشند.' >&2
  done
  public_https_port="$(read_port 'پورت HTTPS در نشانی عمومی (در صورت فوروارد ممکن است ۴۴۳ باشد)' "$https_port")"
  authority="$domain"
  [[ "$public_https_port" == 443 ]] || authority="$domain:$public_https_port"
  docker pull node:22-bookworm-slim
  # All generated values stay on this server.
  values=$(docker run --rm node:22-bookworm-slim node -e 'const c=require("crypto"),p=c.randomBytes(24).toString("base64url"),s=c.randomBytes(16).toString("hex");console.log(JSON.stringify({p,hash:s+":"+c.scryptSync(p,s,64).toString("hex"),session:c.randomBytes(32).toString("hex"),store:c.randomBytes(32).toString("base64")}))')
  webzi=""
  if [[ -r /dev/tty ]]; then
    read -r -p 'Webzi API hostname (blank to configure later): ' webzi </dev/tty || true
  fi
  [[ -z "$webzi" || "$webzi" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { echo 'Invalid Webzi hostname'; exit 1; }
  printf 'DOMAIN=%s\nHTTP_PORT=%s\nHTTPS_PORT=%s\nPUBLIC_HTTPS_PORT=%s\nAPP_ORIGIN=https://%s\nWEBZI_HOST=%s\nALLOW_LIVE_WRITES=0\n' "$domain" "$http_port" "$https_port" "$public_https_port" "$authority" "$webzi" > "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>{const a=JSON.parse(x);process.stdout.write(["PASSWORD_HASH="+a.hash,"SESSION_KEY="+a.session,"STORE_KEY="+a.store].join("\n"))})' >> "$base/.env"
  printf '\n' >> "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>process.stdout.write(JSON.parse(x).p+"\n"))' > "$base/owner-password"
  unset values
  created=1
fi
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
echo "Configuration: $base/.env"
origin="$(sed -n 's/^APP_ORIGIN=//p' "$base/.env")"
printf '\n========== اطلاعات ورود هم‌موجود ==========\n'
printf 'صفحه ورود: %s/login\n' "$origin"
if [[ "$created" == 1 ]]; then
  printf 'رمز اولیه مالک: '
  cat "$base/owner-password"
  echo 'رمز را در محل امن نگه دارید. پس از تغییر رمز، فایل فقط رمز اولیه را دارد.'
else
  echo 'نصب قبلی شناسایی شد؛ رمز فعلی تغییر نکرده است.'
fi
echo '=========================================='
echo "دستور حذف با حفظ داده: sudo bash $release/scripts/uninstall.sh"
echo "حذف کامل داده‌ها: sudo bash $release/scripts/uninstall.sh --purge" 
echo 'Caddy برای SSL به دسترسی عمومی پورت ۸۰ یا ۴۴۳ و DNS صحیح نیاز دارد. در صورت نیاز از پورت‌های عمومی به پورت انتخابی فوروارد کنید.'

origin="$(sed -n 's/^APP_ORIGIN=//p' "$base/.env")"
if command -v curl >/dev/null; then
  for attempt in $(seq 1 30); do
    if curl -fsS --max-time 5 "$origin/login" >/dev/null 2>&1; then
      echo "HTTPS verified: $origin"; exit 0
    fi
    sleep 4
  done
  echo 'HTTPS not yet verified. Check DNS, port forwarding and docker compose logs proxy.'
fi

