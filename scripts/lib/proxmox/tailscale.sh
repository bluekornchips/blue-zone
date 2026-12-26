#!/usr/bin/env bash
#
# Proxmox node Tailscale install and bring-up.
# Owns TS_* keys from ~/.config/blue-zone/hosts/<pve_alias>/proxmox/secrets.env.
#

# Install Tailscale on PVE_HOST and authenticate with TS_AUTHKEY.
#
# Reads environment:
# - PVE_HOST
# - TS_AUTHKEY
# - TS_EXTRA_ARGS
#
# Returns:
# - 0 on success
# - 1 on validation or remote failure
proxmox_tailscale_apply() {
	if [[ -z "${TS_AUTHKEY:-}" || "${TS_AUTHKEY}" == "CHANGEME" ]]; then
		echo "proxmox_tailscale_apply:: set a real TS_AUTHKEY in proxmox/secrets.env" >&2
		return 1
	fi

	local ts_authkey_q
	ts_authkey_q="$(printf '%q' "${TS_AUTHKEY}")" || return 1
	local ts_extra_args_q
	ts_extra_args_q="$(printf '%q' "${TS_EXTRA_ARGS:-}")" || return 1

	local local_secrets
	local_secrets="$(mktemp "${TMPDIR:-/tmp}/blue-zone-pve-ts.XXXXXX")" || return 1
	chmod 0600 "${local_secrets}" || {
		rm -f "${local_secrets}"
		return 1
	}

	cat >"${local_secrets}" <<EOF
TS_AUTHKEY=${ts_authkey_q}
TS_EXTRA_ARGS=${ts_extra_args_q}
EOF

	local remote_secrets
	remote_secrets="$(pve_upload_secrets "${local_secrets}")" || {
		rm -f "${local_secrets}"
		return 1
	}
	rm -f "${local_secrets}"

	echo "proxmox_tailscale_apply:: install and bring up Tailscale on ${PVE_HOST}"
	if ! pve_run_remote_script \
		"${REPO_ROOT}/scripts/remote/proxmox-tailscale.sh" \
		"${remote_secrets}"; then
		echo "proxmox_tailscale_apply:: remote install failed" >&2
		pve_remove_remote_secrets "${remote_secrets}"
		return 1
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "tailscale.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
