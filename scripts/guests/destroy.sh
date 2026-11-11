#!/usr/bin/env bash
#
# Verify ownership and destroy one managed Proxmox QM or LXC guest.
# Bundle scripts/remote/proxmox-config.sh ahead of this file for remote runs.
# Set BACKEND=qm or BACKEND=pct. Persistent LXC host bind mounts are never deleted.
#

VMID="${1:-}"
EXPECTED_NAME="${2:-}"
DETACH="${3:-false}"
IGNORE_NAME="${4:-false}"
BACKEND="${BACKEND:-qm}"
SNIPPETS_DIR="${SNIPPETS_DIR:-/var/lib/vz/snippets}"
SNIPPET_NAME="blue-zone-vendor-${VMID}.yaml"
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

# Confirm managed ownership and backend-specific extras before destroy.
#
# Inputs:
# - $1: full config text
#
# Reads environment:
# - IGNORE_NAME: when true, skip name/hostname match and key on VMID plus managed tag
#
# Returns:
# - 0 when ownership checks pass
# - 1 when any gate fails
verify_ownership() {
	local config="$1"
	local name_key="name"

	if [[ "${BACKEND}" == "pct" ]]; then
		name_key="hostname"
	fi
	assert_managed_and_not_template "${config}" verify_ownership || return 1
	if [[ "${IGNORE_NAME}" != "true" ]]; then
		assert_expected_name \
			"${config}" \
			"${EXPECTED_NAME}" \
			"${name_key}" \
			verify_ownership || return 1
	fi
	if [[ "${BACKEND}" == "pct" ]]; then
		if [[ "$(config_value "${config}" unprivileged)" != "1" ]]; then
			echo "verify_ownership:: refusing privileged CTID ${VMID}" >&2
			return 1
		fi
	elif [[ "${DETACH}" != "true" ]] && printf '%s\n' "${config}" | grep -q '^scsi2:'; then
		echo "verify_ownership:: refusing unexpected scsi2 attachment" >&2
		return 1
	fi

	return 0
}

# Stops the guest for the current VMID through the backend.
#
# Returns:
# - 0 when the backend stop succeeds
# - Nonzero otherwise
stop_guest() {
	proxmox_stop_guest "${BACKEND}" "${VMID}" stop_guest

	return $?
}

# Detaches the scsi2 data disk from a QEMU guest before it is destroyed.
#
# Inputs:
# - $1: guest config text
#
# Side Effects:
# - Detaches scsi2 when the config lists it
#
# Returns:
# - 0 when nothing needs detaching or the detach succeeds
# - 1 when qm set fails
detach_data_disk() {
	local config="$1"

	if [[ "${BACKEND}" != "qm" ]]; then
		return 0
	fi
	if printf '%s\n' "${config}" | grep -q '^scsi2:'; then
		qm set "${VMID}" --delete scsi2 || return 1
	fi

	return 0
}

# Removes the vendor snippet for a QEMU guest.
#
# Side Effects:
# - Deletes the vendor snippet file for SNIPPET_NAME
#
# Returns:
# - 0 for LXC guests or when the snippet is removed
# - 1 when the removal fails
remove_vendor_snippet() {
	if [[ "${BACKEND}" != "qm" ]]; then
		return 0
	fi
	if [[ -e "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
		rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1
	fi

	return 0
}

# Destroys the guest for the current VMID with the backend.
#
# Side Effects:
# - Destroys the guest and its disks
#
# Returns:
# - 0 when the guest is destroyed
# - 1 when the backend fails or is unsupported
destroy_guest_instance() {
	case "${BACKEND}" in
	qm)
		qm destroy "${VMID}" --purge || return 1
		;;
	pct)
		pct destroy "${VMID}" || return 1
		;;
	*)
		echo "destroy_guest_instance:: unsupported backend '${BACKEND}'" >&2
		return 1
		;;
	esac

	return 0
}

main() {
	local query_status=0
	read_proxmox_config "${BACKEND}" "${VMID}" || query_status=$?
	if [[ "${query_status}" -eq 1 ]]; then
		remove_vendor_snippet || return 1
		return 0
	fi
	if [[ "${query_status}" -ne 0 ]]; then
		echo "main:: failed to query ${BACKEND} ID ${VMID}" >&2
		return 1
	fi

	local config="${VM_CONFIG_RESULT}"
	verify_ownership "${config}" || return 1
	stop_guest || return 1
	if [[ "${DETACH}" == "true" ]]; then
		detach_data_disk "${config}" || return 1
	fi
	destroy_guest_instance || return 1
	remove_vendor_snippet || return 1
	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
