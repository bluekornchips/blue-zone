#!/usr/bin/env bash
#
# Run one LXC profile health hook for a managed CT.
# Bundle defaults, proxmox-config.sh, the profile module(s), then this file.
#

VMID="${1:-}"
EXPECTED_NAME="${2:-}"
LXC_PROFILE="${LXC_PROFILE-}"
SERVICES="${SERVICES-}"
MULLVAD_WG_INTERFACE="${MULLVAD_WG_INTERFACE:-${DEFAULT_MULLVAD_WG_INTERFACE-}}"
WEBHOST_PORT="${WEBHOST_PORT:-${DEFAULT_WEBHOST_PORT-}}"
WEBHOST_HEALTH_PATH="${WEBHOST_HEALTH_PATH:-${DEFAULT_WEBHOST_HEALTH_PATH-}}"
WEBHOST_MODE="${WEBHOST_MODE:-${DEFAULT_WEBHOST_MODE-}}"

# Confirm ownership, then call ${LXC_PROFILE}_health.
#
# Inputs:
# - $1: CTID
# - $2: expected hostname
#
# Reads environment:
# - LXC_PROFILE, SERVICES, MULLVAD_WG_INTERFACE
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_MODE
#
# Returns:
# - 0 when the profile health hook passes
# - 1 when inputs, ownership, or health fail
main() {
	if [[ -z "${VMID}" || -z "${EXPECTED_NAME}" || -z "${LXC_PROFILE}" ]]; then
		echo "health:: VMID, name, and LXC_PROFILE are required" >&2
		return 1
	fi

	local status=0
	read_proxmox_config pct "${VMID}" || status=$?
	if [[ "${status}" -ne 0 || -z "${VM_CONFIG_RESULT}" ]]; then
		echo "health:: CTID ${VMID} is absent or unreadable" >&2
		return 1
	fi
	assert_managed_guest "${VM_CONFIG_RESULT}" "${EXPECTED_NAME}" hostname health || return 1

	local fn="${LXC_PROFILE}_health"
	if ! declare -F "${fn}" >/dev/null 2>&1; then
		echo "health:: missing ${fn}" >&2
		return 1
	fi
	"${fn}" || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
