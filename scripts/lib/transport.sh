#!/usr/bin/env bash
#
# SSH and rsync transport helpers.
#

ssh_key_path() {
	local keys_dir

	if [[ -n "${SSH_KEYS_DIR:-}" ]]; then
		keys_dir="${SSH_KEYS_DIR}"
	else
		keys_dir="$(blue_zone_config_home)" || return 1
		keys_dir="${keys_dir}/ssh"
	fi
	validate_absolute_path "SSH key directory" "${keys_dir}" || return 1
	printf '%s/blue-zone_ed25519' "${keys_dir}"

	return 0
}

base64_encode_file() {
	local file="$1"

	if base64 --help 2>&1 | grep -q -- '-w'; then
		base64 -w0 <"${file}"
	else
		base64 <"${file}" | tr -d '\n'
	fi

	return $?
}

bundle_files_to_temp() {
	local temp
	temp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-bundle.XXXXXX")" || return 1
	if ! cat "$@" >"${temp}"; then
		rm -f "${temp}"
		return 1
	fi
	printf '%s' "${temp}"

	return 0
}

ensure_ssh_key() {
	local key
	key="$(ssh_key_path)" || return 1

	if [[ -f "${key}" && -f "${key}.pub" ]]; then
		return 0
	fi
	if dry_run_note "ensure_ssh_key" "would create an ed25519 key at ${key}"; then
		return 0
	fi

	mkdir -p "$(dirname "${key}")" || return 1
	echo "ensure_ssh_key:: create ed25519 key at ${key}"
	ssh-keygen -t ed25519 -f "${key}" -N ''

	return $?
}

reset_known_host() {
	local host="$1"
	local find_status=0

	ssh-keygen -F "${host}" >/dev/null 2>&1 || find_status=$?
	if [[ "${find_status}" -ne 0 ]]; then
		if [[ "${find_status}" -eq 1 ]]; then
			return 0
		fi
		echo "reset_known_host:: failed to query known_hosts for ${host}" >&2
		return 1
	fi
	if ! ssh-keygen -R "${host}" >/dev/null 2>&1; then
		echo "reset_known_host:: failed to remove stale key for ${host}" >&2
		return 1
	fi

	return 0
}

remote_shell_cmd() {
	local out=""
	local escaped
	local arg
	for arg in "$@"; do
		printf -v escaped '%q' "${arg}"
		out+="${escaped} "
	done
	printf '%s' "${out% }"

	return 0
}

build_guest_ssh_args() {
	local key
	key="$(ssh_key_path)" || return 1
	GUEST_SSH_ARGS=(-i "${key}" -o BatchMode=yes)

	if [[ "${REMOTE_SSH_TRUST_HOST:-}" == "true" ]]; then
		GUEST_SSH_ARGS+=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
	else
		GUEST_SSH_ARGS+=(-o StrictHostKeyChecking=accept-new)
	fi
	GUEST_SSH_ARGS+=(-o ConnectTimeout=5)

	return 0
}

pve_ssh() {
	local remote_cmd="$1"
	local ssh_args=(-o BatchMode=yes -o ConnectTimeout=10)

	# Caller supplies a pre-escaped remote command, so we expand on the client on purpose.
	# shellcheck disable=SC2029
	ssh "${ssh_args[@]}" "${PVE_HOST}" "${remote_cmd}"

	return $?
}

remote_ssh() {
	local username="$1"
	local host="$2"
	shift 2

	build_guest_ssh_args || return 1
	local remote_cmd
	remote_cmd="$(remote_shell_cmd "$@")" || return 1

	ssh "${GUEST_SSH_ARGS[@]}" -l "${username}" "${host}" "${remote_cmd}"

	return $?
}

guest_ssh() {
	remote_ssh "${GUEST_USER}" "${GUEST_NAME}" sudo -n "$@"

	return $?
}

remote_rsync() {
	local username="$1"
	shift

	build_guest_ssh_args || return 1
	local rsync_shell
	rsync_shell="$(remote_shell_cmd ssh "${GUEST_SSH_ARGS[@]}" -l "${username}")" || return 1

	rsync -a \
		--rsync-path="sudo -n rsync" \
		-e "${rsync_shell}" \
		"$@"

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "transport.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
