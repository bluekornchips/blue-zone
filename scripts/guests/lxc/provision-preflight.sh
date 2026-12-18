#!/usr/bin/env bash
#
# Read-only preflight for managed unprivileged LXC provision.
#

VMID="${VMID-}"
NAME="${NAME-}"
STORAGE="${STORAGE-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
STATIC_IP="${STATIC_IP-}"
GATEWAY="${GATEWAY-}"
PUBKEY_BASE64="${PUBKEY_BASE64-}"
LXC_PROFILE="${LXC_PROFILE-}"
LXC_BRIDGE="${LXC_BRIDGE-}"
LXC_OSTEMPLATE="${LXC_OSTEMPLATE-}"
LXC_STATE_PATH="${LXC_STATE_PATH-}"
LXC_ROOTFS_GB="${LXC_ROOTFS_GB-}"
LXC_STATE_ROOT="${LXC_STATE_ROOT-}"
GUEST_EXISTS="${GUEST_EXISTS-}"
GUEST_CONFIG="${GUEST_CONFIG-}"
MOUNT_TARGET="${MOUNT_TARGET-}"
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

# Call one LXC profile hook by name.
#
# Inputs:
# - $1: hook suffix such as set_mount_target, preflight, attach_devices, bootstrap
#
# Returns:
# - Status from the profile hook
lxc_profile_call() {
	local hook="$1"
	local fn="${LXC_PROFILE}_${hook}"

	if ! declare -F "${fn}" >/dev/null 2>&1; then
		echo "lxc_profile_call:: missing ${fn}" >&2
		return 1
	fi
	"${fn}"

	return $?
}

# Checks the LXC provisioning inputs before any change is made.
#
# Returns:
# - 0 when every input is valid
# - 1 otherwise
validate_inputs() {
	validate_common_guest_inputs || return 1
	if [[ -z "${PUBKEY_BASE64}" ]]; then
		echo "validate_inputs:: PUBKEY_BASE64 is required" >&2
		return 1
	fi
	if [[ ! "${LXC_ROOTFS_GB}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_inputs:: rootfs_gb must be a positive integer" >&2
		return 1
	fi
	if [[ -z "${STATIC_IP}" || -z "${GATEWAY}" ]]; then
		echo "validate_inputs:: STATIC_IP and GATEWAY are required" >&2
		return 1
	fi
	lxc_profile_call set_mount_target || return 1
	if [[ -z "${LXC_BRIDGE}" || -z "${LXC_STATE_PATH}" || -z "${LXC_OSTEMPLATE}" ]]; then
		echo "validate_inputs:: bridge, state path, and ostemplate are required" >&2
		return 1
	fi
	case "${LXC_STATE_PATH}/" in
	"${LXC_STATE_ROOT}/${VMID}/"*) ;;
	*)
		echo "validate_inputs:: state path must be under ${LXC_STATE_ROOT}/${VMID}" >&2
		return 1
		;;
	esac

	return 0
}

# Checks that the commands needed for LXC provisioning are installed.
#
# Returns:
# - 0 when every command is present
# - 1 when a command is missing
require_commands() {
	local command
	for command in pct jq mkdir chmod chown realpath; do
		if ! command -v "${command}" >/dev/null 2>&1; then
			echo "require_commands:: missing ${command}" >&2
			return 1
		fi
	done

	return 0
}

# Checks that the LXC state path resolves to itself without symlinks or lexical aliases.
#
# Returns:
# - 0 when the path resolves to itself
# - 1 otherwise
validate_state_path_resolution() {
	local resolved
	resolved="$(realpath -m -- "${LXC_STATE_PATH}")" || return 1
	if [[ "${resolved}" != "${LXC_STATE_PATH}" ]]; then
		echo "validate_state_path_resolution:: state path must not use symlinks or lexical aliases" >&2
		return 1
	fi

	return 0
}

# Prints the net0 value for the guest bridge, address, and gateway.
#
# Outputs:
# - net0 value on stdout
#
# Returns:
# - 0 always
desired_net() {
	printf 'name=eth0,bridge=%s,ip=%s,gw=%s' "${LXC_BRIDGE}" "${STATIC_IP}" "${GATEWAY}"

	return 0
}

