#!/usr/bin/env bash
#
# SSH and rsync transport helpers.
#

# Resolve the shared lab SSH key directory.
#
# One key pair under <blue-zone home>/ssh/ is reused for every Debian VM and
# LXC guest. SSH_KEYS_DIR overrides the directory for tests.
#
# Outputs:
# - absolute directory path on stdout
#
# Returns:
# - 0 when a path is resolved
# - 1 when HOME is missing or the path is invalid
blue_zone_ssh_keys_home() {
	local keys_dir
	local home

	if [[ -n "${SSH_KEYS_DIR:-}" ]]; then
		keys_dir="${SSH_KEYS_DIR}"
	else
		home="$(blue_zone_home)" || return 1
		keys_dir="${home}/ssh"
	fi
	validate_absolute_path "SSH key directory" "${keys_dir}" || return 1
	printf '%s' "${keys_dir}"

	return 0
}

# Path to the shared lab private key used for all guests.
ssh_key_path() {
	local keys_dir

	keys_dir="$(blue_zone_ssh_keys_home)" || return 1
	printf '%s/blue-zone_ed25519' "${keys_dir}"

	return 0
}

# Resolve HostName for an OpenSSH Host alias via ssh -G.
#
# Inputs:
# - $1: OpenSSH Host alias
#
# Outputs:
# - hostname value on stdout
#
# Returns:
# - 0 when ssh -G reports a hostname
# - 1 when ssh -G fails
ssh_config_hostname() {
	local alias="$1"
	local ssh_args=()

	if [[ -n "${BLUE_ZONE_SSH_CONFIG:-}" ]]; then
		ssh_args+=(-F "${BLUE_ZONE_SSH_CONFIG}")
	fi

	local line
	line="$(ssh "${ssh_args[@]}" -G "${alias}" | grep '^hostname ' | head -n1)" || {
		echo "ssh_config_hostname:: failed to resolve '${alias}' via ssh -G" >&2
		return 1
	}
	printf '%s\n' "${line#hostname }"

	return 0
}

# Require alias to be an OpenSSH Host with HostName set to something else.
#
# Inputs:
# - $1: OpenSSH Host alias
#
# Returns:
# - 0 when HostName differs from the alias
# - 1 when the alias is invalid or lacks a configured HostName
require_ssh_config_host() {
	local alias="$1"
	local hostname

	validate_ssh_alias "${alias}" || return 1
	hostname="$(ssh_config_hostname "${alias}")" || return 1
	if [[ "${hostname}" == "${alias}" ]]; then
		echo "require_ssh_config_host:: '${alias}' needs an OpenSSH Host block with HostName set" >&2
		return 1
	fi

	return 0
}

# Resolve the OpenSSH config file blue-zone reads and updates.
#
# Outputs:
# - absolute or configured path on stdout
#
# Returns:
# - 0 when a path is printed
active_ssh_config_path() {
	printf '%s\n' "${BLUE_ZONE_SSH_CONFIG:-${HOME}/.ssh/config}"

	return 0
}

# Create the SSH config file and its parent directory when missing.
#
# Inputs:
# - $1: path to an OpenSSH config file
#
# Returns:
# - 0 when the file exists and is mode 0600
# - 1 when mkdir or create fails
ensure_ssh_config_file() {
	local config_path="$1"
	local dir="${config_path%/*}"

	if [[ -n "${dir}" && "${dir}" != "${config_path}" && ! -d "${dir}" ]]; then
		mkdir -p "${dir}" || return 1
		chmod 0700 "${dir}" || return 1
	fi
	if [[ ! -f "${config_path}" ]]; then
		if ! : >"${config_path}"; then
			echo "ensure_ssh_config_file:: failed to create ${config_path}" >&2
			return 1
		fi
	fi
	chmod 0600 "${config_path}" || return 1

	return 0
}

