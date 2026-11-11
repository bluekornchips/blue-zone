#!/usr/bin/env bash
#
# Thin entry for managed unprivileged LXC provision on a Proxmox node.
# Bundle defaults modules, the selected profile module,
# provision-preflight.sh, and provision-guest.sh ahead.
#
# Idempotency: a managed CT that matches desired config is started and reused.
# Profile bootstrap runs on every run and skips the steps already recorded under
# LXC_STATE_PATH/.bootstrap, so a run that stopped midway resumes. Use guest
# --force to rebuild the disposable root and re-bootstrap.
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

# Records that this run created a container so the EXIT trap can remove it.
#
# Inputs:
# - $1: journal kind
#
# Side Effects:
# - Sets CREATED_CT to true for the ct kind
#
# Returns:
# - 0 always
journal_record() {
	local kind="$1"

	case "${kind}" in
	ct)
		CREATED_CT="true"
		;;
	*) ;;
	esac

	return 0
}

# Removes the container created by this run when the script exits with an error.
#
# Side Effects:
# - Stops and destroys the created container when CREATED_CT is true
#
# Returns:
# - 0 always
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

# Export the KEY=VAL lines staged in SECRETS_FILE, then delete the file.
#
# Reads environment:
# - SECRETS_FILE, optional
#
# Side Effects:
# - Exports every KEY=VAL line in SECRETS_FILE with its value taken literally
# - Deletes SECRETS_FILE once it is read
#
# Returns:
# - 0 when no file is set or every line parses
# - 1 when SECRETS_FILE is missing or a line is not KEY=VAL
load_provision_secrets() {
	[[ -n "${SECRETS_FILE:-}" ]] || return 0
	if [[ ! -f "${SECRETS_FILE}" ]]; then
		echo "provision.sh:: SECRETS_FILE is missing" >&2
		return 1
	fi

	local status=0
	local line
	while IFS= read -r line || [[ -n "${line}" ]]; do
		if [[ ! "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
			echo "provision.sh:: malformed line in SECRETS_FILE" >&2
			status=1
			break
		fi

		export "${BASH_REMATCH[1]}=${BASH_REMATCH[2]}"
	done <"${SECRETS_FILE}"

	rm -f "${SECRETS_FILE}"

	return "${status}"
}

main() {
	load_provision_secrets || return 1
	validate_inputs || return 1
	require_commands || return 1
	preflight_all || return 1
	ensure_state_dir || return 1
	ensure_guest || return 1
	printf 'CREATED_GUEST=%s\n' "${CREATED_CT}"
	# Keep the CT from here on so a failed bootstrap resumes on the next run.
	CREATED_CT="false"
	wait_agent || return 1
	bootstrap_profile || return 1
	lxc_profile_call health || return 1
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
