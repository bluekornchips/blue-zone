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
	"${LXC_STATE_ROOT}/${VMID}/"*)
		;;
	*)
		echo "validate_inputs:: state path must be under ${LXC_STATE_ROOT}/${VMID}" >&2
		return 1
		;;
	esac

	return 0
}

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

validate_state_path_resolution() {
	local resolved
	resolved="$(realpath -m -- "${LXC_STATE_PATH}")" || return 1
	if [[ "${resolved}" != "${LXC_STATE_PATH}" ]]; then
		echo "validate_state_path_resolution:: state path must not use symlinks or lexical aliases" >&2
		return 1
	fi

	return 0
}

desired_net() {
	printf 'name=eth0,bridge=%s,ip=%s,gw=%s' "${LXC_BRIDGE}" "${STATIC_IP}" "${GATEWAY}"

	return 0
}

desired_mp0() {
	printf '%s,mp=%s' "${LXC_STATE_PATH}" "${MOUNT_TARGET}"

	return 0
}

guest_config_matches() {
	[[ "$(config_value "${GUEST_CONFIG}" hostname)" == "${NAME}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" memory)" == "${MEMORY_MB}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cores)" == "${CORES}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" unprivileged)" == "1" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" onboot)" == "1" ]] || return 1
	local net0
	net0="$(config_value "${GUEST_CONFIG}" net0)"
	[[ "${net0}" == "$(desired_net)" || "${net0}" == "$(desired_net),"* ]] || return 1
	local mp0
	mp0="$(config_value "${GUEST_CONFIG}" mp0)"
	[[ "${mp0}" == "$(desired_mp0)" || "${mp0}" == "$(desired_mp0),"* ]] || return 1

	return 0
}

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

preflight_all() {
	preflight_load_guest pct "${VMID}" || return 1
	preflight_guest || return 1
	lxc_profile_call preflight || return 1

	return 0
}
