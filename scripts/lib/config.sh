#!/usr/bin/env bash
#
# Workstation paths and guest configuration loading.
# Private config tree: ~/.config/blue-zone/{ssh,keys,shodan,hosts/<alias>/{proxmox,guests,backups}}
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
#   <home>/ssh/                                    lab key, derived config, known_hosts
#   <home>/keys/                                   shared age key
#   <home>/shodan/secrets.env                      Shodan audit credentials
#   <home>/hosts/<pve_alias>/proxmox/              node harden, Tailscale, notifications
#   <home>/hosts/<pve_alias>/backups/<epoch>/      completed backup runs
#   <home>/hosts/<pve_alias>/guests/<vmid>/config.json
#   <home>/hosts/<pve_alias>/guests/<vmid>/backup-paths.json
#   <home>/hosts/<pve_alias>/guests/<vmid>/<profile>/secrets.env
#   <home>/hosts/<pve_alias>/guests/<vmid>/opnsense/
#
# Override with BLUE_ZONE_HOME.
#
# Outputs:
# - Blue Zone home directory on stdout
#
# Returns:
# - 0 when the path is valid and printed
# - 1 when HOME and BLUE_ZONE_HOME are unset or the path is invalid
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

# Directory for one Proxmox node under the workstation tree.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
#
# Outputs:
# - Host directory on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when the alias is invalid or the blue-zone home cannot be resolved
host_dir() {
	local pve_host="$1"

	validate_ssh_alias "${pve_host}" || return 1
	local home
	home="$(blue_zone_home)" || return 1
	printf '%s/hosts/%s' "${home}" "${pve_host}"

	return 0
}

# Directory for one guest under a Proxmox host tree.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
# - $2: VMID
#
# Outputs:
# - Guest directory on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when the host or VMID is invalid
guest_dir() {
	local pve_host="$1"
	local vmid="$2"

	validate_vmid "${vmid}" || return 1
	local dir
	dir="$(host_dir "${pve_host}")" || return 1
	printf '%s/guests/%s' "${dir}" "${vmid}"

	return 0
}

# Prints OpenSSH Host aliases that have a hosts/<alias>/ directory, one per line.
#
# Outputs:
# - Alias lines on stdout, or nothing when the hosts tree is missing or empty
#
# Returns:
# - 0 when the home resolves
# - 1 when the blue-zone home cannot be resolved
list_host_aliases() {
	local home
	home="$(blue_zone_home)" || return 1
	local hosts_dir="${home}/hosts"
	if [[ ! -d "${hosts_dir}" ]]; then
		return 0
	fi

	local dir
	local aliases=()
	for dir in "${hosts_dir}"/*/; do
		[[ -d "${dir}" ]] || continue
		local alias="${dir%/}"
		alias="${alias##*/}"
		validate_ssh_alias "${alias}" || continue
		aliases+=("${alias}")
	done
	if [[ "${#aliases[@]}" -eq 0 ]]; then
		return 0
	fi

	local sorted
	sorted="$(printf '%s\n' "${aliases[@]}" | sort)" || return 1
	printf '%s\n' "${sorted}"

	return 0
}

# Prints VMIDs that have a hosts/<alias>/guests/<vmid>/config.json, one per line.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
#
# Outputs:
# - VMID lines on stdout, or nothing when the guests tree is missing or empty
#
# Returns:
# - 0 when the home resolves
# - 1 when the host alias or blue-zone home cannot be resolved
list_guest_config_vmids() {
	local pve_host="$1"
	local root
	root="$(host_dir "${pve_host}")" || return 1
	local guests_dir="${root}/guests"
	if [[ ! -d "${guests_dir}" ]]; then
		return 0
	fi

	local dir
	local vmids=()
	for dir in "${guests_dir}"/*/; do
		[[ -d "${dir}" ]] || continue
		local vmid="${dir%/}"
		vmid="${vmid##*/}"
		[[ -f "${dir}config.json" ]] || continue
		validate_vmid "${vmid}" || continue
		vmids+=("${vmid}")
	done
	if [[ "${#vmids[@]}" -eq 0 ]]; then
		return 0
	fi

	local sorted
	sorted="$(printf '%s\n' "${vmids[@]}" | sort -n)" || return 1
	printf '%s\n' "${sorted}"

	return 0
}

