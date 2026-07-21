#!/usr/bin/env bash
#
# Read-only preflight for OPNsense golden-template clones.
#

VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
STORAGE="${STORAGE-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
KVM="${KVM-}"
GUEST_STARTUP="${GUEST_STARTUP-}"
GUEST_NICS_JSON="${GUEST_NICS_JSON-}"
MACHINE_TYPE="${MACHINE_TYPE-}"
TEMPLATE_NAME="${TEMPLATE_NAME-}"
GUEST_EXISTS="${GUEST_EXISTS-}"
GUEST_CONFIG="${GUEST_CONFIG-}"
TEMPLATE_EXISTS="${TEMPLATE_EXISTS-}"
TEMPLATE_CONFIG="${TEMPLATE_CONFIG-}"
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

validate_inputs() {
	validate_common_guest_inputs || return 1
	if [[ ! "${TEMPLATE_ID}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_inputs:: template ID must be a base-10 integer" >&2
		return 1
	fi
	if [[ "${VMID}" == "${TEMPLATE_ID}" ]]; then
		echo "validate_inputs:: guest and template IDs must differ" >&2
		return 1
	fi
	if [[ "${KVM}" != "0" && "${KVM}" != "1" ]]; then
		echo "validate_inputs:: KVM must be 0 or 1" >&2
		return 1
	fi
	local nic_count
	nic_count="$(jq -er 'length' <<<"${GUEST_NICS_JSON}")" || return 1
	if [[ "${nic_count}" -lt 2 ]]; then
		echo "validate_inputs:: at least two nics are required" >&2
		return 1
	fi

	return 0
}

require_preflight_commands() {
	local command
	for command in jq qm; do
		if ! command -v "${command}" >/dev/null 2>&1; then
			echo "require_preflight_commands:: missing ${command}" >&2
			return 1
		fi
	done

	return 0
}

preflight_template() {
	if [[ "${TEMPLATE_EXISTS}" != "true" ]]; then
		echo "preflight_template:: OPNsense golden template ${TEMPLATE_ID} is required" >&2
		echo "preflight_template:: bake a template named ${TEMPLATE_NAME} with qemu-guest-agent" >&2
		return 1
	fi
	assert_managed_template "${TEMPLATE_CONFIG}" "${TEMPLATE_NAME}" preflight_template || return 1
	if ! config_agent_enabled "${TEMPLATE_CONFIG}"; then
		echo "preflight_template:: golden template must enable the qemu guest agent" >&2
		return 1
	fi

	return 0
}

opnsense_nic_matches() {
	local desired="$1"
	local current="$2"
	local desired_model="${desired%%,*}"
	local desired_bridge=""
	local desired_fields=()
	IFS=, read -r -a desired_fields <<<"${desired}"
	local field
	for field in "${desired_fields[@]}"; do
		case "${field}" in
		bridge=*) desired_bridge="${field#bridge=}" ;;
		esac
	done

	local current_device="${current%%,*}"
	local current_model="${current_device%%=*}"
	local current_bridge=""
	local current_fields=()
	IFS=, read -r -a current_fields <<<"${current}"
	for field in "${current_fields[@]}"; do
		case "${field}" in
		bridge=*) current_bridge="${field#bridge=}" ;;
		esac
	done

	[[ "${current_model}" == "${desired_model}" &&
		"${current_bridge}" == "${desired_bridge}" ]]

	return $?
}

guest_config_matches() {
	[[ "$(config_value "${GUEST_CONFIG}" memory)" == "${MEMORY_MB}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cores)" == "${CORES}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" kvm)" == "${KVM}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" onboot)" == "1" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" startup)" == "${GUEST_STARTUP}" ]] || return 1

	config_agent_enabled "${GUEST_CONFIG}" || return 1

	local nic_count
	nic_count="$(jq -er 'length' <<<"${GUEST_NICS_JSON}")" || return 1
	local index=0
	local desired
	local current
	while [[ "${index}" -lt "${nic_count}" ]]; do
		desired="$(format_opnsense_nic "${GUEST_NICS_JSON}" "${index}")" || return 1
		current="$(config_value "${GUEST_CONFIG}" "net${index}")" || return 1
		opnsense_nic_matches "${desired}" "${current}" || return 1
		index=$((index + 1))
	done
	local key
	local _value
	while IFS=: read -r key _value; do
		if [[ "${key}" =~ ^net([0-9]+)$ &&
			"${BASH_REMATCH[1]}" -ge "${nic_count}" ]]; then
			return 1
		fi
	done <<<"${GUEST_CONFIG}"

	return 0
}

preflight_guest() {
	if [[ "${GUEST_EXISTS}" != "true" ]]; then
		return 0
	fi
	assert_managed_guest "${GUEST_CONFIG}" "${NAME}" name preflight_guest || return 1
	if ! guest_config_matches; then
		echo "preflight_guest:: managed guest configuration drift detected" >&2
		return 1
	fi

	return 0
}

preflight_all() {
	preflight_load_guest qm "${VMID}" || return 1
	preflight_load_template "${TEMPLATE_ID}" || return 1
	preflight_guest || return 1
	preflight_template || return 1

	return 0
}
