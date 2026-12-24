#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: %s [--access-mode local|lan-http|proxy-https|lan-https] [--configure-vscode|--skip-vscode]\n' "${0##*/}"
}

requested_mode=""
vscode_choice=ask
while (($#)); do
  case "$1" in
    --access-mode)
      (($# >= 2)) || die "--access-mode requires a value."
      requested_mode="$2"
      shift 2
      ;;
    --configure-vscode)
      vscode_choice=yes
      shift
      ;;
    --skip-vscode)
      vscode_choice=no
      shift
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
done

command -v docker >/dev/null 2>&1 || die "Docker is required."
command -v openssl >/dev/null 2>&1 || die "OpenSSL is required to generate the API key."
command -v curl >/dev/null 2>&1 || die "curl is required to verify the API."
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 is required."

if [[ ! -f .env ]]; then
  umask 077
  printf 'OLLAMA_MODELS=qwen3.6\n' > .env
fi

get_env() {
  sed -n "s/^$1=//p" .env | tail -n 1
}

set_env() {
  local name="$1" value="$2" tmp_file found=false line
  tmp_file="$(mktemp "${ROOT_DIR}/.env.tmp.XXXXXX")"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$name="* ]]; then
      printf '%s=%s\n' "$name" "$value" >> "$tmp_file"
      found=true
    else
      printf '%s\n' "$line" >> "$tmp_file"
    fi
  done < .env
  if [[ "$found" == false ]]; then
    printf '%s=%s\n' "$name" "$value" >> "$tmp_file"
  fi
  chmod 600 "$tmp_file"
  mv "$tmp_file" .env
}

if ! grep -q '^HERMES_API_SERVER_KEY=' .env; then
  printf 'HERMES_API_SERVER_KEY=%s\n' "$(openssl rand -hex 32)" >> .env
  printf 'Generated a private API key in .env.\n'
fi
api_key="$(get_env HERMES_API_SERVER_KEY)"
[[ -n "$api_key" ]] || die "Set a non-empty HERMES_API_SERVER_KEY in .env."

if ! grep -q '^OLLAMA_MODELS=' .env; then
  printf '\nOLLAMA_MODELS=qwen3.6\n' >> .env
fi

current_mode="$(get_env HERMES_ACCESS_MODE)"
current_mode="${current_mode:-local}"
if [[ -n "$requested_mode" ]]; then
  access_mode="$requested_mode"
elif [[ -t 0 ]]; then
  printf 'Choose how VS Code clients can reach Hermes:\n'
  printf '  1) Local only (default)\n'
  printf '  2) Trusted LAN over HTTP (unencrypted)\n'
  printf '  3) HTTPS through an existing trusted reverse proxy\n'
  printf '  4) LAN HTTPS with a local CA (clients must trust the CA)\n'
  case "$current_mode" in
    lan-http) default_choice=2 ;;
    proxy-https) default_choice=3 ;;
    lan-https) default_choice=4 ;;
    *) default_choice=1 ;;
  esac
  read -r -p "Select 1-4 [$default_choice]: " choice
  choice="${choice:-$default_choice}"
  case "$choice" in
    1) access_mode=local ;;
    2) access_mode=lan-http ;;
    3) access_mode=proxy-https ;;
    4) access_mode=lan-https ;;
    *) die "Select one of 1, 2, 3, or 4." ;;
  esac
else
  access_mode="$current_mode"
fi

case "$access_mode" in
  local|lan-http|proxy-https|lan-https) ;;
  *) die "Unknown access mode: $access_mode." ;;
esac

