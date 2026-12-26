#!/usr/bin/env bash
#
# Shared Proxmox qm/pct config parsing and ownership checks.
# Bundled ahead of provision and destroy for remote execution.
#

# VM_CONFIG_RESULT is written here and read by bundled callers.
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

# Read one key from a qm/pct config body.
#
# Inputs:
# - $1: full config text
# - $2: key name
#
# Outputs:
# - Value after the first ": " on a matching line, or empty when absent
#
# Returns:
# - Always 0; a missing key is empty, not an error
config_value() {
	local config="$1"
	local key="$2"
	local line
	while IFS= read -r line; do
		[[ "${line}" == *": "* ]] || continue
		local current_key="${line%%: *}"
		if [[ "${current_key}" == "${key}" ]]; then
			printf '%s\n' "${line#*: }"
			return 0
		fi
	done <<<"${config}"

	return 0
}

# Fail closed unless tags include the blue-zone ownership marker.
#
# Inputs:
# - $1: full config text
#
# Returns:
# - 0 when tags contain blue-zone as a comma-separated entry
# - 1 otherwise
config_has_managed_tag() {
	local config="$1"
	local tags
	tags="$(config_value "${config}" tags)" || return 1
	local normalized=";${tags//,/;};"

	[[ "${normalized}" == *";blue-zone;"* ]]

	return $?
}

# True when qemu-guest-agent is enabled in config.
#
# Inputs:
# - $1: full config text
#
# Returns:
# - 0 when agent looks enabled
# - 1 otherwise
config_agent_enabled() {
	local config="$1"
	local agent
	agent="$(config_value "${config}" agent)" || return 1
	case "${agent}" in
	1 | enabled=1 | enabled=1,*)
		return 0
		;;
	*)
		return 1
		;;
	esac
}

# Query qm or pct config and classify missing guest vs hard failure.
#
# Inputs:
# - $1: backend, qm or pct
# - $2: VMID or CTID
#
# Side Effects:
# - Sets VM_CONFIG_RESULT to config text on success, or empty on a clear miss
#
# Returns:
# - 0 when the guest exists
# - 1 when the tool reports the guest is absent
# - 2 on any other query failure; caller must fail closed
read_proxmox_config() {
	local backend="$1"
	local vmid="$2"
	local status=0
	local label="VMID"

	local output
	case "${backend}" in
	qm)
		output="$(qm config "${vmid}" 2>&1)" || status=$?
		label="VMID"
		;;
	pct)
		output="$(pct config "${vmid}" 2>&1)" || status=$?
		label="CTID"
		;;
	*)
		echo "read_proxmox_config:: unsupported backend '${backend}'" >&2
		return 2
		;;
	esac

	if [[ "${status}" -eq 0 ]]; then
		VM_CONFIG_RESULT="${output}"
		: "${VM_CONFIG_RESULT}"
		return 0
	fi
	case "${output}" in
	*"does not exist"* | *"unable to find configuration file"*)
		VM_CONFIG_RESULT=""
		: "${VM_CONFIG_RESULT}"
		return 1
		;;
	*)
		echo "read_proxmox_config:: failed to query ${label} ${vmid}" >&2
		return 2
		;;
	esac
}

# Parse qm or pct status into a single state token.
#
# Inputs:
# - $1: backend, qm or pct
# - $2: VMID or CTID
#
# Outputs:
# - State string such as running or stopped
#
# Returns:
# - 0 when status parses
# - 1 on query or parse failure
proxmox_status_state() {
	local backend="$1"
	local vmid="$2"
	local label=""
	local state=""

	local output
	case "${backend}" in
	qm)
		output="$(qm status "${vmid}")" || return 1
		;;
	pct)
		output="$(pct status "${vmid}")" || return 1
		;;
	*)
		echo "proxmox_status_state:: unsupported backend '${backend}'" >&2
		return 1
		;;
	esac
	read -r label state _ <<<"${output}" || return 1
	[[ "${label}" == "status:" && -n "${state}" ]] || return 1
	printf '%s\n' "${state}"

	return 0
}

# Prints the QEMU guest state for one VMID.
#
# Inputs:
# - $1: VMID
#
# Outputs:
# - Guest state on stdout
#
# Returns:
# - 0 when the state is printed
# - 1 otherwise
qm_status_state() {
	proxmox_status_state qm "$1"

	return $?
}

