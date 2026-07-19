#!/usr/bin/env bash
#
# Provision and destroy managed Proxmox guests.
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

wait_guest_ssh() {
	local host="$1"
	local timeout="${WAIT_SSH_SECONDS:-${DEFAULT_WAIT_SSH_SECONDS}}"
	local deadline=$((SECONDS + timeout))
	local sleep_for="${WAIT_SSH_SLEEP:-${DEFAULT_WAIT_SSH_SLEEP}}"
	local attempt=0
	local last_error=""

	echo "wait_guest_ssh:: wait for guest SSH; timeout ${timeout}s"
	while ((SECONDS < deadline)); do
		attempt=$((attempt + 1))
		if last_error="$(REMOTE_SSH_TRUST_HOST=true remote_ssh \
			"${GUEST_USER}" "${host}" true 2>&1)"; then
			echo "wait_guest_ssh:: ready after ${attempt} attempts"
			return 0
		fi
		if [[ "${attempt}" -eq 1 || $((attempt % 6)) -eq 0 ]]; then
			echo "wait_guest_ssh:: still waiting; attempt ${attempt}"
		fi
		sleep "${sleep_for}"
	done

	echo "wait_guest_ssh:: timed out after ${attempt} attempts" >&2
	[[ -n "${last_error}" ]] && echo "wait_guest_ssh:: last probe failed" >&2

	return 1
}

cleanup_vm_output() {
	local output_file="$1"

	if [[ -f "${output_file}" ]]; then
		rm -f "${output_file}"
	fi

	return 0
}

run_vm() {
	local provision="${REPO_ROOT}/scripts/vm/${GUEST_TYPE}/provision.sh"

	if [[ ! -f "${provision}" ]]; then
		echo "run_vm:: unsupported provisioner type '${GUEST_TYPE}'" >&2
		return 1
	fi
	ensure_ssh_key || return 1

	if dry_run_note "run_vm" "would provision managed VMID ${GUEST_VMID} on ${PVE_HOST}"; then
		echo "run_vm:: dry-run; template ${GUEST_TEMPLATE}, guest ${GUEST_NAME}"
		echo "run_vm:: dry-run; memory ${MEMORY_MB} MB, cores ${CORES}"
		if [[ -n "${DATA_DISK}" ]]; then
			echo "run_vm:: dry-run; would attach ${DATA_DISK} without formatting it"
		fi
		return 0
	fi

	reset_known_host "${GUEST_NAME}" || return 1
	local key
	key="$(ssh_key_path)" || return 1
	local public_key="${key}.pub"
	if [[ ! -f "${public_key}" ]]; then
		echo "run_vm:: missing ${public_key}" >&2
		return 1
	fi

	local public_key_base64
	public_key_base64="$(base64_encode_file "${public_key}")" || return 1
	local provision_bundle
	provision_bundle="$(bundle_files_to_temp \
		"${REPO_ROOT}/config/default-values.sh" \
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

	local remote_output
	remote_output="$(mktemp "${TMPDIR:-/tmp}/blue-zone-vm.XXXXXX")" || return 1
	trap 'cleanup_vm_output "${remote_output}"' RETURN
	echo "run_vm:: provision VMID ${GUEST_VMID} on ${PVE_HOST}"
	pve_ssh "${remote_command}" | tee "${remote_output}" || {
		local pipeline_status=("${PIPESTATUS[@]}")
		echo "run_vm:: remote provision failed with ssh ${pipeline_status[0]}, tee ${pipeline_status[1]}" >&2
		return 1
	}

	local guest_ip=""
	local output_line
	while IFS= read -r output_line || [[ -n "${output_line}" ]]; do
		case "${output_line}" in
		GUEST_IP=*)
			guest_ip="${output_line#GUEST_IP=}"
			;;
		esac
	done <"${remote_output}" || return 1
	guest_ip="${guest_ip//$'\r'/}"
	guest_ip="${guest_ip//[[:space:]]/}"
	validate_ipv4 "${guest_ip}" || {
		echo "run_vm:: remote provision returned no valid guest IP" >&2
		return 1
	}

	reset_known_host "${guest_ip}" || return 1
	wait_guest_ssh "${guest_ip}" || return 1
	if ! remote_ssh "${GUEST_USER}" "${guest_ip}" true >/dev/null 2>&1; then
		echo "run_vm:: final guest SSH check failed" >&2
		return 1
	fi

	echo "run_vm:: managed guest is ready as SSH alias ${GUEST_NAME}"

	return 0
}

destroy_vm() {
	local detach="false"
	[[ -n "${DATA_DISK:-}" ]] && detach="true"

	if dry_run_note "destroy_vm" \
		"would verify marker, name, and non-template status before destroying configured VMID ${GUEST_VMID}"; then
		return 0
	fi

	local script_base64
	script_base64="$(base64_encode_file "${REPO_ROOT}/scripts/vm/destroy.sh")" || return 1
	local remote_command
	remote_command="$(remote_run_script_cmd \
		"${script_base64}" \
		"${GUEST_VMID}" \
		"${GUEST_NAME}" \
		"${detach}")" || return 1
	echo "destroy_vm:: verify and destroy configured VMID ${GUEST_VMID} on ${PVE_HOST}"
	if ! pve_ssh "${remote_command}"; then
		echo "destroy_vm:: remote safety gate or destroy failed" >&2
		return 1
	fi
	reset_known_host "${GUEST_NAME}" || return 1
	echo "destroy_vm:: configured guest absent or destroyed"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "vm.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
