#!/usr/bin/env bash
#
# Thin entry for OPNsense guest provision on a Proxmox node.
# Requires a managed golden template with qemu-guest-agent installed.
# Bundle default-values.sh, proxmox-config.sh, provision-preflight.sh,
# and provision-guest.sh ahead.
#

VMID="${1:-}"
NAME="${2:-}"
TEMPLATE_ID="${3:-}"
STORAGE="${4:-}"
KVM="${KVM:-${DEFAULT_KVM}}"
MEMORY_MB="${MEMORY_MB:-${DEFAULT_OPNSENSE_MEMORY_MB}}"
CORES="${CORES:-${DEFAULT_OPNSENSE_CORES}}"
GUEST_STARTUP="${GUEST_STARTUP:-${DEFAULT_OPNSENSE_STARTUP}}"
GUEST_NICS_JSON="${GUEST_NICS_JSON:-[]}"
MACHINE_TYPE="${MACHINE_TYPE:-${DEFAULT_MACHINE_TYPE}}"
TEMPLATE_NAME="${TEMPLATE_NAME:-${DEFAULT_OPNSENSE_TEMPLATE_NAME}}"

TEMPLATE_EXISTS="false"
GUEST_EXISTS="false"
TEMPLATE_CONFIG=""
GUEST_CONFIG=""
VM_CONFIG_RESULT=""
CREATED_GUEST="false"

journal_record() {
	local kind="$1"

	case "${kind}" in
	guest)
		CREATED_GUEST="true"
		;;
	*)
		;;
	esac

	return 0
}

cleanup_on_exit() {
	local status=$?

	if [[ "${status}" -eq 0 ]]; then
		return 0
	fi
	if [[ "${CREATED_GUEST}" == "true" ]]; then
		qm stop "${VMID}" >/dev/null 2>&1 || true
		qm destroy "${VMID}" --purge >/dev/null 2>&1 || true
	fi

	return 0
}

main() {
	validate_inputs || return 1
	require_preflight_commands || return 1
	preflight_all || return 1
	ensure_guest || return 1

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	trap cleanup_on_exit EXIT
	main "$@"
	exit $?
fi
