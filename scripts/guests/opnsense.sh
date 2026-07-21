#!/usr/bin/env bash
#
# Workstation-side OPNsense guest hooks for guest.sh.
#

# Parse and validate OPNsense-only guest config.
guest_opnsense_parse_config() {
	local config="$1"

	guest_qm_parse_config "${config}" || return 1
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_OPNSENSE_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_OPNSENSE_CORES}"
	GUEST_CONFIG_STARTUP="$(jq -er --arg d "${DEFAULT_OPNSENSE_STARTUP}" \
		'(.startup // $d) | select(type == "string")' "${config}")" || return 1
	validate_startup_order "${GUEST_CONFIG_STARTUP}" || return 1
	GUEST_CONFIG_NICS_JSON="$(jq -c '(.nics // []) | select(type == "array")' "${config}")" || return 1
	local nic_count
	nic_count="$(jq -er 'length' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
	if [[ "${nic_count}" -lt 2 ]]; then
		echo "load_guest_config:: opnsense requires at least two nics" >&2
		return 1
	fi

	local index=0
	local bridge
	local model
	while [[ "${index}" -lt "${nic_count}" ]]; do
		bridge="$(jq -er --argjson i "${index}" \
			'.[$i].bridge | select(type == "string")' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		model="$(jq -er --argjson i "${index}" \
			'.[$i].model // "virtio" | select(type == "string")' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		validate_bridge_name "${bridge}" || return 1
		if [[ "${model}" != "virtio" ]]; then
			echo "load_guest_config:: unsupported nic model '${model}'" >&2
			return 1
		fi
		index=$((index + 1))
	done

	return 0
}

guest_opnsense_force_preflight() {
	local encrypted
	encrypted="$(guest_dir "${GUEST_VMID}")/opnsense/config.xml.age" || return 1
	if [[ ! -f "${encrypted}" ]]; then
		echo "guest_opnsense_force_preflight:: --force requires ${encrypted}" >&2
		echo "guest_opnsense_force_preflight:: run backup first so config.xml.age exists" >&2
		return 1
	fi

	return 0
}

guest_opnsense_dry_run_notes() {
	echo "run_guest:: dry-run; would restore encrypted OPNsense config via guest agent"

	return 0
}

# Append OPNsense-only KEY=VAL entries to GUEST_PROVISION_ENV.
guest_opnsense_provision_env() {
	GUEST_PROVISION_ENV+=(
		"KVM=${KVM:-${DEFAULT_KVM}}"
		"MACHINE_TYPE=${MACHINE_TYPE:-${DEFAULT_MACHINE_TYPE}}"
		"GUEST_NICS_JSON=${GUEST_NICS_JSON:-[]}"
		"GUEST_STARTUP=${GUEST_STARTUP:-${DEFAULT_OPNSENSE_STARTUP}}"
	)

	return 0
}

# Append OPNsense remote provision modules to GUEST_PROVISION_FILES.
guest_opnsense_provision_files() {
	GUEST_PROVISION_FILES+=(
		"${REPO_ROOT}/scripts/guests/opnsense/provision-preflight.sh"
		"${REPO_ROOT}/scripts/guests/opnsense/provision-guest.sh"
		"${REPO_ROOT}/scripts/guests/opnsense/provision.sh"
	)

	return 0
}

# Set GUEST_REMOTE_ARGS for the OPNsense provision entrypoint.
guest_opnsense_remote_args() {
	GUEST_REMOTE_ARGS=(
		"${GUEST_VMID}"
		"${GUEST_NAME}"
		"${GUEST_TEMPLATE}"
		"${GUEST_STORAGE}"
	)

	return 0
}

guest_opnsense_post_provision() {
	# shellcheck disable=SC1091
	source "${REPO_ROOT}/scripts/guests/opnsense/restore-config.sh" || return 1
	restore_opnsense_config || return 1
	echo "run_guest:: managed OPNsense guest is ready"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "opnsense.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