choose_lan_address() {
  local existing address ips
  existing="$(get_env HERMES_BIND_ADDRESS)"
  if [[ -t 0 ]]; then
    if command -v ip >/dev/null 2>&1; then
      ips="$(ip -o -4 addr show scope global | awk '{split($4, a, "/"); print a[1]}' | sort -u)"
      if [[ -n "$ips" ]]; then
        printf 'Host IPv4 addresses:\n%s\n' "$ips" >&2
      fi
    fi
    read -r -p "LAN IPv4 address to bind to${existing:+ [$existing]}: " address
    address="${address:-$existing}"
  else
    address="$existing"
  fi
  [[ -n "$address" ]] || die "Set HERMES_BIND_ADDRESS in .env to a LAN IPv4 address."
  [[ "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Use a LAN IPv4 address, not a hostname."
  [[ "$address" != 0.0.0.0 && "$address" != 127.* ]] || die "Bind to a specific LAN address, not 0.0.0.0 or loopback."
  printf '%s' "$address"
}

api_bind_address=127.0.0.1
bind_address=""
tls_host=""
public_url=""
case "$access_mode" in
  lan-http)
    bind_address="$(choose_lan_address)"
    api_bind_address="$bind_address"
    if [[ -t 0 ]]; then
      printf 'WARNING: LAN HTTP sends requests and the API key without encryption.\n'
      read -r -p 'Continue only if this LAN is trusted [y/N]: ' confirm
      [[ "$confirm" == [yY] ]] || die "LAN HTTP setup cancelled."
    fi
    ;;
  proxy-https)
    public_url="$(get_env HERMES_PUBLIC_URL)"
    if [[ -t 0 ]]; then
      read -r -p "HTTPS URL provided by your existing reverse proxy${public_url:+ [$public_url]}: " input_url
      public_url="${input_url:-$public_url}"
    fi
    [[ "$public_url" == https://* ]] || die "Set HERMES_PUBLIC_URL to your HTTPS reverse-proxy URL."
    ;;
  lan-https)
    bind_address="$(choose_lan_address)"
    tls_host="$bind_address"
    ;;
esac

set_env HERMES_ACCESS_MODE "$access_mode"
set_env HERMES_API_BIND_ADDRESS "$api_bind_address"
set_env HERMES_BIND_ADDRESS "$bind_address"
set_env HERMES_TLS_HOST "$tls_host"
set_env HERMES_PUBLIC_URL "$public_url"
chmod 600 .env

compose_files=(-f docker-compose.yml)
gpu_id="$(get_env OLLAMA_GPU_ID)"
if [[ -n "$gpu_id" ]]; then
  compose_files+=(-f docker-compose.gpu.yml)
  printf 'Using NVIDIA GPU %s.\n' "$gpu_id"
fi
if [[ "$access_mode" == lan-https ]]; then
  compose_files+=(-f docker-compose.lan-https.yml)
fi

compose() {
  docker compose "${compose_files[@]}" "$@"
}

model_list="$(get_env OLLAMA_MODELS)"
[[ -n "$model_list" ]] || die "Set at least one model in OLLAMA_MODELS in .env."
model_list="${model_list//,/ }"
read -r -a models <<< "$model_list"
[[ ${#models[@]} -gt 0 ]] || die "Set at least one model in OLLAMA_MODELS in .env."

printf 'Pulling container images and starting Ollama + Hermes...\n'
compose pull
compose up -d --remove-orphans

ollama_ready=false
for attempt in {1..60}; do
  if compose exec -T ollama ollama list >/dev/null 2>&1; then
    ollama_ready=true
    break
  fi
  sleep 2
done
[[ "$ollama_ready" == true ]] || die "Ollama did not become ready; inspect with: docker compose logs ollama"

for model in "${models[@]}"; do
  printf 'Pulling Ollama model %s...\n' "$model"
  compose exec -T ollama ollama pull "$model"
done

printf 'Configuring Hermes to use Ollama model %s...\n' "${models[0]}"
compose exec -T hermes hermes config set model.provider custom
compose exec -T hermes hermes config set model.default "${models[0]}"
compose exec -T hermes hermes config set model.base_url http://ollama:11434/v1

api_base_url="http://${api_bind_address}:8642"
api_ready=false
for attempt in {1..60}; do
  if curl --silent --show-error --fail \
    -H "Authorization: Bearer $api_key" \
    "${api_base_url}/v1/models" >/dev/null 2>&1; then
    api_ready=true
    break
  fi
  sleep 2
done
[[ "$api_ready" == true ]] || die "Hermes API did not become ready; inspect with: docker compose logs hermes"

case "$access_mode" in
  local)
    public_url="http://localhost:8642"
    ;;
  lan-http)
    public_url="http://${bind_address}:8642"
    ;;
  proxy-https)
    ;;
  lan-https)
    public_url="https://${tls_host}:8443"
    tls_ready=false
    for attempt in {1..60}; do
      if curl --silent --show-error --fail --insecure \
        -H "Authorization: Bearer $api_key" \
        "${public_url}/v1/models" >/dev/null 2>&1; then
        tls_ready=true
        break
      fi
      sleep 2
    done
    [[ "$tls_ready" == true ]] || die "LAN HTTPS did not become ready; inspect with: docker compose logs caddy"
    compose exec -T caddy cat /data/caddy/pki/authorities/local/root.crt > hermes-lan-root.crt
    chmod 644 hermes-lan-root.crt
    printf 'Exported the public local CA certificate to hermes-lan-root.crt.\n'
    ;;
