#!/usr/bin/env bash
set -euo pipefail
[[ ${EUID} -eq 0 ]] || { echo 'Run with sudo or as root.' >&2; exit 1; }
src="$(cd "$(dirname "$0")" && pwd)"
base="${HAMMOJUD_HOME:-/opt/hammojud}"
archive="$src/hammojud-source.tar.gz"
expected="c7de8a50ff2ac1586067e04611a75dacf533a6d152fbee18ab404c628c87889d"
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
if [[ ! -f "$base/.env" ]]; then
  domain="${1:-}"
  if [[ -z "$domain" ]]; then
    [[ -r /dev/tty ]] || { echo 'A terminal is required to enter the domain.' >&2; exit 1; }
    read -r -p 'دامنه عمومی سامانه (بدون https): ' domain </dev/tty
  fi
  [[ "$domain" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { echo 'Invalid domain'; exit 1; }
  docker pull node:22-bookworm-slim
  # All generated values stay on this server.
  values=$(docker run --rm node:22-bookworm-slim node -e 'const c=require("crypto"),p=c.randomBytes(24).toString("base64url"),s=c.randomBytes(16).toString("hex");console.log(JSON.stringify({p,hash:s+":"+c.scryptSync(p,s,64).toString("hex"),session:c.randomBytes(32).toString("hex"),store:c.randomBytes(32).toString("base64")}))')
  webzi=""
  if [[ -r /dev/tty ]]; then
    read -r -p 'Webzi API hostname (blank to configure later): ' webzi </dev/tty || true
  fi
  [[ -z "$webzi" || "$webzi" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}$ ]] || { echo 'Invalid Webzi hostname'; exit 1; }
  printf 'DOMAIN=%s\nAPP_ORIGIN=https://%s\nWEBZI_HOST=%s\nALLOW_LIVE_WRITES=0\n' "$domain" "$domain" "$webzi" > "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>{const a=JSON.parse(x);process.stdout.write(["PASSWORD_HASH="+a.hash,"SESSION_KEY="+a.session,"STORE_KEY="+a.store].join("\n"))})' >> "$base/.env"
  printf '\n' >> "$base/.env"
  printf '%s' "$values" | docker run --rm -i node:22-bookworm-slim node -e 'let x="";process.stdin.on("data",v=>x+=v);process.stdin.on("end",()=>process.stdout.write(JSON.parse(x).p+"\n"))' > "$base/owner-password"
  unset values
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
echo "Initial owner password: $base/owner-password (root only)"
echo 'Caddy requests and renews HTTPS automatically. DNS must point to this server; ports 80 and 443 must be reachable.'

domain="$(sed -n 's/^DOMAIN=//p' "$base/.env")"
if command -v curl >/dev/null; then
  for attempt in $(seq 1 30); do
    if curl -fsS --max-time 5 "https://$domain/login" >/dev/null 2>&1; then
      echo "HTTPS verified: https://$domain"; exit 0
    fi
    sleep 4
  done
  echo 'HTTPS not yet verified. Check DNS, inbound ports 80/443 and docker compose logs proxy.'
fi
