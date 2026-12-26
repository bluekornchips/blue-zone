#!/usr/bin/env bash
#
# Workstation-side LXC guest hooks for guest.sh.
#

# Source scripts/guests/lxc/<profile>.sh into the current shell.
#
# Inputs:
# - $1: profile name
#
# Reads environment:
# - REPO_ROOT
#
# Returns:
# - 0 when the module loads
# - 1 when the module is missing or source fails
guest_lxc_source_profile() {
	local profile="$1"
	local profile_lib="${REPO_ROOT}/scripts/guests/lxc/${profile}.sh"
	local tailscale_lib="${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"

	if [[ ! -f "${profile_lib}" ]]; then
		echo "guest_lxc_source_profile:: missing ${profile_lib}" >&2
		return 1
	fi

	if [[ "${profile}" == "mullvad" ]]; then
		if [[ ! -f "${tailscale_lib}" ]]; then
			echo "guest_lxc_source_profile:: missing ${tailscale_lib}" >&2
			return 1
		fi

		# shellcheck disable=SC1090
		source "${tailscale_lib}" || return 1
	fi

	# shellcheck disable=SC1090
	source "${profile_lib}" || return 1

	return 0
}

# Parse and validate LXC-only guest config.
#
# Inputs:
# - $1: path to config.json
#
# Side Effects:
# - Sets GUEST_CONFIG_LXC_* and profile-specific GUEST_CONFIG_* globals
#
# Returns:
# - 0 when the LXC config is valid
# - 1 otherwise
guest_lxc_parse_config() {
	local config="$1"

	GUEST_CONFIG_LXC_PROFILE="$(jq -er '(.profile // "") | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_BRIDGE="$(jq -er '(.bridge // "") | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_OSTEMPLATE="$(jq -er --arg d "${DEFAULT_LXC_OSTEMPLATE}" \
		'(.ostemplate // $d) | select(type == "string")' "${config}")" || return 1
	GUEST_CONFIG_LXC_STATE_PATH="$(jq -er '(.state_path // "") | select(type == "string")' "${config}")" || return 1
	validate_lxc_profile "${GUEST_CONFIG_LXC_PROFILE}" || return 1

	guest_lxc_source_profile "${GUEST_CONFIG_LXC_PROFILE}" || return 1
	local fn="${GUEST_CONFIG_LXC_PROFILE}_resource_defaults"
	if ! declare -F "${fn}" >/dev/null 2>&1; then
		echo "load_guest_config:: missing ${fn}" >&2
		return 1
	fi
	"${fn}" || return 1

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
	GUEST_CONFIG_WEBHOST_PORT=""
	GUEST_CONFIG_WEBHOST_HEALTH_PATH=""
	GUEST_CONFIG_WEBHOST_SOURCE_DIR=""
	GUEST_CONFIG_WEBHOST_DATA_OWNER=""

	fn="${GUEST_CONFIG_LXC_PROFILE}_parse_config"
	if declare -F "${fn}" >/dev/null 2>&1; then
		"${fn}" "${config}" || return 1
	fi

	return 0
}

# Prints the dry-run notes for the LXC profile, state path, and template.
#
# Outputs:
# - Dry-run notes on stdout
#
# Returns:
# - 0 always
guest_lxc_dry_run_notes() {
	echo "run_guest:: dry-run; profile ${LXC_PROFILE}, bridge ${LXC_BRIDGE}"
	echo "run_guest:: dry-run; persistent state ${LXC_STATE_PATH}"
	echo "run_guest:: dry-run; ostemplate ${LXC_OSTEMPLATE}, rootfs ${LXC_ROOTFS_GB}G"

	return 0
}

# Append LXC-only KEY=VAL entries to GUEST_PROVISION_ENV.
# Profile secrets come from <profile>_provision_env in the profile module.
#
# Reads environment:
# - LXC_PROFILE, LXC_BRIDGE, LXC_OSTEMPLATE, LXC_STATE_PATH, LXC_ROOTFS_GB
#
# Side Effects:
# - Appends LXC and profile entries to GUEST_PROVISION_ENV and GUEST_PROVISION_SECRETS
#
# Returns:
# - 0 when the profile provision_env hook succeeds
# - 1 otherwise
guest_lxc_provision_env() {
	local pubkey_b64
	pubkey_b64="$(guest_ssh_pubkey_base64)" || return 1
	GUEST_PROVISION_ENV+=(
		"PUBKEY_BASE64=${pubkey_b64}"
		"LXC_PROFILE=${LXC_PROFILE:-}"
		"LXC_BRIDGE=${LXC_BRIDGE:-}"
		"LXC_OSTEMPLATE=${LXC_OSTEMPLATE:-}"
		"LXC_STATE_PATH=${LXC_STATE_PATH:-}"
		"LXC_ROOTFS_GB=${LXC_ROOTFS_GB:-}"
	)
	guest_lxc_source_profile "${LXC_PROFILE}" || return 1
	local fn="${LXC_PROFILE}_provision_env"
	if ! declare -F "${fn}" >/dev/null 2>&1; then
		echo "guest_lxc_provision_env:: missing ${fn}" >&2
		return 1
	fi
	"${fn}" || return 1

	return 0
}

# Append LXC remote provision modules to GUEST_PROVISION_FILES.
# Bundles only the selected profile module plus shared provision scripts.
#
# Reads environment:
# - REPO_ROOT, LXC_PROFILE
#
# Side Effects:
# - Appends LXC remote provision files to GUEST_PROVISION_FILES
#
# Returns:
# - 0 always
guest_lxc_provision_files() {
	if [[ "${LXC_PROFILE}" == "mullvad" ]]; then
		GUEST_PROVISION_FILES+=("${REPO_ROOT}/scripts/guests/lxc/tailscale.sh")
	fi

	GUEST_PROVISION_FILES+=(
		"${REPO_ROOT}/scripts/guests/lxc/${LXC_PROFILE}.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision-preflight.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision-guest.sh"
		"${REPO_ROOT}/scripts/guests/lxc/provision.sh"
	)

	return 0
}

# Set GUEST_REMOTE_ARGS for the LXC provision entrypoint.
#
# Reads environment:
# - GUEST_VMID, GUEST_NAME, GUEST_STORAGE
#
# Side Effects:
# - Sets GUEST_REMOTE_ARGS
#
# Returns:
# - 0 always
guest_lxc_remote_args() {
	GUEST_REMOTE_ARGS=(
		"${GUEST_VMID}"
		"${GUEST_NAME}"
		"${GUEST_STORAGE}"
	)

	return 0
}

# Waits for the LXC guest to accept SSH and prints its ready message.
#
# Returns:
# - 0 when the guest accepts SSH
# - 1 otherwise
guest_lxc_post_provision() {
	echo "run_guest:: provision finished for LXC SSH alias ${GUEST_NAME}"
	guest_wait_ssh_ready "${GUEST_NAME}" || return 1
	if [[ -n "${LXC_PROFILE:-}" ]]; then
		guest_lxc_source_profile "${LXC_PROFILE}" || return 1
		local fn="${LXC_PROFILE}_post_provision"
		if declare -F "${fn}" >/dev/null 2>&1; then
			"${fn}" || return 1
		fi
	fi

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

	echo "guest_lxc_power:: verify managed ownership for VMID ${GUEST_VMID}"
	if ! pve_run_remote_files \
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
		"${REPO_ROOT}/scripts/guests/lxc/power-preflight.sh" \
		-- \
		"${GUEST_VMID}" \
		"${GUEST_NAME}"; then
		echo "guest_lxc_power:: ownership check failed" >&2
		return 1
	fi

	echo "guest_lxc_power:: pct ${verb} for configured VMID ${GUEST_VMID} on ${PVE_HOST}"
	pve_ssh "pct ${verb} ${GUEST_VMID}" || return 1

	return 0
}

# Run the LXC profile health hook on PVE_HOST when the CT is running.
#
# Reads environment:
# - GUEST_VMID, GUEST_NAME, PVE_HOST, LXC_PROFILE, SERVICES
# - MULLVAD_WG_INTERFACE when the profile is mullvad
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH when the profile is webhost
#
# Returns:
# - 0 on success, dry-run, or when the CT is absent or not running
# - 1 when ownership or profile health fails
guest_lxc_health() {
	if dry_run_note "guest_lxc_health" \
		"would run ${LXC_PROFILE}_health for configured VMID ${GUEST_VMID}"; then
		return 0
	fi

	local status_output=""
	local status=0
	status_output="$(pve_ssh "pct status ${GUEST_VMID}" 2>&1)" || status=$?
	if [[ "${status}" -ne 0 ]]; then
		echo "guest_lxc_health:: VMID ${GUEST_VMID} absent; skip"
		return 0
	fi

	local label=""
	local state=""
	read -r label state _ <<<"${status_output}" || true
	if [[ "${label}" != "status:" || "${state}" != "running" ]]; then
		echo "guest_lxc_health:: VMID ${GUEST_VMID} is ${state:-unknown}; skip"
		return 0
	fi

	local files=(
		"${DEFAULT_VALUES_FILES[@]}"
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh"
	)
	if [[ "${LXC_PROFILE}" == "mullvad" ]]; then
		files+=("${REPO_ROOT}/scripts/guests/lxc/tailscale.sh")
	fi

	files+=(
		"${REPO_ROOT}/scripts/guests/lxc/${LXC_PROFILE}.sh"
		"${REPO_ROOT}/scripts/guests/lxc/health.sh"
	)

	local env_args=(
		--env "LXC_PROFILE=${LXC_PROFILE}"
		--env "SERVICES=${SERVICES:-}"
		--env "MULLVAD_WG_INTERFACE=${MULLVAD_WG_INTERFACE:-${DEFAULT_MULLVAD_WG_INTERFACE:-}}"
		--env "WEBHOST_PORT=${WEBHOST_PORT:-}"
		--env "WEBHOST_HEALTH_PATH=${WEBHOST_HEALTH_PATH:-}"
	)

	echo "guest_lxc_health:: ${LXC_PROFILE}_health for VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_run_remote_files \
		"${env_args[@]}" \
		"${files[@]}" \
		-- \
		"${GUEST_VMID}" \
		"${GUEST_NAME}"; then
		echo "guest_lxc_health:: health failed for VMID ${GUEST_VMID}" >&2
		return 1
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "lxc.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