# Prints the mp0 value that mounts the LXC state path into the guest.
#
# Outputs:
# - mp0 value on stdout
#
# Returns:
# - 0 always
desired_mp0() {
	printf '%s,mp=%s' "${LXC_STATE_PATH}" "${MOUNT_TARGET}"

	return 0
}

# Prints the Proxmox features string for the active LXC profile.
#
# Outputs:
# - Feature list on stdout, defaulting to nesting=0
#
# Returns:
# - 0 on success
# - Nonzero when a profile features hook fails
desired_features() {
	local fn="${LXC_PROFILE}_features"
	if declare -F "${fn}" >/dev/null 2>&1; then
		"${fn}"
		return $?
	fi

	printf 'nesting=0'

	return 0
}

# Normalizes a comma-separated feature list into sorted lines.
#
# Inputs:
# - $1: comma-separated Proxmox features string
#
# Outputs:
# - Sorted feature tokens on stdout, one per line
#
# Returns:
# - 0 when sorted
# - Nonzero on sort failure
_normalize_features() {
	local raw="$1"
	local tokens=()

	IFS=, read -ra tokens <<<"${raw}"
	printf '%s\n' "${tokens[@]}" | LC_ALL=C sort

	return $?
}

# Checks that the existing CT features match the profile's desired features.
#
# Returns:
# - 0 when the feature sets match
# - 1 on drift or empty features
features_match() {
	local actual
	actual="$(config_value "${GUEST_CONFIG}" features)"
	local desired
	desired="$(desired_features)" || return 1
	[[ -n "${actual}" && -n "${desired}" ]] || return 1

	local actual_norm
	actual_norm="$(_normalize_features "${actual}")" || return 1
	local desired_norm
	desired_norm="$(_normalize_features "${desired}")" || return 1
	[[ "${actual_norm}" == "${desired_norm}" ]]

	return $?
}

# Checks that the existing CT config matches the desired settings.
#
# Returns:
# - 0 when every desired setting matches
# - 1 when a setting differs or cannot be read
guest_config_matches() {
	[[ "$(config_value "${GUEST_CONFIG}" hostname)" == "${NAME}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" memory)" == "${MEMORY_MB}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cores)" == "${CORES}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" unprivileged)" == "1" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" onboot)" == "1" ]] || return 1
	features_match || return 1
	local net0
	net0="$(config_value "${GUEST_CONFIG}" net0)"
	# Proxmox reorders net0 keys and injects hwaddr/type after create.
	[[ "${net0}" == *"bridge=${LXC_BRIDGE}"* ]] || return 1
	[[ "${net0}" == *"ip=${STATIC_IP}"* ]] || return 1
	[[ "${net0}" == *"gw=${GATEWAY}"* ]] || return 1
	local mp0
	mp0="$(config_value "${GUEST_CONFIG}" mp0)"
	[[ "${mp0}" == "$(desired_mp0)" || "${mp0}" == "$(desired_mp0),"* ]] || return 1

	return 0
}

# Checks that an existing CT is managed and unprivileged before provisioning.
#
# Returns:
# - 0 when the CT is absent or acceptable
# - 1 otherwise
preflight_guest() {
	if [[ "${GUEST_EXISTS}" != "true" ]]; then
		return 0
	fi
	assert_managed_guest "${GUEST_CONFIG}" "${NAME}" hostname preflight_guest || return 1
	if [[ "${GUEST_CONFIG}" == lxc.idmap:* || "${GUEST_CONFIG}" == *$'\nlxc.idmap:'* ]]; then
		echo "preflight_guest:: custom lxc.idmap is not supported" >&2
		return 1
	fi
	if [[ "$(config_value "${GUEST_CONFIG}" unprivileged)" != "1" ]]; then
		echo "preflight_guest:: existing CT must be unprivileged" >&2
		return 1
	fi
	if ! guest_config_matches; then
		echo "preflight_guest:: managed CT configuration drift detected" >&2
		return 1
	fi

	return 0
}

# Runs every LXC preflight check in order.
#
# Returns:
# - 0 when every check passes
# - 1 when a check fails
preflight_all() {
	preflight_load_guest pct "${VMID}" || return 1
	preflight_guest || return 1
	lxc_profile_call preflight || return 1

	return 0
}
