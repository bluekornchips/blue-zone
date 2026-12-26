#!/usr/bin/env bash
#
# Workstation-side OPNsense guest hooks for guest.sh.
#

source "${BASH_SOURCE%/*}/../remote/proxmox-config.sh"

# Parse and validate OPNsense-only guest config.
#
# Inputs:
# - $1: path to config.json
#
# Side Effects:
# - Sets GUEST_CONFIG_TEMPLATE, GUEST_CONFIG_DATA_DISK, GUEST_CONFIG_MEMORY_DEFAULT,
#   GUEST_CONFIG_CORES_DEFAULT, GUEST_CONFIG_STARTUP, and GUEST_CONFIG_NICS_JSON
#
# Returns:
# - 0 when the OPNsense config is valid
# - 1 otherwise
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
	while [[ "${index}" -lt "${nic_count}" ]]; do
		local bridge
		bridge="$(jq -er --argjson i "${index}" \
			'.[$i].bridge | select(type == "string")' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		local model
		model="$(jq -er --argjson i "${index}" \
			'.[$i].model // "virtio" | select(type == "string")' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		validate_bridge_name "${bridge}" || return 1
		if [[ "${model}" != "virtio" ]]; then
			echo "load_guest_config:: unsupported nic model '${model}'" >&2
			return 1
		fi

		local queues
		queues="$(jq -r --argjson i "${index}" \
			'.[$i].queues // empty' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		if [[ -n "${queues}" ]]; then
			validate_positive_int "nics[${index}].queues" "${queues}" 1 64 || return 1
		fi

		local tag
		tag="$(jq -r --argjson i "${index}" \
			'.[$i].tag // empty' <<<"${GUEST_CONFIG_NICS_JSON}")" || return 1
		if [[ -n "${tag}" ]]; then
			validate_positive_int "nics[${index}].tag" "${tag}" 1 4094 || return 1
		fi
		index=$((index + 1))
	done

	return 0
}

# Checks that a forced OPNsense restore has an encrypted config backup to restore from.
#
# Side Effects:
# - Writes the missing file message to stderr
#
# Returns:
# - 0 when config.xml.age exists
# - 1 otherwise
guest_opnsense_force_preflight() {
	local encrypted
	encrypted="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")/opnsense/config.xml.age" || return 1
	if [[ ! -f "${encrypted}" ]]; then
		echo "guest_opnsense_force_preflight:: --force requires ${encrypted}" >&2
		echo "guest_opnsense_force_preflight:: run backup first so config.xml.age exists" >&2
		return 1
	fi

	return 0
}

# Prints the dry-run note for the OPNsense config restore.
#
# Outputs:
# - Dry-run note on stdout
#
# Returns:
# - 0 always
guest_opnsense_dry_run_notes() {
	echo "run_guest:: dry-run; would restore encrypted OPNsense config via guest agent"

	return 0
}

# Append OPNsense-only KEY=VAL entries to GUEST_PROVISION_ENV.
#
# Reads environment:
# - KVM, MACHINE_TYPE, CPU_TYPE, GUEST_NICS_JSON, GUEST_STARTUP
#
# Side Effects:
# - Appends OPNsense entries to GUEST_PROVISION_ENV
#
# Returns:
# - 0 always
guest_opnsense_provision_env() {
	GUEST_PROVISION_ENV+=(
		"KVM=${KVM:-${DEFAULT_KVM}}"
		"MACHINE_TYPE=${MACHINE_TYPE:-${DEFAULT_MACHINE_TYPE}}"
		"CPU_TYPE=${CPU_TYPE:-${DEFAULT_CPU_TYPE:-host}}"
		"GUEST_NICS_JSON=${GUEST_NICS_JSON:-[]}"
		"GUEST_STARTUP=${GUEST_STARTUP:-${DEFAULT_OPNSENSE_STARTUP}}"
	)

	return 0
}

# Append OPNsense remote provision modules to GUEST_PROVISION_FILES.
#
# Reads environment:
# - REPO_ROOT
#
# Side Effects:
# - Appends OPNsense remote provision files to GUEST_PROVISION_FILES
#
# Returns:
# - 0 always
guest_opnsense_provision_files() {
	GUEST_PROVISION_FILES+=(
		"${REPO_ROOT}/scripts/guests/opnsense/provision-preflight.sh"
		"${REPO_ROOT}/scripts/guests/opnsense/provision-guest.sh"
		"${REPO_ROOT}/scripts/guests/opnsense/provision.sh"
	)

	return 0
}

# Set GUEST_REMOTE_ARGS for the OPNsense provision entrypoint.
#
# Reads environment:
# - GUEST_VMID, GUEST_NAME, GUEST_TEMPLATE, GUEST_STORAGE
#
# Side Effects:
# - Sets GUEST_REMOTE_ARGS
#
# Returns:
# - 0 always
guest_opnsense_remote_args() {
	GUEST_REMOTE_ARGS=(
		"${GUEST_VMID}"
		"${GUEST_NAME}"
		"${GUEST_TEMPLATE}"
		"${GUEST_STORAGE}"
	)

	return 0
}

# Restore encrypted config only when this run created the guest.
#
# Reads environment:
# - GUEST_CREATED_THIS_RUN, REPO_ROOT
#
# Side Effects:
# - Decrypts and restores config.xml via the guest agent when created this run
#
# Returns:
# - 0 when restore is skipped or completes
# - 1 on restore failure
guest_opnsense_post_provision() {
	if [[ "${GUEST_CREATED_THIS_RUN:-false}" != "true" ]]; then
		echo "run_guest:: OPNsense guest already present; skip config restore"
		return 0
	fi

	# shellcheck disable=SC1091
	source "${REPO_ROOT}/scripts/guests/opnsense/restore-config.sh" || return 1
	restore_opnsense_config || return 1
	echo "run_guest:: managed OPNsense guest is ready"

	return 0
}

# Check that a managed OPNsense guest is running and answers guest-agent ping.
#
# Reads environment:
# - GUEST_VMID, GUEST_NAME, PVE_HOST
#
# Returns:
# - 0 on success, dry-run, or when the guest is absent or not running
# - 1 when ownership or guest-agent ping fails
guest_opnsense_health() {
	if dry_run_note "guest_opnsense_health" \
		"would ping qemu guest agent for configured VMID ${GUEST_VMID}"; then
		return 0
	fi

	local status_output=""
	local status=0
	status_output="$(pve_ssh "qm status ${GUEST_VMID}" 2>&1)" || status=$?
	if [[ "${status}" -ne 0 ]]; then
		echo "guest_opnsense_health:: VMID ${GUEST_VMID} absent; skip"
		return 0
	fi

	local label=""
	local state=""
	read -r label state _ <<<"${status_output}" || true
	if [[ "${label}" != "status:" || "${state}" != "running" ]]; then
		echo "guest_opnsense_health:: VMID ${GUEST_VMID} is ${state:-unknown}; skip"
		return 0
	fi

	local config_output=""
	config_output="$(pve_ssh "qm config ${GUEST_VMID}" 2>&1)" || {
		echo "guest_opnsense_health:: failed to query VMID ${GUEST_VMID}" >&2
		return 1
	}
	assert_managed_guest "${config_output}" "${GUEST_NAME}" name guest_opnsense_health || return 1

	echo "guest_opnsense_health:: ping qemu guest agent for VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_ssh "qm agent ${GUEST_VMID} ping"; then
		echo "guest_opnsense_health:: guest agent ping failed for VMID ${GUEST_VMID}" >&2
		return 1
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "opnsense.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
