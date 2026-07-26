#!/usr/bin/env bash
#
# Workstation-side LXC guest hooks for guest.sh.
#

# Parse and validate LXC-only guest config.
guest_lxc_parse_config() {
	local config="$1"

	GUEST_CONFIG_LXC_PROFILE="$(jq -er '(.profile // "") | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_BRIDGE="$(jq -er '(.bridge // "") | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_OSTEMPLATE="$(jq -er --arg d "${DEFAULT_LXC_OSTEMPLATE}" \
		'(.ostemplate // $d) | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_STATE_PATH="$(jq -er '(.state_path // "") | select(type == "string")' "${config}")" || return 1
	validate_lxc_profile "${GUEST_CONFIG_LXC_PROFILE}" || return 1

	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_LXC_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_LXC_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_LXC_ROOTFS_GB}"
	case "${GUEST_CONFIG_LXC_PROFILE}" in
	lmstudio)
		GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_LMSTUDIO_MEMORY_MB}"
		GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_LMSTUDIO_CORES}"
		GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_LMSTUDIO_ROOTFS_GB}"
		;;
	tailscale)
		GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_TAILSCALE_LXC_MEMORY_MB}"
		GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_TAILSCALE_LXC_CORES}"
		GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_TAILSCALE_LXC_ROOTFS_GB}"
		;;
	esac
	GUEST_CONFIG_LXC_ROOTFS_GB="$(jq -er --argjson d "${GUEST_CONFIG_LXC_ROOTFS_GB}" \
		'(.rootfs_gb // $d) | select(type == "number" and floor == .)' "${config}")" || return 1
	validate_positive_int "rootfs_gb" "${GUEST_CONFIG_LXC_ROOTFS_GB}" 4 1024 || return 1
	validate_ostemplate "${GUEST_CONFIG_LXC_OSTEMPLATE}" || return 1
	validate_bridge_name "${GUEST_CONFIG_LXC_BRIDGE}" || return 1
	if [[ -z "${GUEST_CONFIG_STATIC_IP}" || -z "${GUEST_CONFIG_GATEWAY}" ]]; then
		echo "load_guest_config:: lxc requires ip and gateway" >&2
		return 1
	fi
	if [[ -z "${GUEST_CONFIG_LXC_STATE_PATH}" ]]; then
		GUEST_CONFIG_LXC_STATE_PATH="${DEFAULT_LXC_STATE_ROOT}/${GUEST_CONFIG_VMID}/${GUEST_CONFIG_LXC_PROFILE}"
	fi
	validate_lxc_state_path "${GUEST_CONFIG_VMID}" "${GUEST_CONFIG_LXC_STATE_PATH}" || return 1
	GUEST_CONFIG_TEMPLATE=0

	GUEST_CONFIG_SERVICES=""
	GUEST_CONFIG_LAN_CIDR=""
	GUEST_CONFIG_FRIGATE_VMID=""

	if [[ "${GUEST_CONFIG_LXC_PROFILE}" == "tailscale" ]]; then
		guest_lxc_parse_tailscale_services "${config}" || return 1
	fi

	return 0
}

# Parse the tailscale profile's services object into GUEST_CONFIG_SERVICES,
# GUEST_CONFIG_LAN_CIDR, and GUEST_CONFIG_FRIGATE_VMID.
#
# services is an object, not an array: `exit` is a boolean gate, defaulting to
# false, and every other supported key names its target as an integer VMID.
#
# Inputs:
# - $1: path to config.json
#
# Reads environment:
# - GUEST_CONFIG_STATIC_IP
#
# Side Effects:
# - Sets GUEST_CONFIG_SERVICES, GUEST_CONFIG_LAN_CIDR, GUEST_CONFIG_FRIGATE_VMID
#
# Returns:
# - 0 when services is well-formed
# - 1 when services has the wrong shape, an unsupported key, or a bad value
guest_lxc_parse_tailscale_services() {
	local config="$1"
	local services_type

	services_type="$(jq -er '(.services // {}) | type' "${config}")" || return 1
	if [[ "${services_type}" != "object" ]]; then
		echo "load_guest_config:: services must be an object" >&2
		return 1
	fi

	local unknown_keys
	unknown_keys="$(jq -er '(.services // {}) | (keys - ["exit", "frigate"]) | join(",")' "${config}")" || return 1
	if [[ -n "${unknown_keys}" ]]; then
		echo "load_guest_config:: unsupported service key '${unknown_keys}'" >&2
		return 1
	fi

	local exit_enabled
	exit_enabled="$(jq -er '
		(.services.exit // false)
		| if type == "boolean" then tostring
		  else error("services.exit must be true or false")
		  end
	' "${config}")" || return 1

	local frigate_present
	frigate_present="$(jq -er '(.services // {}) | has("frigate") | tostring' "${config}")" || return 1

	local entries=()
	if [[ "${exit_enabled}" == "true" ]]; then
		entries+=("exit")
		GUEST_CONFIG_LAN_CIDR="$(ipv4_network_cidr "${GUEST_CONFIG_STATIC_IP}")" || return 1
	fi
	if [[ "${frigate_present}" == "true" ]]; then
		GUEST_CONFIG_FRIGATE_VMID="$(jq -er '
			.services.frigate
			| if type == "number" and floor == . then (floor | tostring)
			  else error("services.frigate must be an integer VMID")
			  end
		' "${config}")" || return 1
		validate_vmid "${GUEST_CONFIG_FRIGATE_VMID}" || return 1
		entries+=("frigate:${GUEST_CONFIG_FRIGATE_VMID}")
	fi
	GUEST_CONFIG_SERVICES="$(
		IFS=,
		echo "${entries[*]:-}"
	)"

	return 0
}