# Refuse template or unmanaged tag. No name check.
#
# Inputs:
# - $1: full config text
# - $2: optional log prefix, default assert_managed_and_not_template
#
# Returns:
# - 0 when the guest is managed and not a template
# - 1 when any gate fails
assert_managed_and_not_template() {
	local config="$1"
	local prefix="${2:-assert_managed_and_not_template}"
	local template
	template="$(config_value "${config}" template)"
	if [[ "${template}" == "1" ]]; then
		echo "${prefix}:: refusing template" >&2
		return 1
	fi
	if ! config_has_managed_tag "${config}"; then
		echo "${prefix}:: refusing unmanaged guest" >&2
		return 1
	fi

	return 0
}

# Refuse unexpected name/hostname. No tag or template check.
#
# Inputs:
# - $1: full config text
# - $2: expected name
# - $3: name key, name or hostname
# - $4: optional log prefix, default assert_expected_name
#
# Returns:
# - 0 when the name matches
# - 1 when it does not
assert_expected_name() {
	local config="$1"
	local expected_name="$2"
	local name_key="${3:-name}"
	local prefix="${4:-assert_expected_name}"
	local current_name
	current_name="$(config_value "${config}" "${name_key}")"
	if [[ "${current_name}" != "${expected_name}" ]]; then
		echo "${prefix}:: refusing guest with unexpected ${name_key}" >&2
		return 1
	fi

	return 0
}

# Refuse template, unmanaged tag, or unexpected name/hostname.
#
# Inputs:
# - $1: full config text
# - $2: expected name
# - $3: name key, name or hostname
# - $4: optional log prefix, default assert_managed_guest
#
# Returns:
# - 0 when ownership checks pass
# - 1 when any gate fails
assert_managed_guest() {
	local config="$1"
	local expected_name="$2"
	local name_key="${3:-name}"
	local prefix="${4:-assert_managed_guest}"

	assert_managed_and_not_template "${config}" "${prefix}" || return 1
	assert_expected_name "${config}" "${expected_name}" "${name_key}" "${prefix}" || return 1

	return 0
}

# Refuse non-template, unmanaged tag, or unexpected name.
#
# Inputs:
# - $1: full config text
# - $2: expected template name
# - $3: optional log prefix
#
# Returns:
# - 0 when template ownership checks pass
# - 1 otherwise
assert_managed_template() {
	local config="$1"
	local expected_name="$2"
	local prefix="${3:-assert_managed_template}"

	if [[ "$(config_value "${config}" template)" != "1" ]]; then
		echo "${prefix}:: refusing non-template" >&2
		return 1
	fi
	if ! config_has_managed_tag "${config}"; then
		echo "${prefix}:: refusing unmanaged template" >&2
		return 1
	fi
	if [[ "$(config_value "${config}" name)" != "${expected_name}" ]]; then
		echo "${prefix}:: refusing template with unexpected name" >&2
		return 1
	fi

	return 0
}

