#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

usage() {
  printf 'Usage: %s [--update]\n' "${0##*/}"
  printf '  --update  Pull the latest Compose images before starting the stack.\n'
}

update=false
case "${1:-}" in
  "")
    ;;
  --update)
    update=true
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

command -v docker >/dev/null 2>&1 || {
  printf 'Error: Docker is required.\n' >&2
  exit 1
}
docker compose version >/dev/null 2>&1 || {
  printf 'Error: Docker Compose v2 is required.\n' >&2
  exit 1
}
[[ -f .env ]] || {
  printf 'Error: .env is missing; run ./setup.sh first.\n' >&2
  exit 1
}

get_env() {
  sed -n "s/^$1=//p" .env | tail -n 1
}

compose_files=(-f docker-compose.yml)
gpu_id="$(sed -n 's/^OLLAMA_GPU_ID=//p' .env | tail -n 1)"
if [[ -n "$gpu_id" ]]; then
  compose_files+=(-f docker-compose.gpu.yml)
fi
access_mode="$(get_env HERMES_ACCESS_MODE)"
if [[ "$access_mode" == lan-https ]]; then
  compose_files+=(-f docker-compose.lan-https.yml)
fi

if [[ "$update" == true ]]; then
  docker compose "${compose_files[@]}" pull
fi

docker compose "${compose_files[@]}" up -d --remove-orphans
docker compose "${compose_files[@]}" ps
