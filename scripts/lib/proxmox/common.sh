#!/usr/bin/env bash
#
# Shared helpers for Proxmox node modules under scripts/lib/proxmox/.
#

# Write a local file to a remote path on PVE_HOST without putting contents on argv.
#
# Inputs:
# - $1: absolute remote path
# - $2: absolute local path
#
# Reads environment:
# - PVE_HOST
# - BLUE_ZONE_SSH_CONFIG
#
# Returns:
# - 0 when the remote write succeeds
# - 1 on SSH or write failure
pve_write_file() {
	local remote_path="$1"
	local local_path="$2"
	local ssh_args=(-o BatchMode=yes -o ConnectTimeout=10)
	local remote_q

	if [[ -n "${BLUE_ZONE_SSH_CONFIG:-}" ]]; then
		ssh_args+=(-F "${BLUE_ZONE_SSH_CONFIG}")
	fi
	printf -v remote_q '%q' "${remote_path}"
	# remote_q is already shell-escaped via printf %q for the remote shell.
	# shellcheck disable=SC2029
	ssh "${ssh_args[@]}" "${PVE_HOST}" "cat >${remote_q} && chmod 0600 ${remote_q}" <"${local_path}"

	return $?
}

# Best-effort remove of a remote temp secrets file created by this module.
pve_remove_remote_secrets() {
	local remote_path="$1"
	local remote_q

	printf -v remote_q '%q' "${remote_path}"
	# shellcheck disable=SC2029
	pve_ssh "rm -f ${remote_q}" >/dev/null 2>&1 || return 0

	return 0
}

# Create a remote temp secrets file from local KEY=VAL content.
#
# Inputs:
# - $1: absolute local secrets file
#
# Outputs:
# - remote absolute path on stdout
#
# Returns:
# - 0 when uploaded
# - 1 on failure
pve_upload_secrets() {
	local local_secrets="$1"
	local remote_secrets

	remote_secrets="$(pve_ssh 'mktemp /tmp/blue-zone-pve-secrets.XXXXXX')" || return 1
	remote_secrets="$(printf '%s' "${remote_secrets}" | tr -d '\r\n')"
	if [[ -z "${remote_secrets}" || "${remote_secrets}" != /* ]]; then
		echo "pve_upload_secrets:: unsafe remote secrets path" >&2
		return 1
	fi
	if ! pve_write_file "${remote_secrets}" "${local_secrets}"; then
		echo "pve_upload_secrets:: failed to upload secrets" >&2
		pve_remove_remote_secrets "${remote_secrets}"
		return 1
	fi
	printf '%s' "${remote_secrets}"

	return 0
}

# Run one remote Proxmox script via run-script, with optional SECRETS_FILE.
#
# Inputs:
# - $1: absolute path to remote script under the checkout
# - $2: optional remote SECRETS_FILE path
#
# Returns:
# - 0 on success
# - 1 on bundle or remote failure
pve_run_remote_script() {
	local script_path="$1"
	local remote_secrets="${2:-}"
	local bundle
	local script_base64
	local runner
	local remote_command

	bundle="$(bundle_files_to_temp "${script_path}")" || return 1
	script_base64="$(base64_encode_file "${bundle}")" || {
		rm -f "${bundle}"
		return 1
	}
	rm -f "${bundle}"

	runner="$(cat "${REPO_ROOT}/scripts/remote/run-script.sh")" || return 1
	if [[ -n "${remote_secrets}" ]]; then
		remote_command="$(remote_shell_cmd \
			env \
			"SECRETS_FILE=${remote_secrets}" \
			bash -c "${runner}" run-script "${script_base64}")" || return 1
	else
		remote_command="$(remote_shell_cmd \
			bash -c "${runner}" run-script "${script_base64}")" || return 1
	fi
	pve_ssh "${remote_command}"

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "common.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