esac

printf '\nSetup complete. VS Code Copilot BYOK endpoint: %s/v1/chat/completions\n' "$public_url"
printf 'Use the API key stored in .env. To find the model ID, request %s/v1/models.\n' "$public_url"
if [[ "$access_mode" == lan-http ]]; then
  printf 'Restrict inbound TCP port 8642 in your firewall to trusted LAN clients; this endpoint is unencrypted.\n'
elif [[ "$access_mode" == proxy-https ]]; then
  printf 'Configure the existing reverse proxy to forward HTTPS requests to http://127.0.0.1:8642.\n'
elif [[ "$access_mode" == lan-https ]]; then
  printf 'Install hermes-lan-root.crt as a trusted root CA on every VS Code client before connecting.\n'
  printf 'Restrict inbound TCP port 8443 in your firewall to trusted LAN clients.\n'
fi

vscode_cli=""
if command -v code >/dev/null 2>&1; then
  vscode_cli="$(command -v code)"
elif command -v code-insiders >/dev/null 2>&1; then
  vscode_cli="$(command -v code-insiders)"
elif command -v codium >/dev/null 2>&1; then
  vscode_cli="$(command -v codium)"
fi

if [[ "$vscode_choice" == ask && -n "$vscode_cli" && -t 0 ]]; then
  read -r -p 'Add the Hermes models to the VS Code default profile? [Y/n]: ' add_vscode
  [[ "$add_vscode" == [nN] ]] && vscode_choice=no || vscode_choice=yes
elif [[ "$vscode_choice" == ask ]]; then
  vscode_choice=no
fi

if [[ "$vscode_choice" == yes ]]; then
  [[ -n "$vscode_cli" ]] || die "VS Code CLI was not found; install it or rerun without --configure-vscode."
  command -v python3 >/dev/null 2>&1 || die "python3 is required to update VS Code's model configuration."

  if [[ -n "${VSCODE_USER_DIR:-}" ]]; then
    vscode_user_dir="$VSCODE_USER_DIR"
  else
    config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
    case "${vscode_cli##*/}" in
      code-insiders)
        vscode_user_dir="$config_home/Code - Insiders/User"
        ;;
      codium)
        vscode_user_dir="$config_home/VSCodium/User"
        ;;
      *)
        vscode_user_dir="$config_home/Code/User"
        for candidate in \
          "$HOME/.var/app/com.visualstudio.code/config/Code/User" \
          "$HOME/snap/code/current/.config/Code/User"; do
          if [[ -d "$candidate" && ! -d "$vscode_user_dir" ]]; then
            vscode_user_dir="$candidate"
          fi
        done
        ;;
    esac
  fi

  [[ "$vscode_user_dir" == /* ]] || die "VSCODE_USER_DIR must be an absolute path."
  vscode_config="$vscode_user_dir/chatLanguageModels.json"
  printf 'Registering Hermes models in %s...\n' "$vscode_config"
  curl --silent --show-error --fail \
    -H "Authorization: Bearer $api_key" \
    "${api_base_url}/v1/models" |
    python3 "$ROOT_DIR/configure-vscode.py" \
      --config "$vscode_config" \
      --endpoint "${public_url}/v1/chat/completions"
  printf 'When VS Code requests the Hermes API key, enter the value from .env.\n'
fi

if [[ "$vscode_choice" == yes ]]; then
  printf 'Select Hermes (Ollama) in the VS Code model picker.\n'
else
  printf 'In VS Code, run Chat: Manage Language Models > Add Models > Custom Endpoint.\n'
fi
