#!/usr/bin/env bash
#
# Thin entry for managed unprivileged LXC provision on a Proxmox node.
# Bundle default-values.sh, proxmox-config.sh, lmstudio.sh, tailscale.sh,
# provision-preflight.sh, and provision-guest.sh ahead.
#
# Idempotency: when a managed CT already exists and matches desired config,
# this entry starts it only and skips profile bootstrap. Bootstrap runs on
# create. Use guest --force to rebuild the disposable root and re-bootstrap.
#

VMID="${1:-}"
NAME="${2:-}"
STORAGE="${3:-}"
MEMORY_MB="${MEMORY_MB:-${DEFAULT_LXC_MEMORY_MB}}"
CORES="${CORES:-${DEFAULT_LXC_CORES}}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
PUBKEY_BASE64="${PUBKEY_BASE64:-}"
LXC_PROFILE="${LXC_PROFILE:-}"
LXC_BRIDGE="${LXC_BRIDGE:-}"
LXC_OSTEMPLATE="${LXC_OSTEMPLATE:-${DEFAULT_LXC_OSTEMPLATE}}"
LXC_STATE_PATH="${LXC_STATE_PATH:-}"
LXC_ROOTFS_GB="${LXC_ROOTFS_GB:-${DEFAULT_LXC_ROOTFS_GB}}"
LXC_STATE_ROOT="${LXC_STATE_ROOT:-${DEFAULT_LXC_STATE_ROOT}}"

GUEST_EXISTS="false"
GUEST_CONFIG=""
VM_CONFIG_RESULT=""
MOUNT_TARGET=""
CREATED_CT="false"

journal_record() {
	local kind="$1"

	case "${kind}" in
	ct)
		CREATED_CT="true"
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
	if [[ "${CREATED_CT}" == "true" ]]; then
		pct stop "${VMID}" >/dev/null 2>&1 || true
		pct destroy "${VMID}" >/dev/null 2>&1 || true
	fi

	return 0
}

main() {
	validate_inputs || return 1
	require_commands || return 1
	preflight_all || return 1
	ensure_state_dir || return 1
	ensure_guest || return 1
	wait_agent || return 1
	if [[ "${GUEST_EXISTS}" != "true" ]]; then
		bootstrap_profile || return 1
	else
		lxc_profile_call health || return 1
	fi
	printf 'GUEST_IP=%s\n' "${STATIC_IP%%/*}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	trap cleanup_on_exit EXIT
	main "$@"
	exit $?
fi
