#!/usr/bin/env bash
#
# Proxmox node setup orchestrator.
# Owns ~/.config/blue-zone/hosts/<pve_alias>/proxmox/ on the workstation.
# Harden, Tailscale, and SMTP live under scripts/lib/proxmox/.
#

source "${BASH_SOURCE%/*}/lib/proxmox/common.sh"
source "${BASH_SOURCE%/*}/lib/proxmox/harden.sh"
source "${BASH_SOURCE%/*}/lib/proxmox/tailscale.sh"
source "${BASH_SOURCE%/*}/lib/proxmox/smtp.sh"

# Apply node hardening, Tailscale, and SMTP notifications.
#
# Inputs:
# - remaining args: <pve_host> [-r|--dry-run]
#
# Reads:
# - ~/.config/blue-zone/hosts/<pve_alias>/proxmox/secrets.env
# - ~/.config/blue-zone/hosts/<pve_alias>/proxmox/notifications.json
#
# Returns:
# - 0 on success
# - 1 on validation or remote failure
proxmox_setup() {
	DRY_RUN="false"
	local pve_host=""

	while [[ $# -gt 0 ]]; do
		case "${1}" in
		-h | --help)
			usage
			return 0
			;;
		-r | --dry-run)
			DRY_RUN="true"
			;;
		-*)
			echo "proxmox_setup:: unknown option '${1}'" >&2
			return 1
			;;
		*)
			if [[ -z "${pve_host}" ]]; then
				pve_host="${1}"
			else
				echo "proxmox_setup:: unknown argument '${1}'" >&2
				return 1
			fi
			;;
		esac
		shift
	done

	if [[ -z "${pve_host}" ]]; then
		echo "proxmox_setup:: requires a Proxmox SSH Host alias" >&2
		return 1
	fi
	require_ssh_config_host "${pve_host}" || return 1
	PVE_HOST="${pve_host}"
	export PVE_HOST

	local pve_dir
	pve_dir="$(proxmox_dir "${pve_host}")" || return 1
	local secrets_path="${pve_dir}/secrets.env"
	local notifications_path="${pve_dir}/notifications.json"

	if [[ ! -f "${secrets_path}" ]]; then
		echo "proxmox_setup:: missing ${secrets_path}" >&2
		return 1
	fi
	if [[ ! -f "${notifications_path}" ]]; then
		echo "proxmox_setup:: missing ${notifications_path}" >&2
		return 1
	fi

	load_secrets_env "${secrets_path}" || return 1

	if [[ -z "${TS_AUTHKEY:-}" || "${TS_AUTHKEY}" == "CHANGEME" ]]; then
		echo "proxmox_setup:: set a real TS_AUTHKEY in ${secrets_path}" >&2
		return 1
	fi

	if [[ -z "${SMTP_PASSWORD:-}" || "${SMTP_PASSWORD}" == "CHANGEME" ]]; then
		echo "proxmox_setup:: set a real SMTP_PASSWORD in ${secrets_path}" >&2
		return 1
	fi

	if dry_run_note "proxmox_setup" \
		"would harden, install Tailscale, and apply notifications on ${PVE_HOST}"; then
		return 0
	fi

	proxmox_harden_apply || return 1
	proxmox_tailscale_apply || return 1
	proxmox_smtp_apply "${notifications_path}" || return 1
	echo "proxmox_setup:: done on ${PVE_HOST}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "proxmox.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
