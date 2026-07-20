#!/usr/bin/env bash
#
# Provision and destroy managed Proxmox guests.
# Owns ~/.blue-zone/guests/<vmid>/ on the workstation.
#

remote_run_script_cmd() {
	local script_base64="$1"
	shift

	local runner
	runner="$(cat "${REPO_ROOT}/scripts/remote/run-script.sh")" || return 1
	remote_shell_cmd bash -c "${runner}" run-script "${script_base64}" "$@"

	return $?
}

remote_provision_cmd() {
	local script_base64="$1"
	shift

	local runner
	runner="$(cat "${REPO_ROOT}/scripts/remote/run-script.sh")" || return 1
	remote_shell_cmd \
		env \
		"KVM=${KVM:-${DEFAULT_KVM}}" \
		"MEMORY_MB=${MEMORY_MB}" \
		"CORES=${CORES}" \
		"DATA_DISK=${DATA_DISK:-}" \
		"STATIC_IP=${STATIC_IP:-}" \
		"GATEWAY=${GATEWAY:-}" \
		"CIUSER=${GUEST_USER}" \
		bash -c "${runner}" run-script "${script_base64}" "$@"

	return $?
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
	local started=$SECONDS
	local deadline=$((started + timeout))
	local sleep_for="${WAIT_SSH_SLEEP:-${DEFAULT_WAIT_SSH_SLEEP}}"
	local elapsed=0
	local last_error=""

	echo "wait_guest_ssh:: wait for guest SSH; timeout ${timeout}s"
	while ((SECONDS < deadline)); do
		elapsed=$((SECONDS - started))
		if last_error="$(remote_ssh "${GUEST_USER}" "${host}" true 2>&1)"; then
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
	[[ -n "${last_error}" ]] && echo "wait_guest_ssh:: last probe failed" >&2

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

run_guest() {
	local provision="${REPO_ROOT}/scripts/guests/${GUEST_TYPE}/provision.sh"

	if [[ ! -f "${provision}" ]]; then
		echo "run_guest:: unsupported provisioner type '${GUEST_TYPE}'" >&2
		return 1
	fi
	ensure_ssh_key || return 1

	if dry_run_note "run_guest" "would provision managed VMID ${GUEST_VMID} on ${PVE_HOST}"; then
		echo "run_guest:: dry-run; template ${GUEST_TEMPLATE}, guest ${GUEST_NAME}"
		echo "run_guest:: dry-run; memory ${MEMORY_MB} MB, cores ${CORES}"
		if [[ -n "${DATA_DISK}" ]]; then
			echo "run_guest:: dry-run; would attach ${DATA_DISK} without formatting it"
		fi
		return 0
	fi

	local key
	key="$(ssh_key_path)" || return 1
	local public_key="${key}.pub"
	if [[ ! -f "${public_key}" ]]; then
		echo "run_guest:: missing ${public_key}" >&2
		return 1
	fi

	local public_key_base64
	public_key_base64="$(base64_encode_file "${public_key}")" || return 1
	local provision_bundle
	provision_bundle="$(bundle_files_to_temp \
		"${REPO_ROOT}/config/default-values.sh" \
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
		"${REPO_ROOT}/scripts/guests/debian/provision-cleanup.sh" \
		"${REPO_ROOT}/scripts/guests/debian/provision-preflight.sh" \
		"${REPO_ROOT}/scripts/guests/debian/provision-image-template.sh" \
		"${REPO_ROOT}/scripts/guests/debian/provision-guest.sh" \
		"${provision}")" || return 1
	local script_base64
	script_base64="$(base64_encode_file "${provision_bundle}")" || {
		rm -f "${provision_bundle}"
		return 1
	}
	rm -f "${provision_bundle}"
	local remote_command
	remote_command="$(remote_provision_cmd \
		"${script_base64}" \
		"${GUEST_VMID}" \
		"${GUEST_NAME}" \
		"${public_key_base64}" \
		"${GUEST_TEMPLATE}" \
		"${GUEST_STORAGE}")" || return 1

	echo "run_guest:: provision VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_ssh "${remote_command}"; then
		echo "run_guest:: remote provision failed" >&2
		return 1
	fi

	echo "run_guest:: provision finished for SSH alias ${GUEST_NAME}"
	reset_guest_known_hosts "${GUEST_NAME}" || return 1
	wait_guest_ssh "${GUEST_NAME}" || return 1
	wait_cloud_init "${GUEST_NAME}" || return 1
	echo "run_guest:: managed guest is ready as SSH alias ${GUEST_NAME}"

	return 0
}

destroy_guest() {
	local detach="false"
	[[ -n "${DATA_DISK:-}" ]] && detach="true"

	if dry_run_note "destroy_guest" \
		"would verify marker, name, and non-template status before destroying configured VMID ${GUEST_VMID}"; then
		return 0
	fi

	local destroy_bundle
	destroy_bundle="$(bundle_files_to_temp \
		"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
		"${REPO_ROOT}/scripts/guests/destroy.sh")" || return 1
	local script_base64
	script_base64="$(base64_encode_file "${destroy_bundle}")" || {
		rm -f "${destroy_bundle}"
		return 1
	}
	rm -f "${destroy_bundle}"
	local remote_command
	remote_command="$(remote_run_script_cmd \
		"${script_base64}" \
		"${GUEST_VMID}" \
		"${GUEST_NAME}" \
		"${detach}")" || return 1
	echo "destroy_guest:: verify and destroy configured VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_ssh "${remote_command}"; then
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