# Ensure a marked OpenSSH Host block exists for a guest alias.
#
# Inputs:
# - $1: OpenSSH Host alias
# - $2: IPv4 address for HostName
#
# Side Effects:
# - May create the shared lab key via ensure_ssh_key
# - Creates or updates a marked Host block in the active SSH config file
# - Sets IdentityFile to the shared lab key for every guest alias
#
# Returns:
# - 0 when the block is present with the desired values
# - 1 on validation or write failure
ensure_guest_ssh_host() {
	local alias="$1"
	local ipv4="$2"

	validate_ssh_alias "${alias}" || return 1
	validate_ipv4 "${ipv4}" || return 1
	ensure_ssh_key || return 1

	local key_path
	key_path="$(ssh_key_path)" || return 1
	local config_path
	config_path="$(active_ssh_config_path)" || return 1
	ensure_ssh_config_file "${config_path}" || return 1

	local begin_marker="# BEGIN blue-zone guest ${alias}"
	local end_marker="# END blue-zone guest ${alias}"
	local desired
	desired="$(
		cat <<EOF
${begin_marker}
Host ${alias}
  HostName ${ipv4}
  User root
  IdentityFile ${key_path}
${end_marker}
EOF
	)"
	local current
	current="$(
		awk -v begin="${begin_marker}" -v end="${end_marker}" '
			$0 == begin { capturing = 1 }
			capturing { print }
			$0 == end { capturing = 0 }
		' "${config_path}"
	)"
	if [[ "${current}" == "${desired}" ]]; then
		return 0
	fi

	local temp
	temp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-ssh-config.XXXXXX")" || return 1
	if ! chmod 0600 "${temp}"; then
		rm -f "${temp}"
		return 1
	fi

	# Keep unrelated Host blocks, drop any prior managed block for this alias,
	# then append the desired block once.
	if ! awk -v begin="${begin_marker}" -v end="${end_marker}" \
		-v block="${desired}" '
		$0 == begin { skipping = 1; next }
		$0 == end { skipping = 0; next }
		!skipping { print }
		END { print block }
	' "${config_path}" >"${temp}"; then
		rm -f "${temp}"
		echo "ensure_guest_ssh_host:: failed to rewrite ${config_path}" >&2
		return 1
	fi

	if ! mv "${temp}" "${config_path}"; then
		rm -f "${temp}"
		echo "ensure_guest_ssh_host:: failed to write ${config_path}" >&2
		return 1
	fi
	chmod 0600 "${config_path}" || return 1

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

# Create the shared lab ed25519 key when missing.
#
# Side Effects:
# - May run ssh-keygen under blue_zone_ssh_keys_home
# - Sets private key mode to 0600
#
# Returns:
# - 0 when key and .pub exist
# - 1 when generation or permissions fail
ensure_ssh_key() {
	local key_path
	local pub_path

	key_path="$(ssh_key_path)" || return 1
	pub_path="${key_path}.pub"
	if [[ ! -f "${key_path}" ]]; then
		mkdir -p "${key_path%/*}" || return 1
		chmod 0700 "${key_path%/*}" || return 1
		if ! ssh-keygen -t ed25519 -N "" -f "${key_path}" >/dev/null; then
			echo "ensure_ssh_key:: failed to create ${key_path}" >&2
			return 1
		fi
	fi
	if [[ ! -f "${pub_path}" ]]; then
		echo "ensure_ssh_key:: missing public key ${pub_path}" >&2
		return 1
	fi
	chmod 0600 "${key_path}" || return 1

	return 0
}

