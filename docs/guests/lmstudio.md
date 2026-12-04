# LM Studio with shared NVIDIA GPU

Example tree:
[examples/guests/lmstudio](../../examples/guests/lmstudio).

Install the NVIDIA driver on the Proxmox host first so `/dev/nvidia*` and
`nvidia-smi` work. blue-zone does not install host drivers and does not use
VFIO passthrough for this profile. Before the first real provision, set
`DEFAULT_NVIDIA_DRIVER_SHA256` in `config/guests/lmstudio.sh` to the SHA-256
digest of a trusted matching host driver `.run` installer. An empty digest
fails NVIDIA userspace bootstrap.

Set `type` to `lxc` and `profile` to `lmstudio` in `config.json`. Provision
creates an unprivileged CT, binds host state from
`/var/lib/blue-zone/guests/<vmid>/lmstudio` to `/root/.lmstudio`, passes only
discovered `/dev/nvidia*` nodes, installs matching NVIDIA userspace inside the
CT, then installs headless LM Studio llmster under systemd with the llama.cpp
runtime. The API listens on the guest static IPv4 at port 1234 inside the CT so the guest LAN IP
is reachable.

```bash
vmid=102
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
mkdir -p "${home}/hosts/pve-node/guests/${vmid}"
cp -a examples/guests/lmstudio/. "${home}/hosts/pve-node/guests/${vmid}/"
./scripts/bin/blue-zone.sh guest pve-node "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest pve-node "${vmid}"
```

Allowlisted clients reach the CT over the LAN only. Do not publish Funnel or
any public HTTPS front. Gate TCP `1234` on the firewall so only approved LAN
hosts can dial the CT IP. Headless llmster has no server-side API auth from
the CLI yet; the firewall allowlist is the real gate.

Pick a GGUF that fits host GPU memory. Model blobs stay on the host bind mount and are
omitted from default backups. `--force` rebuilds the disposable root, reruns
bootstrap, and leaves model state in place.

## Load a tool-capable model

Coder GGUFs often dump tool JSON in `content` instead of native `tool_calls`.
Use an Instruct GGUF that LM Studio can parse into `tool_calls`. Proven path:

```bash
ssh -F "${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}/ssh/config" lmstudio-node
export PATH="/root/.lmstudio/bin:$PATH"
lms get -y --gguf 'https://huggingface.co/lmstudio-community/Qwen2.5-7B-Instruct-GGUF'
lms unload --all
lms load -y -c 65536 --parallel 1 'qwen2.5-7b-instruct'
lms ps
logout
```

Prove tools before wiring clients. A chat completion with a `tools` array must
return `choices[0].message.tool_calls`, not tool JSON inside `content`.

Hermes rejects agent startup below 64K context. Set client
`model.context_length` to `65536` even when `lms ps` still shows `32768`.
Keep prompts short until the CT truly loads 64K.

## Access check

From an allowlisted PC:

```bash
vmid=102
home="${BLUE_ZONE_HOME:-${HOME}/.config/blue-zone}"
ct_ip="$(jq -r '.ip | split("/")[0]' "${home}/hosts/pve-node/guests/${vmid}/config.json")"
curl -fsS "http://${ct_ip}:1234/v1/models"
model_id="$(curl -fsS "http://${ct_ip}:1234/v1/models" | jq -r '.data[] | select(.id | test("embed";"i") | not) | .id' | head -n1)"
curl -fsS "http://${ct_ip}:1234/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d "{\"model\":\"${model_id}\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: pong\"}],\"max_tokens\":8,\"temperature\":0}"
```

Both commands must succeed before you wire an editor. If either fails, fix CT
power, model load, or the firewall allowlist first.

## Hermes on the client PC

Install Hermes from upstream and put `hermes` on `PATH`. Point it at the CT
with provider `lmstudio`, base URL ending in `/v1` using the CT IP from Access
check, and the model id from `/v1/models`. Hermes settings stay in
`~/.hermes/config.yaml` on the client, not in blue-zone.

```bash
hermes model
hermes config set model.context_length 65536
hermes fallback list
hermes acp --check
```

`hermes fallback list` must stay empty for daily local use. Keep hosted API
keys and cloud browser providers out of `~/.hermes/.env`.

Optional local browser tools:

```bash
hermes acp --setup-browser --yes
```

Other OpenAI-compatible agents such as Cline, Aider, or OpenCode can use the
same LAN endpoint.

## VSCodium and ACP Client

1. Install VSCodium.
2. Install ACP Client from Open VSX as `formulahendry.acp-client`.
3. Merge this into User `settings.json`. Use the absolute path to `hermes`.
   GUI-launched VSCodium often lacks `~/.local/bin` on `PATH`:

```json
{
  "acp.agents": {
    "Hermes Agent": {
      "command": "/home/YOU/.local/bin/hermes",
      "args": ["acp"]
    }
  },
  "acp.autoApprovePermissions": "ask"
}
```

Replace `/home/YOU` with your home directory. Find the binary with
`command -v hermes` from a shell that can run Hermes.

4. Open the repo root, open the ACP panel, select Hermes Agent, and connect.

## Smoke in the editor

1. Ask a short question in ACP chat.
2. Ask for a one-line file edit, reject the diff, and confirm the file is unchanged.
3. Accept a second edit and confirm the file matches.
4. Confirm LM Studio on the CT only shows this LAN client.
