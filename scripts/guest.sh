#!/usr/bin/env bash
#
# Provision and destroy managed Proxmox guests.
# Uses workstation guest config under ~/.blue-zone/guests/.
# Type hooks live in scripts/guests/{debian,lxc,opnsense}.sh.
#

source "${BASH_SOURCE%/*}/lib/proxmox/common.sh"

# Call guest_<type>_<suffix> when that hook exists.
#
# Inputs:
# - $1: hook suffix, for example provision_env or post_provision
# - remaining args: forwarded to the type hook
#
# Returns:
# - type hook status
# - 1 when GUEST_TYPE has no such hook
guest_type_call() {
	local suffix="$1"
	shift
	local fn="guest_${GUEST_TYPE}_${suffix}"

	if ! declare -F "${fn}" >/dev/null; then
		echo "guest_type_call:: unsupported type '${GUEST_TYPE}' for ${suffix}" >&2
		return 1
	fi
	"${fn}" "$@"

	return $?
}

# Print shared then type-specific dry-run lines for provision.
guest_dry_run_notes() {
	echo "run_guest:: dry-run; type ${GUEST_TYPE}, template ${GUEST_TEMPLATE}, guest ${GUEST_NAME}"
	echo "run_guest:: dry-run; memory ${MEMORY_MB} MB, cores ${CORES}"
	guest_type_call dry_run_notes || return 1

	return 0
}

# Collect KEY=VAL env assignments for remote provision into GUEST_PROVISION_ENV.
guest_provision_env() {
	GUEST_PROVISION_ENV=(
		"MEMORY_MB=${MEMORY_MB}"
		"CORES=${CORES}"
		"STATIC_IP=${STATIC_IP:-}"
		"GATEWAY=${GATEWAY:-}"
	)
	guest_type_call provision_env || return 1

	return 0
}

# Build the type-specific remote provision file list into GUEST_PROVISION_FILES.
guest_provision_files() {
	GUEST_PROVISION_FILES=(
		"${REPO_ROOT}/config/default-values.sh"
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh"
	)
	guest_type_call provision_files || return 1

	return 0
}

# Run type-specific safety gates before a force destroy.
# Only types that define guest_<type>_force_preflight participate.
guest_force_preflight() {
	local fn="guest_${GUEST_TYPE}_force_preflight"

	if declare -F "${fn}" >/dev/null; then
		"${fn}" || return 1
	fi

	return 0
}

# Probe guest SSH on an OpenSSH Host alias until ready or timed out.
#
# Inputs:
# - $1: OpenSSH Host alias for the guest
#
# Reads environment:
# - GUEST_USER
# - WAIT_SSH_SECONDS / DEFAULT_WAIT_SSH_SECONDS
# - WAIT_SSH_SLEEP / DEFAULT_WAIT_SSH_SLEEP
#
# Side Effects:
# - Writes progress lines to stdout
#
# Returns:
# - 0 when a probe succeeds
# - 1 when the wait times out
wait_guest_ssh() {
	local host="$1"
	local timeout="${WAIT_SSH_SECONDS:-${DEFAULT_WAIT_SSH_SECONDS}}"
	local started="${SECONDS}"
	local deadline=$((started + timeout))
	local sleep_for="${WAIT_SSH_SLEEP:-${DEFAULT_WAIT_SSH_SLEEP}}"
	local elapsed=0

	echo "wait_guest_ssh:: wait for guest SSH; timeout ${timeout}s"
	while ((SECONDS < deadline)); do
		elapsed=$((SECONDS - started))
		if remote_ssh "${GUEST_USER}" "${host}" true >/dev/null 2>&1; then
			elapsed=$((SECONDS - started))
			echo "wait_guest_ssh:: ready after ${elapsed}s"
			return 0
		fi
		elapsed=$((SECONDS - started))
		if ((elapsed == 0 || elapsed % 30 == 0)); then
			echo "wait_guest_ssh:: still waiting; ${elapsed}s"
		fi
		sleep "${sleep_for}"
	done

	elapsed=$((SECONDS - started))
	echo "wait_guest_ssh:: timed out after ${elapsed}s" >&2

	return 1
}