# Prints the config.json path for one guest.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
# - $2: VMID
#
# Outputs:
# - Config path on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when the guest directory cannot be resolved
guest_config_path() {
	local pve_host="$1"
	local vmid="$2"
	local dir
	dir="$(guest_dir "${pve_host}" "${vmid}")" || return 1
	printf '%s/config.json' "${dir}"

	return 0
}

# Read the LAN IPv4 address from another guest's config.json on the same host.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
# - $2: VMID of the guest whose .ip to read
#
# Returns:
# - 0 and prints the address without a CIDR suffix
# - 1 when the config is missing or .ip is not a string
guest_lan_ip() {
	local pve_host="$1"
	local vmid="$2"
	local config
	config="$(guest_config_path "${pve_host}" "${vmid}")" || return 1
	if [[ ! -f "${config}" ]]; then
		echo "guest_lan_ip:: missing ${config}" >&2
		return 1
	fi
	jq -er '.ip | select(type == "string") | split("/")[0]' "${config}"

	return $?
}

# Prints the backup-paths.json path for the current guest.
#
# Outputs:
# - Backup config path on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when PVE_HOST or GUEST_VMID is missing or the guest directory cannot be resolved
backup_config_path() {
	local pve_host="${PVE_HOST:-}"
	local vmid="${GUEST_VMID:-}"
	if [[ -z "${pve_host}" ]]; then
		echo "backup_config_path:: PVE_HOST is required" >&2
		return 1
	fi
	if [[ -z "${vmid}" ]]; then
		echo "backup_config_path:: GUEST_VMID is required" >&2
		return 1
	fi

	local dir
	dir="$(guest_dir "${pve_host}" "${vmid}")" || return 1
	printf '%s/backup-paths.json' "${dir}"

	return 0
}

# Prints the Proxmox state directory for one node under the Blue Zone home.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
#
# Outputs:
# - Proxmox state directory on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when the host alias or Blue Zone home cannot be resolved
proxmox_dir() {
	local pve_host="$1"
	local dir
	dir="$(host_dir "${pve_host}")" || return 1
	printf '%s/proxmox' "${dir}"

	return 0
}

# Prints the default backups directory for one node under the Blue Zone home.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
#
# Outputs:
# - Backups directory on stdout
#
# Returns:
# - 0 when the path is printed
# - 1 when the host alias or Blue Zone home cannot be resolved
default_backups_dir() {
	local pve_host="$1"
	local dir
	dir="$(host_dir "${pve_host}")" || return 1
	printf '%s/backups' "${dir}"

	return 0
}

