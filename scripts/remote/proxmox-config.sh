#!/usr/bin/env bash
#
# Shared Proxmox qm config parsing and ownership checks.
# Bundled ahead of provision and destroy for remote execution.
#

# VM_CONFIG_RESULT is written here and read by bundled callers.
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

# Read one key from a qm config body.
#
# Inputs:
# - $1: full qm config text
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
	local current_key
	local line

	while IFS= read -r line; do
		[[ "${line}" == *": "* ]] || continue
		current_key="${line%%: *}"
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
# - $1: full qm config text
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

# Query qm config and classify missing VM vs hard failure.
#
# Inputs:
# - $1: VMID
#
# Side Effects:
# - Sets VM_CONFIG_RESULT to config text on success, or empty on a clear miss
#
# Returns:
# - 0 when the VM exists
# - 1 when qm reports the VM is absent
# - 2 on any other query failure; caller must fail closed
read_vm_config() {
	local vmid="$1"
	local output
	local status=0

	output="$(qm config "${vmid}" 2>&1)" || status=$?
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
		echo "read_vm_config:: failed to query VMID ${vmid}" >&2
		return 2
		;;
	esac
}
