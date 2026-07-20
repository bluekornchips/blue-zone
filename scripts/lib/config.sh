#!/usr/bin/env bash
#
# Workstation paths and guest configuration loading.
# Private config tree: ~/.blue-zone/{proxmox,guests,ssh,backups}
#

source "${BASH_SOURCE%/*}/../../config/default-values.sh"
source "${BASH_SOURCE%/*}/validate.sh"

# Resolve the workstation blue-zone home directory.
#
# Layout:
#   <home>/ssh/                      shared managed guest keys
#   <home>/backups/<epoch>/          completed backup runs
#   <home>/proxmox/                  node harden, Tailscale, notifications
#   <home>/guests/<vmid>/guest.json
#   <home>/guests/<vmid>/backup-paths.json
#
# Override with BLUE_ZONE_HOME.
blue_zone_home() {
	local home

	if [[ -n "${BLUE_ZONE_HOME:-}" ]]; then
		home="${BLUE_ZONE_HOME}"
	elif [[ -n "${HOME:-}" ]]; then
		home="${HOME}/.blue-zone"
	else
		echo "blue_zone_home:: HOME or BLUE_ZONE_HOME is required" >&2
		return 1
	fi

	validate_absolute_path "blue-zone home" "${home}" || return 1
	printf '%s' "${home}"

	return 0
}

# Directory for one guest under the workstation tree.
guest_dir() {
	local vmid="$1"
	local home

	validate_vmid "${vmid}" || return 1
	home="$(blue_zone_home)" || return 1
	printf '%s/guests/%s' "${home}" "${vmid}"

	return 0
}

guest_config_path() {
	local vmid="$1"
	local dir

	dir="$(guest_dir "${vmid}")" || return 1
	printf '%s/guest.json' "${dir}"

	return 0
}

backup_config_path() {
	local dir
	local vmid

	vmid="${GUEST_VMID:-}"
	if [[ -z "${vmid}" ]]; then
		echo "backup_config_path:: GUEST_VMID is required" >&2
		return 1
	fi
	dir="$(guest_dir "${vmid}")" || return 1
	printf '%s/backup-paths.json' "${dir}"

	return 0
}

proxmox_dir() {
	local home

	home="$(blue_zone_home)" || return 1
	printf '%s/proxmox' "${home}"

	return 0
}

default_backups_dir() {
	local home
	home="$(blue_zone_home)" || return 1
	printf '%s/backups' "${home}"

	return 0
}

# Load optional KEY=VAL secrets from a file into the current shell.
#
# Inputs:
# - $1: absolute path to secrets.env
#
# Side Effects:
# - Exports variables defined in the file
#
# Returns:
# - 0 when the file is missing or loads cleanly
# - 1 when the file exists but cannot be sourced
load_secrets_env() {
	local path="$1"

	if [[ ! -f "${path}" ]]; then
		return 0
	fi
	set -a
	# shellcheck disable=SC1090
	source "${path}" || {
		set +a
		echo "load_secrets_env:: failed to load ${path}" >&2
		return 1
	}
	set +a

	return 0
}

# Load one guest configuration from guests/<vmid>/guest.json.
load_guest_config() {
	local vmid="$1"
	local config
	config="$(guest_config_path "${vmid}")" || return 1

	validate_vmid "${vmid}" || return 1
	if [[ ! -f "${config}" ]]; then
		echo "load_guest_config:: missing ${config}" >&2
		echo "load_guest_config:: copy config/example/guests/100/guest.json to that path and fill it in" >&2
		return 1
	fi

	local type
	type="$(jq -er '.type | select(type == "string")' "${config}")" || return 1
	local pve_host
	pve_host="$(jq -er '.pve_host | select(type == "string")' "${config}")" || return 1
	local name
	name="$(jq -er '.name | select(type == "string")' "${config}")" || return 1
	local guest_user
	guest_user="$(jq -er '.guest_user | select(type == "string")' "${config}")" || return 1
	local storage
	storage="$(jq -er --arg d "${DEFAULT_STORAGE}" \
		'(.storage // $d) | select(type == "string")' "${config}")" || return 1
	local template
	template="$(jq -er --argjson d "${DEFAULT_TEMPLATE}" \
		'(.template // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	local memory_mb
	memory_mb="$(jq -er --argjson d "${DEFAULT_MEMORY_MB}" \
		'(.memory_mb // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	local cores
	cores="$(jq -er --argjson d "${DEFAULT_CORES}" \
		'(.cores // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	local data_disk
	data_disk="$(jq -er '(.data_disk // "") | select(type == "string")' "${config}")" || return 1
	local ip
	ip="$(jq -er '(.ip // "") | select(type == "string")' "${config}")" || return 1
	local gateway
	gateway="$(jq -er '(.gateway // "") | select(type == "string")' "${config}")" || return 1

	if [[ -z "${type}" || -z "${pve_host}" || -z "${name}" || -z "${guest_user}" ]]; then
		echo "load_guest_config:: type, pve_host, name, and guest_user are required in ${config}" >&2
		return 1
	fi

	validate_provisioner_type "${type}" || return 1
	require_ssh_config_host "${pve_host}" || return 1
	require_ssh_config_host "${name}" || return 1
	validate_linux_username "${guest_user}" || return 1
	validate_storage_name "${storage}" || return 1
	validate_positive_int "template" "${template}" 100 "${VMID_MAX}" || return 1
	validate_positive_int "memory_mb" "${memory_mb}" 512 1048576 || return 1
	validate_positive_int "cores" "${cores}" 1 512 || return 1
	validate_data_disk_path "${data_disk}" || return 1

	if [[ "${vmid}" == "${template}" ]]; then
		echo "load_guest_config:: guest VMID ${vmid} cannot equal template ${template}" >&2
		return 1
	fi
	if [[ (-n "${ip}" && -z "${gateway}") || (-z "${ip}" && -n "${gateway}") ]]; then
		echo "load_guest_config:: ip and gateway must be set together in ${config}" >&2
		return 1
	fi
	if [[ -n "${ip}" ]]; then
		validate_cidr "${ip}" || return 1
		validate_ipv4 "${gateway}" || return 1
	fi

	GUEST_TYPE="${type}"
	PVE_HOST="${pve_host}"
	GUEST_NAME="${name}"
	GUEST_USER="${guest_user}"
	GUEST_VMID="${vmid}"
	GUEST_STORAGE="${storage}"
	GUEST_TEMPLATE="${template}"
	MEMORY_MB="${memory_mb}"
	CORES="${cores}"
	DATA_DISK="${data_disk}"
	STATIC_IP="${ip}"
	GATEWAY="${gateway}"
	export GUEST_TYPE PVE_HOST GUEST_NAME GUEST_USER GUEST_VMID GUEST_STORAGE
	export GUEST_TEMPLATE MEMORY_MB CORES DATA_DISK STATIC_IP GATEWAY

	return 0
}

require_guest_and_load() {
	local prefix="$1"
	local vmid="${2:-}"

	if [[ -z "${vmid}" ]]; then
		echo "${prefix}:: requires a VMID" >&2
		return 1
	fi
	load_guest_config "${vmid}"

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "config.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
