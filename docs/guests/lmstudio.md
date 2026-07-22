# LM Studio with shared NVIDIA GPU

Example tree:
[examples/guests/lmstudio](../../examples/guests/lmstudio).

Install the NVIDIA driver on the Proxmox host first so `/dev/nvidia*` and
`nvidia-smi` work. blue-zone does not install host drivers and does not use
VFIO passthrough for this profile.

Set `type` to `lxc` and `profile` to `lmstudio` in `config.json`. Provision
creates an unprivileged CT, binds host state from
`/var/lib/blue-zone/guests/<vmid>/lmstudio` to `/root/.lmstudio`, passes only
discovered `/dev/nvidia*` nodes, installs matching NVIDIA userspace inside the
CT, then installs headless LM Studio llmster under systemd with the llama.cpp
runtime. The API listens on `0.0.0.0:1234` inside the CT so the guest LAN IP
is reachable.

```bash
vmid=102
home="${BLUE_ZONE_HOME:-${HOME}/.blue-zone}"
mkdir -p "${home}/guests/${vmid}"
cp -a examples/guests/lmstudio/. "${home}/guests/${vmid}/"
./scripts/bin/blue-zone.sh guest "${vmid}" --dry-run
./scripts/bin/blue-zone.sh guest "${vmid}"
```

Allowlisted clients reach the CT over the LAN only. Do not publish Funnel or
any public HTTPS front. Gate TCP `1234` on the firewall so only approved LAN
hosts can dial the CT IP. Headless llmster has no server-side API auth from
the CLI yet; the firewall allowlist is the real gate.

```bash
# On the CT: download and load a tool-capable model that fits GPU VRAM.
# Hermes Agent requires at least 64K context. Default llmster loads are often
# 8K; pass an explicit context size when loading.
ssh lmstudio-node
export PATH="/root/.lmstudio/bin:$PATH"
lms get --gguf 'qwen/qwen2.5-coder-14b'
lms load -c 65536
lms ps
logout

# From an allowlisted LAN client
ct_ip=203.0.113.52
curl -fsS "http://${ct_ip}:1234/v1/models"
```

Hermes Agent is the primary coding client. It runs on the laptop or desktop so
tools edit local workspaces. Point it at the CT over LAN with `hermes model`
using provider `lmstudio`, the CT base URL ending in `/v1`, and a model id from
`/v1/models`. Hermes settings live in `~/.hermes/config.yaml` on the client,
not in blue-zone. Set client `context_length` to at least 65536 to match the
loaded server window. If the CT still serves 8K, Hermes overrides alone will
fail on large prompts; reload with `-c 65536` first, then restart Hermes.

Other OpenAI-compatible agents such as Cline, Continue, Aider, or OpenCode
work the same way. Cursor native Plan, Ask, and Agent stay on Cursor cloud
models and are not this endpoint.

Pick a GGUF that fits host GPU memory. Large Moonshot Kimi K2-class GGUFs do
not fit a 16 GiB consumer GPU. Model blobs stay on the host bind mount and are
omitted from default backups. `--force` rebuilds the disposable root and leaves
model state in place. Use `--force` after the API bind change so the systemd
unit rewrites on an existing CT.
