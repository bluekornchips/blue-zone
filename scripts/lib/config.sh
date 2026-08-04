#!/usr/bin/env bash
#
# Workstation paths and guest configuration loading.
# Private config tree: ~/.config/blue-zone/{proxmox,guests,ssh,backups}
#

source "${BASH_SOURCE%/*}/../../config/defaults.sh"
source "${BASH_SOURCE%/*}/validate.sh"
# shellcheck disable=SC1091
source "${BASH_SOURCE%/*}/../guests/debian.sh"
# shellcheck disable=SC1091
source "${BASH_SOURCE%/*}/../guests/lxc.sh"
# shellcheck disable=SC1091
source "${BASH_SOURCE%/*}/../guests/opnsense.sh"

# Resolve the workstation blue-zone home directory.
#
# Layout:
#   <home>/ssh/                      optional operator keys
#   <home>/backups/<epoch>/          completed backup runs
#   <home>/proxmox/                  node harden, Tailscale, notifications
#   <home>/guests/<vmid>/config.json
#   <home>/guests/<vmid>/backup-paths.json
#   <home>/guests/<vmid>/<profile>/secrets.env
#   <home>/guests/<vmid>/opnsense/   API secrets and config.xml.age
#
# Override with BLUE_ZONE_HOME.
blue_zone_home() {
	local home

	if [[ -n "${BLUE_ZONE_HOME:-}" ]]; then
		home="${BLUE_ZONE_HOME}"
	elif [[ -n "${HOME:-}" ]]; then
		home="${HOME}/.config/blue-zone"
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
	printf '%s/config.json' "${dir}"

	return 0
}

