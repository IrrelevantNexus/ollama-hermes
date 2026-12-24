# Ollama + Hermes for VS Code Copilot

## Set up

Run `./setup.sh`. It generates a private API key in the ignored `.env` file,
prompts for an access mode, pulls the Compose images, starts Ollama and Hermes,
downloads the configured Ollama models, and checks that Hermes's API responds.
It also configures Hermes to use the first entry in `OLLAMA_MODELS` through
Ollama's internal Compose URL (`http://ollama:11434/v1`). This is the model
Hermes uses to answer Copilot requests; `HERMES_API_SERVER_KEY` only
authenticates VS Code to the Hermes API and is not an Ollama/provider setting.
If the VS Code CLI is installed, setup asks whether to add the models to the
default VS Code profile. It uses a secret-input reference; the API key itself is
not written to VS Code's model configuration. You can pass `--configure-vscode`
or `--skip-vscode` to control this noninteractively.

You can re-run setup to change the access mode. For noninteractive setup, pass
one of:

The generated `.env` starts with `OLLAMA_MODELS=qwen3.6`. Add any other Ollama
model tags Hermes should use as a space- or comma-separated list on that line;
rerun `./setup.sh` to download them.

```sh
./setup.sh --access-mode local
./setup.sh --access-mode lan-http
./setup.sh --access-mode proxy-https
./setup.sh --access-mode lan-https
```

For noninteractive `lan-http` or `lan-https`, set `HERMES_BIND_ADDRESS` in
`.env` to a host LAN IPv4 address first. For `proxy-https`, set
`HERMES_PUBLIC_URL` to the URL provided by your reverse proxy.
If VS Code uses a non-default profile or install location, set
`VSCODE_USER_DIR` to that profile's user-data directory before setup.

### Access modes

- **Local only** keeps the API on `127.0.0.1`.
- **Trusted LAN over HTTP** binds the API to a selected host LAN IPv4 address
  on port `8642`. HTTP does not encrypt prompts or the API key. Use only on a
  trusted LAN and restrict inbound port `8642` to trusted clients in the host
  firewall. Docker-published ports may bypass some host firewall defaults, so
  verify the restriction from another device.
- **HTTPS through an existing reverse proxy** keeps Hermes bound to
  `127.0.0.1:8642`. Enter the HTTPS URL your proxy provides and configure that
  proxy to forward requests to `http://127.0.0.1:8642`. The proxy must forward
  the `Authorization` header and support streaming responses.
- **LAN HTTPS with a local CA** starts Caddy on port `8443` and binds it to a
  selected LAN address. Setup writes `hermes-lan-root.crt`; install that public
  certificate as a trusted root on each VS Code client. The private CA key
  remains in Caddy's Docker volume. Restrict inbound port `8443` to trusted
  clients and use the printed HTTPS URL in VS Code.

## Use an NVIDIA GPU

Docker must have the NVIDIA Container Toolkit installed. Run `nvidia-smi -L` to
see the GPU indexes, then set `OLLAMA_GPU_ID=0` or `OLLAMA_GPU_ID=1` in `.env`
to select one card. You can also use a GPU UUID. Setup and start automatically
apply the NVIDIA Compose override when this value is set; leave it unset to use
CPU-only mode.

## Start and update

- `./start.sh` starts the existing stack.
- `./start.sh --update` pulls the latest image versions, then starts the stack.

## Connect VS Code Copilot

If setup registered the models in VS Code, select **Hermes (Ollama)** in the
Chat model picker. VS Code asks for the API key the first time you use it.

To configure the endpoint manually:

1. Make sure the endpoint printed by `./setup.sh` is reachable from the VS Code
   machine. For LAN HTTPS, install `hermes-lan-root.crt` as a trusted root
   certificate on that machine first.
2. In VS Code, open the Command Palette with **Ctrl+Shift+P** (macOS:
   **Cmd+Shift+P**), run **Chat: Manage Language Models**, and select **Add
   Models > Custom Endpoint**. Alternatively, open the Chat model picker and
   select its gear icon.
3. Enter a provider/group name such as **Hermes**, and provide the API key from
   `.env` when prompted. Select **Chat Completions**.
4. Configure the endpoint URL as the printed setup URL followed by
   `/v1/chat/completions` (for example,
   `http://localhost:8642/v1/chat/completions` for local access).
5. Set the model ID to one returned by:

   ```sh
   curl -sS -H 'Authorization: Bearer <key>' http://localhost:8642/v1/models
   ```

   For LAN or proxy modes, replace `http://localhost:8642` with the base URL
   printed by setup. Choose an ID from the response's `data` list. Enable tool
   calling if the selected Ollama model supports it, then save the model
   configuration and select it from the Chat model picker.

Do not store the API key directly in `chatLanguageModels.json`; enter it when
VS Code prompts so it can keep the credential in secret storage. Do not expose
the API or proxy to untrusted networks.

### Troubleshooting provider errors

The key in `.env` (`HERMES_API_SERVER_KEY`) only lets VS Code authenticate to
Hermes. It is not a model-provider key and does not configure Ollama. Setup
configures Hermes's main model to use the first model in `OLLAMA_MODELS` at
`http://ollama:11434/v1`. If an existing installation reports that Hermes is
not connected to an AI provider, rerun `./setup.sh` so it downloads the model
and writes that provider configuration. If VS Code reports an invalid API key,
use the current `HERMES_API_SERVER_KEY` value from `.env` via **Update API Key**.

## Kiro IDE

Kiro's documented model configuration currently exposes its built-in model
catalog, not arbitrary OpenAI-compatible endpoints. Setup therefore does not
add Hermes to Kiro's native model picker. A third-party VS Code-compatible
extension that supports custom OpenAI endpoints may be usable inside Kiro, but
that is separate from Kiro's built-in agent and is not configured here. See
[Kiro's model documentation](https://kiro.dev/docs/models/).
