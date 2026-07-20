#!/usr/bin/env bash
#
# Proxmox node hardening, recoverability, and guest-agent readiness.
#

# Apply host hardening and recoverability baseline on PVE_HOST.
#
# Reads environment:
# - PVE_HOST
#
# Returns:
# - 0 on success
# - 1 on remote failure
proxmox_harden_apply() {
	echo "proxmox_harden_apply:: harden ${PVE_HOST}"
	if ! pve_run_remote_script "${REPO_ROOT}/scripts/remote/proxmox-harden.sh"; then
		echo "proxmox_harden_apply:: remote harden failed" >&2
		return 1
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "harden.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