# Load KEY=VAL secrets from a file and export them without executing the file.
#
# Blank lines and lines starting with # are skipped. Every other line must be
# KEY=VAL with a shell name for KEY. Values are literal, so command
# substitution and backticks stay as text.
#
# Inputs:
# - $1: absolute path to secrets.env
#
# Side Effects:
# - Exports each KEY assigned in the file
#
# Returns:
# - 0 when the file is missing or every line parses
# - 1 when the file is not mode 0600 or a line is malformed
load_secrets_env() {
	local path="$1"

	[[ -f "${path}" ]] || return 0
	if [[ -z "$(find "${path}" -maxdepth 0 -perm 600)" ]]; then
		echo "load_secrets_env:: ${path} must be mode 0600" >&2
		return 1
	fi

	local line
	while IFS= read -r line || [[ -n "${line}" ]]; do
		[[ -z "${line}" || "${line}" == \#* ]] && continue
		if [[ ! "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
			echo "load_secrets_env:: malformed line in ${path}" >&2
			return 1
		fi

		local key="${BASH_REMATCH[1]}"
		local value="${BASH_REMATCH[2]}"
		export "${key}=${value}"
	done <"${path}"

	return 0
}

# Parse fields shared by QM guest types.
#
# Inputs:
# - $1: path to config.json
#
# Side Effects:
# - Sets GUEST_CONFIG_TEMPLATE and GUEST_CONFIG_DATA_DISK
#
# Returns:
# - 0 when template and data_disk are valid
# - 1 otherwise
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
#
# Inputs:
# - $@: arguments forwarded to guest_<type>_parse_config
#
# Reads environment:
# - GUEST_TYPE
#
# Returns:
# - Status from the type parser, or 1 when GUEST_TYPE is unsupported
guest_config_type_call() {
	local fn="guest_${GUEST_TYPE}_parse_config"

	if ! declare -F "${fn}" >/dev/null; then
		echo "load_guest_config:: unsupported type '${GUEST_TYPE}'" >&2
		return 1
	fi
	"${fn}" "$@"

	return $?
}

# Parse the fields every guest type shares and set the GUEST_CONFIG_* defaults
# that the type parser may override.
#
# Inputs:
# - $1: guest config path
# - $2: OpenSSH Host alias for the Proxmox node
# - $3: VMID
#
# Side Effects:
# - Sets GUEST_TYPE and GUEST_CONFIG_* globals
# - Checks the SSH config host entry for the Proxmox node
#
# Returns:
# - 0 when the shared fields are valid
# - 1 on missing or invalid fields
guest_config_read_common() {
	local config="$1"
	local pve_host="$2"
	local vmid="$3"

	local guest_type
	guest_type="$(jq -er '.type | select(type == "string")' "${config}")" || return 1
	local name
	name="$(jq -er '.name | select(type == "string")' "${config}")" || return 1
	local storage
	storage="$(jq -er --arg d "${DEFAULT_STORAGE}" \
		'(.storage // $d) | select(type == "string")' "${config}")" || return 1
	local static_ip
	static_ip="$(jq -er '(.ip // "") | select(type == "string")' "${config}")" || return 1
	local gateway
	gateway="$(jq -er '(.gateway // "") | select(type == "string")' "${config}")" || return 1

	if [[ -z "${guest_type}" || -z "${name}" ]]; then
		echo "load_guest_config:: type and name are required in ${config}" >&2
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

	require_ssh_config_host "${pve_host}" || return 1

	GUEST_TYPE="${guest_type}"
	GUEST_CONFIG_PVE_HOST="${pve_host}"
	GUEST_CONFIG_NAME="${name}"
	GUEST_CONFIG_STORAGE="${storage}"
	GUEST_CONFIG_VMID="${vmid}"
	GUEST_CONFIG_STATIC_IP="${static_ip}"
	GUEST_CONFIG_GATEWAY="${gateway}"
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_CORES}"
	GUEST_CONFIG_TEMPLATE="${DEFAULT_TEMPLATE}"
	GUEST_CONFIG_DATA_DISK=""
	GUEST_CONFIG_PCI_DEVICE=""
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
	GUEST_CONFIG_WEBHOST_PORT=""
	GUEST_CONFIG_WEBHOST_HEALTH_PATH=""
	GUEST_CONFIG_WEBHOST_SOURCE_DIR=""
	GUEST_CONFIG_WEBHOST_DATA_OWNER=""

	return 0
}

# Publish the validated GUEST_CONFIG_* values as the public guest globals.
# Runs after profile secrets load so public exports such as PVE_HOST are
# overwritten from GUEST_CONFIG_*. Profile secrets may still set
# GUEST_CONFIG_* keys before this runs.
#
# Side Effects:
# - Sets and exports PVE_HOST, GUEST_*, DATA_DISK, STATIC_IP, GATEWAY, and
#   LXC_* / SERVICES / LAN_CIDR / FRIGATE_VMID / WEBHOST_* for lxc guests
#
# Returns:
# - 0 always
guest_config_export() {
	PVE_HOST="${GUEST_CONFIG_PVE_HOST}"
	GUEST_NAME="${GUEST_CONFIG_NAME}"
	case "${GUEST_TYPE}" in
	debian | lxc)
		GUEST_USER="${DEFAULT_GUEST_USER}"
		;;
	opnsense)
		GUEST_USER=""
		;;
	esac

	GUEST_VMID="${GUEST_CONFIG_VMID}"
	GUEST_STORAGE="${GUEST_CONFIG_STORAGE}"
	GUEST_TEMPLATE="${GUEST_CONFIG_TEMPLATE}"
	DATA_DISK="${GUEST_CONFIG_DATA_DISK}"
	PCI_DEVICE="${GUEST_CONFIG_PCI_DEVICE}"
	CPU_TYPE="${DEFAULT_CPU_TYPE:-host}"
	STATIC_IP="${GUEST_CONFIG_STATIC_IP}"
	GATEWAY="${GUEST_CONFIG_GATEWAY}"
	GUEST_STARTUP="${GUEST_CONFIG_STARTUP}"
	GUEST_NICS_JSON="${GUEST_CONFIG_NICS_JSON}"
	export GUEST_TYPE PVE_HOST GUEST_NAME GUEST_USER GUEST_VMID GUEST_STORAGE
	export GUEST_TEMPLATE MEMORY_MB CORES DATA_DISK PCI_DEVICE CPU_TYPE STATIC_IP GATEWAY
	export GUEST_STARTUP GUEST_NICS_JSON

	if [[ "${GUEST_TYPE}" == "lxc" ]]; then
		LXC_PROFILE="${GUEST_CONFIG_LXC_PROFILE}"
		LXC_BRIDGE="${GUEST_CONFIG_LXC_BRIDGE}"
		LXC_OSTEMPLATE="${GUEST_CONFIG_LXC_OSTEMPLATE}"
		LXC_STATE_PATH="${GUEST_CONFIG_LXC_STATE_PATH}"
		LXC_ROOTFS_GB="${GUEST_CONFIG_LXC_ROOTFS_GB}"
		SERVICES="${GUEST_CONFIG_SERVICES}"
		LAN_CIDR="${GUEST_CONFIG_LAN_CIDR}"
		FRIGATE_VMID="${GUEST_CONFIG_FRIGATE_VMID}"
		WEBHOST_PORT="${GUEST_CONFIG_WEBHOST_PORT}"
		WEBHOST_HEALTH_PATH="${GUEST_CONFIG_WEBHOST_HEALTH_PATH}"
		WEBHOST_SOURCE_DIR="${GUEST_CONFIG_WEBHOST_SOURCE_DIR}"
		WEBHOST_DATA_OWNER="${GUEST_CONFIG_WEBHOST_DATA_OWNER}"
		export LXC_PROFILE LXC_BRIDGE LXC_OSTEMPLATE LXC_STATE_PATH LXC_ROOTFS_GB
		export SERVICES LAN_CIDR FRIGATE_VMID
		export WEBHOST_PORT WEBHOST_HEALTH_PATH
		export WEBHOST_SOURCE_DIR WEBHOST_DATA_OWNER
	fi

	return 0
}

# Load one guest configuration from hosts/<alias>/guests/<vmid>/config.json.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
# - $2: VMID
#
# Side Effects:
# - Exports GUEST_* / MEMORY_MB / CORES and type-specific globals
# - For lxc guests, loads <profile>/secrets.env when that file exists
#
# Returns:
# - 0 when config is valid
# - 1 on missing or invalid config
load_guest_config() {
	local pve_host="${1:-}"
	local vmid="${2:-}"
	if [[ -z "${pve_host}" || -z "${vmid}" ]]; then
		echo "load_guest_config:: requires a Proxmox SSH Host alias and a VMID" >&2
		return 1
	fi

	validate_ssh_alias "${pve_host}" || return 1
	validate_vmid "${vmid}" || return 1

	local config
	config="$(guest_config_path "${pve_host}" "${vmid}")" || return 1
	if [[ ! -f "${config}" ]]; then
		echo "load_guest_config:: missing ${config}" >&2
		echo "load_guest_config:: copy examples/guests/<profile>/config.json to that path and fill it in" >&2
		return 1
	fi

	guest_config_read_common "${config}" "${pve_host}" "${vmid}" || return 1
	guest_config_type_call "${config}" || return 1

	local memory_mb
	memory_mb="$(jq -er --argjson d "${GUEST_CONFIG_MEMORY_DEFAULT}" \
		'(.memory_mb // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	local cores
	cores="$(jq -er --argjson d "${GUEST_CONFIG_CORES_DEFAULT}" \
		'(.cores // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	validate_positive_int "memory_mb" "${memory_mb}" 512 1048576 || return 1
	validate_positive_int "cores" "${cores}" 1 512 || return 1

	if [[ "${GUEST_TYPE}" == "lxc" && -n "${GUEST_CONFIG_LXC_PROFILE}" ]]; then
		load_secrets_env "$(guest_dir "${pve_host}" "${vmid}")/${GUEST_CONFIG_LXC_PROFILE}/secrets.env" || return 1
	fi

	MEMORY_MB="${memory_mb}"
	CORES="${cores}"
	guest_config_export

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "config.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