guest_lxc_dry_run_notes() {
	echo "run_guest:: dry-run; profile ${LXC_PROFILE}, bridge ${LXC_BRIDGE}"
	echo "run_guest:: dry-run; persistent state ${LXC_STATE_PATH}"
	echo "run_guest:: dry-run; ostemplate ${LXC_OSTEMPLATE}, rootfs ${LXC_ROOTFS_GB}G"

	return 0
}

# Append LXC-only KEY=VAL entries to GUEST_PROVISION_ENV.
# Profile secrets come from <profile>_provision_env in the profile module.
guest_lxc_provision_env() {
	local pubkey_b64
	local profile_lib
	local fn

	pubkey_b64="$(guest_ssh_pubkey_base64)" || return 1
	GUEST_PROVISION_ENV+=(
		"PUBKEY_BASE64=${pubkey_b64}"
		"LXC_PROFILE=${LXC_PROFILE:-}"
		"LXC_BRIDGE=${LXC_BRIDGE:-}"
		"LXC_OSTEMPLATE=${LXC_OSTEMPLATE:-}"
		"LXC_STATE_PATH=${LXC_STATE_PATH:-}"
		"LXC_ROOTFS_GB=${LXC_ROOTFS_GB:-}"
	)
	profile_lib="${REPO_ROOT}/scripts/guests/lxc/${LXC_PROFILE}.sh"
	if [[ ! -f "${profile_lib}" ]]; then
		echo "guest_lxc_provision_env:: missing ${profile_lib}" >&2
		return 1
	fi
	# shellcheck disable=SC1090
	source "${profile_lib}" || return 1
	fn="${LXC_PROFILE}_provision_env"
	if ! declare -F "${fn}" >/dev/null 2>&1; then
		echo "guest_lxc_provision_env:: missing ${fn}" >&2
		return 1
	fi
	"${fn}" || return 1

	return 0
}

# Append LXC remote provision modules to GUEST_PROVISION_FILES.
guest_lxc_provision_files() {
	GUEST_PROVISION_FILES+=(
		"${REPO_ROOT}/scripts/guests/lxc/lmstudio.sh"
		"${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision-preflight.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision-guest.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision.sh"
	)

	return 0
}

# Set GUEST_REMOTE_ARGS for the LXC provision entrypoint.
guest_lxc_remote_args() {
	GUEST_REMOTE_ARGS=(
		"${GUEST_VMID}"
		"${GUEST_NAME}"
		"${GUEST_STORAGE}"
	)

	return 0
}

guest_lxc_post_provision() {
	echo "run_guest:: provision finished for LXC SSH alias ${GUEST_NAME}"
	guest_wait_ssh_ready "${GUEST_NAME}" || return 1
	echo "run_guest:: managed LXC guest is ready as SSH alias ${GUEST_NAME}"

	return 0
}

# Change the power state of a managed CT through pct on PVE_HOST.
#
# Inputs:
# - $1: start, stop, or restart
#
# Reads environment:
# - GUEST_VMID, PVE_HOST
#
# Returns:
# - 0 on success or dry-run
# - 1 on an unsupported action or remote failure
guest_lxc_power() {
	local action="$1"
	local verb

	case "${action}" in
	start)
		verb="start"
		;;
	stop)
		verb="stop"
		;;
	restart)
		verb="reboot"
		;;
	*)
		echo "guest_lxc_power:: unsupported action '${action}'" >&2
		return 1
		;;
	esac

	if dry_run_note "guest_lxc_power" \
		"would run pct ${verb} for configured VMID ${GUEST_VMID}"; then
		return 0
	fi
	echo "guest_lxc_power:: pct ${verb} for configured VMID ${GUEST_VMID} on ${PVE_HOST}"
	pve_ssh "pct ${verb} ${GUEST_VMID}" || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "lxc.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