# Shared remote input checks for VMID, name, storage, memory, and cores.
#
# Reads environment set by the bundled provision entry:
# - VMID, NAME, STORAGE, MEMORY_MB, CORES
#
# Returns:
# - 0 when common fields are valid
# - 1 otherwise
validate_common_guest_inputs() {
	# shellcheck disable=SC2153
	if [[ ! "${VMID}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_common_guest_inputs:: VMID must be a base-10 integer" >&2
		return 1
	fi
	# shellcheck disable=SC2153
	if [[ ! "${NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,252}$ ]]; then
		echo "validate_common_guest_inputs:: invalid guest name" >&2
		return 1
	fi
	# shellcheck disable=SC2153
	if [[ ! "${STORAGE}" =~ ^[A-Za-z][A-Za-z0-9._-]{0,63}$ ]]; then
		echo "validate_common_guest_inputs:: invalid storage name" >&2
		return 1
	fi
	# shellcheck disable=SC2153
	if [[ ! "${MEMORY_MB}" =~ ^[1-9][0-9]*$ || ! "${CORES}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_common_guest_inputs:: memory and cores must be positive integers" >&2
		return 1
	fi

	return 0
}

# Start a guest when it is not already running.
#
# Inputs:
# - $1: backend, qm or pct
# - $2: VMID or CTID
#
# Returns:
# - 0 when running
# - 1 on status or start failure
proxmox_ensure_running() {
	local backend="$1"
	local vmid="$2"
	local state
	state="$(proxmox_status_state "${backend}" "${vmid}")" || return 1
	if [[ "${state}" == "running" ]]; then
		return 0
	fi
	case "${backend}" in
	qm)
		qm start "${vmid}" || return 1
		;;
	pct)
		pct start "${vmid}" || return 1
		;;
	*)
		echo "proxmox_ensure_running:: unsupported backend '${backend}'" >&2
		return 1
		;;
	esac

	return 0
}

# Load guest config into GUEST_EXISTS and GUEST_CONFIG.
#
# Inputs:
# - $1: backend, qm or pct
# - $2: VMID or CTID
#
# Side Effects:
# - Sets GUEST_EXISTS to true or false
# - Sets GUEST_CONFIG to config text or empty
#
# Returns:
# - 0 when the guest exists or is clearly absent
# - 1 on hard query failure
preflight_load_guest() {
	local backend="$1"
	local vmid="$2"
	local status=0

	read_proxmox_config "${backend}" "${vmid}" || status=$?
	if [[ "${status}" -eq 0 ]]; then
		GUEST_EXISTS="true"
		GUEST_CONFIG="${VM_CONFIG_RESULT}"
		return 0
	fi
	[[ "${status}" -eq 1 ]] || return 1
	GUEST_EXISTS="false"
	GUEST_CONFIG=""

	return 0
}

# Load QM template config into TEMPLATE_EXISTS and TEMPLATE_CONFIG.
#
# Inputs:
# - $1: template VMID
#
# Returns:
# - 0 when the template exists or is clearly absent
# - 1 on hard query failure
preflight_load_template() {
	local vmid="$1"
	local status=0

	read_proxmox_config qm "${vmid}" || status=$?
	if [[ "${status}" -eq 0 ]]; then
		TEMPLATE_EXISTS="true"
		TEMPLATE_CONFIG="${VM_CONFIG_RESULT}"
		return 0
	fi
	[[ "${status}" -eq 1 ]] || return 1
	TEMPLATE_EXISTS="false"
	TEMPLATE_CONFIG=""

	return 0
}

# Apply shared QM base settings used by debian and opnsense clones.
#
# Inputs:
# - $1: VMID
#
# Reads environment:
# - NAME, MEMORY_MB, CORES, KVM, CPU_TYPE
#
# Returns:
# - 0 when all qm set calls succeed
# - 1 otherwise
qm_apply_base_settings() {
	local vmid="$1"

	qm set "${vmid}" --tags blue-zone || return 1
	qm set "${vmid}" --name "${NAME}" || return 1
	qm set "${vmid}" --memory "${MEMORY_MB}" || return 1
	qm set "${vmid}" --cores "${CORES}" || return 1
	qm set "${vmid}" --cpu "${CPU_TYPE:-host}" || return 1
	qm set "${vmid}" --agent enabled=1 || return 1
	qm set "${vmid}" --onboot 1 || return 1
	qm set "${vmid}" --kvm "${KVM}" || return 1

	return 0
}

# Format one OPNsense NIC definition for qm.
#
# Inputs:
# - $1: ordered NIC JSON array
# - $2: zero-based NIC index
#
# Outputs:
# - qm net value, such as virtio,bridge=vmbr0,firewall=0
#
# Returns:
# - 0 when the NIC value is formatted
# - 1 when jq fails
format_opnsense_nic() {
	local nics_json="$1"
	local index="$2"
	local bridge
	bridge="$(jq -er --argjson i "${index}" '.[$i].bridge' <<<"${nics_json}")" || return 1
	local model
	model="$(jq -er --argjson i "${index}" '.[$i].model // "virtio"' <<<"${nics_json}")" || return 1
	local queues
	queues="$(jq -r --argjson i "${index}" '.[$i].queues // empty' <<<"${nics_json}")" || return 1
	local tag
	tag="$(jq -r --argjson i "${index}" '.[$i].tag // empty' <<<"${nics_json}")" || return 1
	local nic
	nic="$(printf '%s,bridge=%s,firewall=0' "${model}" "${bridge}")"
	if [[ -n "${queues}" ]]; then
		nic+=",queues=${queues}"
	fi
	if [[ -n "${tag}" ]]; then
		nic+=",tag=${tag}"
	fi
	printf '%s' "${nic}"

	return 0
}

# Stop a guest; accept already-stopped after a failed stop command.
#
# Inputs:
# - $1: backend, qm or pct
# - $2: VMID or CTID
# - $3: optional log prefix
#
# Returns:
# - 0 when stopped
# - 1 when stop fails and state is not stopped
proxmox_stop_guest() {
	local backend="$1"
	local vmid="$2"
	local prefix="${3:-proxmox_stop_guest}"

	case "${backend}" in
	qm)
		if qm stop "${vmid}"; then
			return 0
		fi
		;;
	pct)
		if pct stop "${vmid}"; then
			return 0
		fi
		;;
	*)
		echo "${prefix}:: unsupported backend '${backend}'" >&2
		return 1
		;;
	esac

	local state
	state="$(proxmox_status_state "${backend}" "${vmid}")" || {
		echo "${prefix}:: failed to query state after stop failure" >&2
		return 1
	}
	if [[ "${state}" != "stopped" ]]; then
		echo "${prefix}:: ${backend} stop failed" >&2
		return 1
	fi

	return 0
}
