#!/usr/bin/env bash
#
# Confirm a CT is managed before a power change.
# Bundle scripts/remote/proxmox-config.sh ahead of this file.
#

VMID="${1:-}"
EXPECTED_NAME="${2:-}"

main() {
	if [[ -z "${VMID}" || -z "${EXPECTED_NAME}" ]]; then
		echo "power-preflight:: VMID and name are required" >&2
		return 1
	fi

	local status=0
	read_proxmox_config pct "${VMID}" || status=$?
	if [[ "${status}" -ne 0 || -z "${VM_CONFIG_RESULT}" ]]; then
		echo "power-preflight:: CTID ${VMID} is absent or unreadable" >&2
		return 1
	fi
	assert_managed_guest "${VM_CONFIG_RESULT}" "${EXPECTED_NAME}" hostname power-preflight || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
