#!/usr/bin/env bash
#
# Verify ownership and destroy one managed Proxmox guest.
# Bundle scripts/remote/proxmox-config.sh ahead of this file for remote runs.
#

# config_value and friends come from the bundled proxmox-config module.
VMID="${1:-}"
EXPECTED_NAME="${2:-}"
DETACH="${3:-false}"
SNIPPETS_DIR="${SNIPPETS_DIR:-/var/lib/vz/snippets}"
SNIPPET_NAME="blue-zone-vendor-${VMID}.yaml"
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

verify_ownership() {
	local config="$1"

	local template
	template="$(config_value "${config}" template)"
	if [[ "${template}" == "1" ]]; then
		echo "destroy.sh:: refusing template VMID ${VMID}" >&2
		return 1
	fi
	if ! config_has_managed_tag "${config}"; then
		echo "destroy.sh:: refusing unmanaged VMID ${VMID}" >&2
		return 1
	fi
	local name
	name="$(config_value "${config}" name)"
	if [[ "${name}" != "${EXPECTED_NAME}" ]]; then
		echo "destroy.sh:: refusing VMID ${VMID} with unexpected name" >&2
		return 1
	fi
	if [[ "${DETACH}" != "true" ]] && printf '%s\n' "${config}" | grep -q '^scsi2:'; then
		echo "destroy.sh:: refusing unexpected scsi2 attachment" >&2
		return 1
	fi

	return 0
}

stop_guest() {
	if qm stop "${VMID}"; then
		return 0
	fi

	local status_output
	status_output="$(qm status "${VMID}")" || {
		echo "destroy.sh:: failed to query state after stop failure" >&2
		return 1
	}
	local label
	local state
	read -r label state _ <<<"${status_output}"
	if [[ "${label}" != "status:" || "${state}" != "stopped" ]]; then
		echo "destroy.sh:: qm stop failed" >&2
		return 1
	fi

	return 0
}

detach_data_disk() {
	local config="$1"

	if printf '%s\n' "${config}" | grep -q '^scsi2:'; then
		qm set "${VMID}" --delete scsi2 || return 1
	fi

	return 0
}

remove_vendor_snippet() {
	if [[ -e "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
		rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1
	fi

	return 0
}

main() {
	local query_status=0
	read_vm_config "${VMID}" || query_status=$?
	if [[ "${query_status}" -eq 1 ]]; then
		remove_vendor_snippet || return 1
		return 0
	fi
	if [[ "${query_status}" -ne 0 ]]; then
		echo "destroy.sh:: failed to query VMID ${VMID}" >&2
		return 1
	fi

	local config="${VM_CONFIG_RESULT}"
	verify_ownership "${config}" || return 1
	stop_guest || return 1
	if [[ "${DETACH}" == "true" ]]; then
		detach_data_disk "${config}" || return 1
	fi
	qm destroy "${VMID}" --purge || return 1
	remove_vendor_snippet || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