# Base64-encode the shared lab public key for remote provision.
#
# Outputs:
# - single-line base64 on stdout
#
# Returns:
# - 0 when encoding succeeds
# - 1 when ensure_ssh_key or encoding fails
guest_ssh_pubkey_base64() {
	local key_path
	local pub_path

	ensure_ssh_key || return 1
	key_path="$(ssh_key_path)" || return 1
	pub_path="${key_path}.pub"
	base64_encode_file "${pub_path}"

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

# Build GUEST_SSH_ARGS for BatchMode auth with the shared lab key.
#
# Reads environment:
# - BLUE_ZONE_SSH_CONFIG
#
# Returns:
# - 0 when args are ready
# - 1 when the shared key is missing
build_guest_ssh_args() {
	local key_path

	key_path="$(ssh_key_path)" || return 1
	if [[ ! -f "${key_path}" ]]; then
		echo "build_guest_ssh_args:: shared SSH key missing at ${key_path}" >&2
		return 1
	fi
	GUEST_SSH_ARGS=(
		-o BatchMode=yes
		-o ConnectTimeout=5
		-i "${key_path}"
	)
	if [[ -n "${BLUE_ZONE_SSH_CONFIG:-}" ]]; then
		GUEST_SSH_ARGS+=(-F "${BLUE_ZONE_SSH_CONFIG}")
	else
		GUEST_SSH_ARGS+=(-o StrictHostKeyChecking=accept-new)
	fi

	return 0
}

# Remove a host from the local known_hosts file when present.
#
# Inputs:
# - $1: OpenSSH Host alias or HostName
#
# Returns:
# - 0 when the entry is absent or removed
# - 1 when ssh-keygen fails unexpectedly
reset_known_host() {
	local host="$1"
	local status=0

	ssh-keygen -F "${host}" >/dev/null 2>&1 || status=$?
	if [[ "${status}" -eq 1 ]]; then
		return 0
	fi
	if [[ "${status}" -ne 0 ]]; then
		echo "reset_known_host:: failed to query known_hosts for ${host}" >&2
		return 1
	fi
	if ! ssh-keygen -R "${host}" >/dev/null 2>&1; then
		echo "reset_known_host:: failed to remove stale key for ${host}" >&2
		return 1
	fi

	return 0
}

# Clear known_hosts for a guest alias and its resolved HostName.
#
# Inputs:
# - $1: OpenSSH Host alias for the guest
#
# Returns:
# - 0 when clear succeeds
# - 1 when HostName resolution or known_hosts update fails
reset_guest_known_hosts() {
	local alias="$1"
	local hostname

	reset_known_host "${alias}" || return 1
	hostname="$(ssh_config_hostname "${alias}")" || return 1
	if [[ "${hostname}" != "${alias}" ]]; then
		reset_known_host "${hostname}" || return 1
	fi

	return 0
}

pve_ssh() {
	local remote_cmd="$1"
	local ssh_args=(-o BatchMode=yes -o ConnectTimeout=10)

	if [[ -n "${BLUE_ZONE_SSH_CONFIG:-}" ]]; then
		ssh_args+=(-F "${BLUE_ZONE_SSH_CONFIG}")
	fi

	# Caller supplies a pre-escaped remote command; pipe so ssh does not see a client-expanded arg.
	printf '%s
' "${remote_cmd}" | ssh "${ssh_args[@]}" "${PVE_HOST}" bash -s

	return $?
}

# Inputs for every public variant:
# - $1: guest username
# - $2: OpenSSH Host alias
# - remaining args: remote command
#
# _remote_ssh_impl flags:
# - $1: "-t" to force pty allocation, or "" for none
# - $2: "none" adds ssh -n so the client does not steal caller stdin;
#       "inherit" leaves stdin open for tee or a heredoc
#
# A pty makes remote progress output, such as docker pull/extract or apt
# install, redraw on one line for a real terminal instead of one line per
# update. Skip it for any call whose stdout gets parsed, since a pty
# rewrites line endings and can corrupt a captured value such as a mktemp
# path.
#
# Default remote_ssh uses -n. Without it, ssh inside a while-read loop
# drains the rest of that loop's input, which dropped later install files.
_remote_ssh_impl() {
	local tty_flag="$1"
	local stdin_mode="$2"
	local username="$3"
	local host="$4"
	shift 4

	validate_ssh_alias "${host}" || return 1
	build_guest_ssh_args || return 1
	local remote_cmd
	remote_cmd="$(remote_shell_cmd "$@")" || return 1

	local ssh_cmd=(ssh)
	if [[ -n "${tty_flag}" ]]; then
		ssh_cmd+=("${tty_flag}")
	fi
	if [[ "${stdin_mode}" == "none" ]]; then
		ssh_cmd+=(-n)
	fi
	ssh_cmd+=("${GUEST_SSH_ARGS[@]}" -l "${username}" "${host}" "${remote_cmd}")
	"${ssh_cmd[@]}"

	return $?
}

remote_ssh() {
	_remote_ssh_impl "" "none" "$@"

	return $?
}

# Same as remote_ssh but keeps stdin open for the remote command.
remote_ssh_stdin() {
	_remote_ssh_impl "" "inherit" "$@"

	return $?
}

# Same as remote_ssh but forces pty allocation. Use only for commands whose
# output is meant for a human to watch, never for output your caller parses.
remote_ssh_tty() {
	_remote_ssh_impl "-t" "none" "$@"

	return $?
}

guest_ssh() {
	remote_ssh "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

# Feed a local file or heredoc to a remote command. Do not use inside a
# while-read loop that shares the same stdin.
guest_ssh_stdin() {
	remote_ssh_stdin "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

guest_ssh_tty() {
	remote_ssh_tty "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

remote_rsync() {
	local username="$1"
	shift

	build_guest_ssh_args || return 1
	local rsync_shell
	rsync_shell="$(remote_shell_cmd ssh "${GUEST_SSH_ARGS[@]}" -l "${username}")" || return 1

	rsync -a -e "${rsync_shell}" "$@"

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "transport.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