# Read the LAN IPv4 address from another guest's config.json.
#
# Inputs:
# - $1: VMID of the guest whose .ip to read
#
# Returns:
# - 0 and prints the address without a CIDR suffix
# - 1 when the config is missing or .ip is not a string
guest_lan_ip() {
	local vmid="$1"
	local config

	config="$(guest_config_path "${vmid}")" || return 1
	if [[ ! -f "${config}" ]]; then
		echo "guest_lan_ip:: missing ${config}" >&2
		return 1
	fi
	jq -er '.ip | select(type == "string") | split("/")[0]' "${config}"

	return $?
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

# Parse fields shared by QM guest types.
guest_qm_parse_config() {
	local config="$1"

	GUEST_CONFIG_TEMPLATE="$(jq -er --argjson d "${DEFAULT_TEMPLATE}" \
		'(.template // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	GUEST_CONFIG_DATA_DISK="$(jq -er '(.data_disk // "") | select(type == "string")' "${config}")" || return 1
	validate_positive_int "template" "${GUEST_CONFIG_TEMPLATE}" 100 "${VMID_MAX}" || return 1
	validate_data_disk_path "${GUEST_CONFIG_DATA_DISK}" || return 1
	if [[ "${GUEST_CONFIG_VMID}" == "${GUEST_CONFIG_TEMPLATE}" ]]; then
		echo "load_guest_config:: guest VMID ${GUEST_CONFIG_VMID} cannot equal template ${GUEST_CONFIG_TEMPLATE}" >&2
		return 1
	fi

	return 0
}

# Dispatch config parsing to the selected guest type.
guest_config_type_call() {
	local fn="guest_${GUEST_TYPE}_parse_config"

	if ! declare -F "${fn}" >/dev/null; then
		echo "load_guest_config:: unsupported type '${GUEST_TYPE}'" >&2
		return 1
	fi
	"${fn}" "$@"

	return $?
}

# Load one guest configuration from guests/<vmid>/config.json.
#
# Inputs:
# - $1: VMID
#
# Side Effects:
# - Exports GUEST_* / MEMORY_MB / CORES and type-specific globals
# - Loads secrets.env and optional profile secrets.env
#
# Returns:
# - 0 when config is valid
# - 1 on missing or invalid config
load_guest_config() {
	local vmid="$1"
	local config
	config="$(guest_config_path "${vmid}")" || return 1

	validate_vmid "${vmid}" || return 1
	if [[ ! -f "${config}" ]]; then
		echo "load_guest_config:: missing ${config}" >&2
		echo "load_guest_config:: copy examples/guests/<profile>/config.json to that path and fill it in" >&2
		return 1
	fi

	local guest_type
	guest_type="$(jq -er '.type | select(type == "string")' "${config}")" || return 1
	local pve_host
	pve_host="$(jq -er '.pve_host | select(type == "string")' "${config}")" || return 1
	local name
	name="$(jq -er '.name | select(type == "string")' "${config}")" || return 1
	local storage
	storage="$(jq -er --arg d "${DEFAULT_STORAGE}" \
		'(.storage // $d) | select(type == "string")' "${config}")" || return 1
	local static_ip
	static_ip="$(jq -er '(.ip // "") | select(type == "string")' "${config}")" || return 1
	local gateway
	gateway="$(jq -er '(.gateway // "") | select(type == "string")' "${config}")" || return 1

	if [[ -z "${guest_type}" || -z "${pve_host}" || -z "${name}" ]]; then
		echo "load_guest_config:: type, pve_host, and name are required in ${config}" >&2
		return 1
	fi
	validate_provisioner_type "${guest_type}" || return 1
	validate_storage_name "${storage}" || return 1

	if [[ (-n "${static_ip}" && -z "${gateway}") || (-z "${static_ip}" && -n "${gateway}") ]]; then
		echo "load_guest_config:: ip and gateway must be set together in ${config}" >&2
		return 1
	fi
	if [[ -n "${static_ip}" ]]; then
		validate_cidr "${static_ip}" || return 1
		validate_ipv4 "${gateway}" || return 1
	fi

	ensure_ssh_key || return 1
	require_ssh_config_host "${pve_host}" || return 1
	if [[ -n "${static_ip}" ]]; then
		ensure_guest_ssh_host "${name}" "${static_ip%%/*}" || return 1
	fi
	require_ssh_config_host "${name}" || return 1

	GUEST_TYPE="${guest_type}"
	GUEST_CONFIG_VMID="${vmid}"
	GUEST_CONFIG_STATIC_IP="${static_ip}"
	GUEST_CONFIG_GATEWAY="${gateway}"
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_CORES}"
	GUEST_CONFIG_TEMPLATE="${DEFAULT_TEMPLATE}"
	GUEST_CONFIG_DATA_DISK=""
	GUEST_CONFIG_STARTUP=""
	GUEST_CONFIG_NICS_JSON="[]"
	GUEST_CONFIG_LXC_PROFILE=""
	GUEST_CONFIG_LXC_BRIDGE=""
	GUEST_CONFIG_LXC_OSTEMPLATE=""
	GUEST_CONFIG_LXC_STATE_PATH=""
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_LXC_ROOTFS_GB}"
	GUEST_CONFIG_SERVICES=""
	GUEST_CONFIG_LAN_CIDR=""
	GUEST_CONFIG_FRIGATE_VMID=""
	guest_config_type_call "${config}" || return 1

	local memory_mb
	memory_mb="$(jq -er --argjson d "${GUEST_CONFIG_MEMORY_DEFAULT}" \
		'(.memory_mb // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	local cores
	cores="$(jq -er --argjson d "${GUEST_CONFIG_CORES_DEFAULT}" \
		'(.cores // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	validate_positive_int "memory_mb" "${memory_mb}" 512 1048576 || return 1
	validate_positive_int "cores" "${cores}" 1 512 || return 1

	if [[ "${guest_type}" == "lxc" && -n "${GUEST_CONFIG_LXC_PROFILE}" ]]; then
		load_secrets_env "$(guest_dir "${vmid}")/${GUEST_CONFIG_LXC_PROFILE}/secrets.env" || return 1
	fi

	PVE_HOST="${pve_host}"
	GUEST_NAME="${name}"
	case "${guest_type}" in
	debian | lxc)
		GUEST_USER="${DEFAULT_GUEST_USER}"
		;;
	opnsense)
		GUEST_USER=""
		;;
	esac
	GUEST_VMID="${vmid}"
	GUEST_STORAGE="${storage}"
	GUEST_TEMPLATE="${GUEST_CONFIG_TEMPLATE}"
	MEMORY_MB="${memory_mb}"
	CORES="${cores}"
	DATA_DISK="${GUEST_CONFIG_DATA_DISK}"
	STATIC_IP="${static_ip}"
	GATEWAY="${gateway}"
	GUEST_STARTUP="${GUEST_CONFIG_STARTUP}"
	GUEST_NICS_JSON="${GUEST_CONFIG_NICS_JSON}"
	export GUEST_TYPE PVE_HOST GUEST_NAME GUEST_USER GUEST_VMID GUEST_STORAGE
	export GUEST_TEMPLATE MEMORY_MB CORES DATA_DISK STATIC_IP GATEWAY
	export GUEST_STARTUP GUEST_NICS_JSON

	if [[ "${guest_type}" == "lxc" ]]; then
		LXC_PROFILE="${GUEST_CONFIG_LXC_PROFILE}"
		LXC_BRIDGE="${GUEST_CONFIG_LXC_BRIDGE}"
		LXC_OSTEMPLATE="${GUEST_CONFIG_LXC_OSTEMPLATE}"
		LXC_STATE_PATH="${GUEST_CONFIG_LXC_STATE_PATH}"
		LXC_ROOTFS_GB="${GUEST_CONFIG_LXC_ROOTFS_GB}"
		SERVICES="${GUEST_CONFIG_SERVICES}"
		LAN_CIDR="${GUEST_CONFIG_LAN_CIDR}"
		FRIGATE_VMID="${GUEST_CONFIG_FRIGATE_VMID}"
		export LXC_PROFILE LXC_BRIDGE LXC_OSTEMPLATE LXC_STATE_PATH LXC_ROOTFS_GB
		export SERVICES LAN_CIDR FRIGATE_VMID
	fi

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