# Block until cloud-init finishes on a guest that is already reachable over
# SSH. SSH comes up early in boot, before cloud-init's package installs,
# such as qemu-guest-agent, run and release the dpkg lock. A caller that
# runs its own apt-get right after wait_guest_ssh, such as install.sh's
# Docker install, can otherwise race that lock for minutes.
#
# Inputs:
# - $1: OpenSSH Host alias for the guest
#
# Reads environment:
# - GUEST_USER
#
# Returns:
# - 0 once cloud-init reports done, 1 once it reports an error
wait_cloud_init() {
	local host="$1"

	echo "wait_cloud_init:: wait for cloud-init to finish on ${host}"
	if ! remote_ssh "${GUEST_USER}" "${host}" cloud-init status --wait; then
		echo "wait_cloud_init:: cloud-init reported an error" >&2
		return 1
	fi

	return 0
}

# Print the SSH command that uses the managed guest key.
# An OpenSSH Host block with a different IdentityFile will fail even though
# provision succeeded, so state the key this run authorized.
#
# Reads environment:
# - GUEST_USER, GUEST_NAME
#
# Returns:
# - 0 when the hint prints
# - 1 when the managed key path cannot be resolved
guest_ssh_hint() {
	local key_path

	key_path="$(ssh_key_path)" || return 1
	echo "run_guest:: connect with ssh -i ${key_path} ${GUEST_USER}@${GUEST_NAME}"

	return 0
}

# Reset stale known_hosts, wait for SSH, then print the managed-key connect hint.
#
# Inputs:
# - $1: OpenSSH Host alias for the guest
#
# Returns:
# - 0 once SSH answers and the hint prints
# - 1 when any step fails
guest_wait_ssh_ready() {
	local host="$1"

	reset_guest_known_hosts "${host}" || return 1
	wait_guest_ssh "${host}" || return 1
	guest_ssh_hint || return 1

	return 0
}

# Provision one managed guest on PVE_HOST.
#
# Side Effects:
# - Bundles and runs the type provisioner over SSH
# - Runs type post_provision hook
#
# Returns:
# - 0 on success or dry-run
# - 1 on failure
run_guest() {
	if dry_run_note "run_guest" "would provision managed VMID ${GUEST_VMID} on ${PVE_HOST}"; then
		guest_dry_run_notes
		return 0
	fi

	ensure_ssh_key || return 1
	guest_provision_files || return 1
	guest_provision_env || return 1
	guest_type_call remote_args || return 1

	local env_args=()
	local assignment
	for assignment in "${GUEST_PROVISION_ENV[@]}"; do
		env_args+=(--env "${assignment}")
	done

	echo "run_guest:: provision VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_run_remote_files \
		"${env_args[@]}" \
		"${GUEST_PROVISION_FILES[@]}" \
		-- \
		"${GUEST_REMOTE_ARGS[@]}"; then
		echo "run_guest:: remote provision failed" >&2
		return 1
	fi

	guest_type_call post_provision || return 1

	return 0
}

# Destroy one managed guest on PVE_HOST.
#
# Inputs:
# - $1: optional ignore_name, true skips remote name/hostname match
#
# Side Effects:
# - Runs unified destroy.sh with BACKEND and detach policy for GUEST_TYPE
#
# Returns:
# - 0 on success or dry-run
# - 1 on failure
destroy_guest() {
	local ignore_name="${1:-false}"
	local backend
	local detach
	local scope="marker, name, and non-template status"

	case "${GUEST_TYPE}" in
	lxc)
		backend="pct"
		detach="false"
		;;
	debian)
		backend="qm"
		if [[ -n "${DATA_DISK:-}" ]]; then
			detach="true"
		else
			detach="false"
		fi
		;;
	opnsense)
		backend="qm"
		detach="false"
		;;
	*)
		echo "destroy_guest:: unsupported type '${GUEST_TYPE}'" >&2
		return 1
		;;
	esac

	if [[ "${ignore_name}" == "true" ]]; then
		scope="marker and non-template status; ignore name"
	fi
	if dry_run_note "destroy_guest" \
		"would verify ${scope}; then destroy configured VMID ${GUEST_VMID}"; then
		return 0
	fi

	echo "destroy_guest:: verify ${scope}; destroy configured VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_run_remote_files \
		--env "BACKEND=${backend}" \
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
		"${REPO_ROOT}/scripts/guests/destroy.sh" \
		-- \
		"${GUEST_VMID}" \
		"${GUEST_NAME}" \
		"${detach}" \
		"${ignore_name}"; then
		echo "destroy_guest:: remote safety gate or destroy failed" >&2
		return 1
	fi
	reset_guest_known_hosts "${GUEST_NAME}" || return 1
	echo "destroy_guest:: configured guest absent or destroyed"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "guest.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
