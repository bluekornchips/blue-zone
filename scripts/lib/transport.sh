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
	local keys_dir="${SSH_KEYS_DIR:-}"

	if [[ -z "${keys_dir}" ]]; then
		local home
		home="$(blue_zone_home)" || return 1
		keys_dir="${home}/ssh"
	fi

	validate_absolute_path "SSH key directory" "${keys_dir}" || return 1
	printf '%s' "${keys_dir}"

	return 0
}

# Path to the shared lab private key used for all guests.
#
# Outputs:
# - absolute path on stdout
#
# Returns:
# - 0 when a path is printed
# - 1 when the SSH key directory cannot be resolved
ssh_key_path() {
	local keys_dir
	keys_dir="$(blue_zone_ssh_keys_home)" || return 1
	printf '%s/blue-zone_ed25519' "${keys_dir}"

	return 0
}

# Path to the derived OpenSSH config that every blue-zone SSH call reads with -F.
#
# Outputs:
# - absolute path on stdout
#
# Returns:
# - 0 when a path is printed
# - 1 when the blue-zone home is invalid
ssh_config_path() {
	local home
	home="$(blue_zone_home)" || return 1
	printf '%s/ssh/config' "${home}"

	return 0
}

# Path to the known_hosts file that pins host keys for every blue-zone SSH call.
#
# Outputs:
# - absolute path on stdout
#
# Returns:
# - 0 when a path is printed
# - 1 when the blue-zone home is invalid
ssh_known_hosts_path() {
	local home
	home="$(blue_zone_home)" || return 1
	printf '%s/ssh/known_hosts' "${home}"

	return 0
}

# Print one Host block per guest config that sets a static IPv4 address.
#
# Inputs:
# - $1: absolute path to the shared lab private key
#
# Outputs:
# - Host blocks on stdout, each with HostName, User root, IdentityFile, and PQ KEX
#
# Returns:
# - 0 when every guest config parses and validates
# - 1 when a guest config is unreadable or invalid
guest_ssh_host_blocks() {
	local key_path="$1"
	local home
	home="$(blue_zone_home)" || return 1
	local guest_config
	for guest_config in "${home}"/hosts/*/guests/*/config.json; do
		[[ -f "${guest_config}" ]] || continue
		local alias
		alias="$(jq -er '.name | select(type == "string")' "${guest_config}")" || return 1
		local cidr
		cidr="$(jq -er '(.ip // "") | select(type == "string")' "${guest_config}")" || return 1
		[[ -n "${cidr}" ]] || continue
		# jq split on an empty ip yields null, which jq -e rejects, so strip the prefix in bash.
		local ipv4="${cidr%%/*}"
		validate_ssh_alias "${alias}" || return 1
		validate_ipv4 "${ipv4}" || return 1
		printf 'Host %s\n  HostName %s\n  User root\n  IdentityFile "%s"\n  KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512\n\n' \
			"${alias}" "${ipv4}" "${key_path}"
	done

	return 0
}

# Write the derived OpenSSH config that every blue-zone SSH call reads with -F.
#
# The config pins host keys in the bundle, then includes the operator
# ~/.ssh/config so operators keep their PVE host alias there. Guests with a
# static address get a Host block in the bundle only.
#
# Side Effects:
# - Creates the bundle ssh directory with mode 0700 when missing
# - Replaces the bundle config through a temp file and rename
#
# Returns:
# - 0 when the config is written
# - 1 when a guest config is invalid or the write fails
write_ssh_config() {
	local config_path
	config_path="$(ssh_config_path)" || return 1
	local known_hosts
	known_hosts="$(ssh_known_hosts_path)" || return 1
	local key_path
	key_path="$(ssh_key_path)" || return 1
	local blocks
	blocks="$(guest_ssh_host_blocks "${key_path}")" || return 1
	local dir="${config_path%/*}"

	mkdir -p "${dir}" || return 1
	chmod 0700 "${dir}" || return 1
	if [[ -z "${HOME:-}" ]]; then
		echo "write_ssh_config:: HOME is required for Include" >&2
		return 1
	fi
	local operator_config="${HOME}/.ssh/config"
	local temp
	temp="$(mktemp "${dir}/config.XXXXXX")" || return 1
	printf 'UserKnownHostsFile "%s"\nInclude "%s"\n\n%s\n' \
		"${known_hosts}" "${operator_config}" "${blocks}" >"${temp}" || {
		rm -f "${temp}"
		return 1
	}

	mv -f "${temp}" "${config_path}" || {
		rm -f "${temp}"
		return 1
	}

	return 0
}

# Set SSH_ARGS, the option list that guest and PVE SSH calls share.
#
# Side Effects:
# - Sets global SSH_ARGS to BatchMode, ConnectTimeout, accept-new, PQ KEX, and -F
# - Writes the derived SSH config through write_ssh_config
#
# Returns:
# - 0 when SSH_ARGS is set
# - 1 when the derived config cannot be written
build_ssh_args() {
	local config_path
	config_path="$(ssh_config_path)" || return 1
	write_ssh_config || return 1
	SSH_ARGS=(
		-o BatchMode=yes
		-o ConnectTimeout=10
		-o StrictHostKeyChecking=accept-new
		-o "KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512"
		-F "${config_path}"
	)

	return 0
}

# Set GUEST_SSH_ARGS for guest calls: the shared SSH_ARGS plus the lab key.
#
# Side Effects:
# - Sets global GUEST_SSH_ARGS
# - Writes the derived SSH config through build_ssh_args
#
# Returns:
# - 0 when GUEST_SSH_ARGS is set
# - 1 when the shared key is missing or the config cannot be written
build_guest_ssh_args() {
	local key_path
	key_path="$(ssh_key_path)" || return 1
	if [[ ! -f "${key_path}" ]]; then
		echo "build_guest_ssh_args:: shared SSH key missing at ${key_path}" >&2
		return 1
	fi

	build_ssh_args || return 1
	GUEST_SSH_ARGS=("${SSH_ARGS[@]}" -i "${key_path}")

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

	build_ssh_args || return 1
	local line
	line="$(ssh "${SSH_ARGS[@]}" -G "${alias}" | grep '^hostname ' | head -n1)" || {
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

	validate_ssh_alias "${alias}" || return 1
	local hostname
	hostname="$(ssh_config_hostname "${alias}")" || return 1
	if [[ "${hostname}" == "${alias}" ]]; then
		echo "require_ssh_config_host:: '${alias}' needs an OpenSSH Host block with HostName set" >&2
		return 1
	fi

	return 0
}

# Base64-encode a file as one unwrapped line for a remote command payload.
#
# Inputs:
# - $1: local file path
#
# Outputs:
# - base64 text on stdout with no line breaks
#
# Returns:
# - 0 when the file is encoded
# - 1 when the file cannot be read
base64_encode_file() {
	local file="$1"
	local encoded
	encoded="$(base64 <"${file}")" || return 1
	printf '%s' "${encoded}" | tr -d '\n'

	return 0
}

# Create the shared lab ed25519 key when missing and derive a missing .pub from it.
#
# Side Effects:
# - May run ssh-keygen under blue_zone_ssh_keys_home
# - Writes the public key with ssh-keygen -y when the .pub file is missing
# - Sets private key mode to 0600
#
# Returns:
# - 0 when key and .pub exist
# - 1 when generation, derivation, or permissions fail
ensure_ssh_key() {
	local key_path
	key_path="$(ssh_key_path)" || return 1
	local pub_path="${key_path}.pub"
	if [[ ! -f "${key_path}" ]]; then
		mkdir -p "${key_path%/*}" || return 1
		chmod 0700 "${key_path%/*}" || return 1
		if ! ssh-keygen -t ed25519 -N "" -f "${key_path}" >/dev/null; then
			echo "ensure_ssh_key:: failed to create ${key_path}" >&2
			return 1
		fi
	fi

	if [[ ! -f "${pub_path}" ]]; then
		if ! ssh-keygen -y -f "${key_path}" >"${pub_path}"; then
			rm -f "${pub_path}"
			echo "ensure_ssh_key:: failed to derive ${pub_path}" >&2
			return 1
		fi
	fi

	chmod 0600 "${key_path}" || return 1

	return 0
}

# Base64-encode the shared lab public key for remote provision.
#
# Outputs:
# - single-line base64 on stdout
#
# Side Effects:
# - May create the shared lab key through ensure_ssh_key
#
# Returns:
# - 0 when encoding succeeds
# - 1 when ensure_ssh_key or encoding fails
guest_ssh_pubkey_base64() {
	ensure_ssh_key || return 1
	local key_path
	key_path="$(ssh_key_path)" || return 1
	base64_encode_file "${key_path}.pub"

	return $?
}

# Concatenates files into a new temp file and prints its path.
#
# Inputs:
# - $@: files to bundle, in order
#
# Outputs:
# - Temp file path on stdout
#
# Side Effects:
# - Creates a temp file that the caller must remove
#
# Returns:
# - 0 when the bundle is written
# - 1 when mktemp or cat fails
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

# Prints a command line with each argument quoted for the remote shell.
#
# Inputs:
# - $@: command and arguments
#
# Outputs:
# - Quoted command line on stdout
#
# Returns:
# - 0 always
remote_shell_cmd() {
	local out=""
	local escaped=""
	local arg
	for arg in "$@"; do
		printf -v escaped '%q' "${arg}"
		out+="${escaped} "
	done
	printf '%s' "${out% }"

	return 0
}

# Remove a host from the bundle known_hosts file when present.
#
# Inputs:
# - $1: OpenSSH Host alias or HostName
#
# Side Effects:
# - Rewrites the bundle known_hosts file when the host is pinned
#
# Returns:
# - 0 when the entry is absent or removed
# - 1 when ssh-keygen fails unexpectedly
reset_known_host() {
	local host="$1"
	local known_hosts
	known_hosts="$(ssh_known_hosts_path)" || return 1
	local status=0

	[[ -f "${known_hosts}" ]] || return 0
	ssh-keygen -F "${host}" -f "${known_hosts}" >/dev/null 2>&1 || status=$?
	if [[ "${status}" -eq 1 ]]; then
		return 0
	fi

	if [[ "${status}" -ne 0 ]]; then
		echo "reset_known_host:: failed to query known_hosts for ${host}" >&2
		return 1
	fi

	if ! ssh-keygen -R "${host}" -f "${known_hosts}" >/dev/null 2>&1; then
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

	reset_known_host "${alias}" || return 1
	local hostname
	hostname="$(ssh_config_hostname "${alias}")" || return 1
	if [[ "${hostname}" != "${alias}" ]]; then
		reset_known_host "${hostname}" || return 1
	fi

	return 0
}

# Run a pre-escaped command on PVE_HOST with the shared SSH options.
#
# The command travels on stdin to bash -s, so ssh never sees a
# client-expanded argument.
#
# Inputs:
# - $1: remote command already escaped for bash
#
# Reads environment:
# - PVE_HOST
#
# Returns:
# - status of the remote bash -s
pve_ssh() {
	local remote_cmd="$1"
	build_ssh_args || return 1
	printf '%s\n' "${remote_cmd}" | ssh "${SSH_ARGS[@]}" "${PVE_HOST}" bash -s

	return $?
}

# Run a remote SSH command with explicit TTY and stdin handling.
#
# Inputs:
# - $1: "-t" to force pty allocation, or "" for none
# - $2: "none" adds ssh -n so the client does not steal caller stdin;
#       "inherit" leaves stdin open for tee or a heredoc
# - $3: guest username
# - $4: OpenSSH Host alias
# - $5...: remote command and arguments
#
# Side Effects:
# - Builds GUEST_SSH_ARGS and invokes ssh
#
# Returns:
# - Status of the SSH command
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

# Runs a command over SSH without a TTY.
#
# Inputs:
# - $1: SSH user name
# - $2: SSH host alias
# - $3 and later: remote command and arguments
#
# Returns:
# - Status of the SSH command
remote_ssh() {
	_remote_ssh_impl "" "none" "$@"

	return $?
}

# Runs a command over SSH without a TTY while keeping stdin open for the remote command.
#
# Inputs:
# - $1: SSH user name
# - $2: SSH host alias
# - $3 and later: remote command and arguments
#
# Returns:
# - Status of the SSH command
remote_ssh_stdin() {
	_remote_ssh_impl "" "inherit" "$@"

	return $?
}

# Runs a command over SSH with a TTY. Use only for human-watched output, never for parsed stdout.
#
# Inputs:
# - $1: SSH user name
# - $2: SSH host alias
# - $3 and later: remote command and arguments
#
# Returns:
# - Status of the SSH command
remote_ssh_tty() {
	_remote_ssh_impl "-t" "none" "$@"

	return $?
}

# Runs a command on the guest as GUEST_USER over SSH without a TTY.
#
# Inputs:
# - $@: remote command and arguments
#
# Returns:
# - Status of the SSH command
guest_ssh() {
	remote_ssh "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

# Feed a local file or heredoc to a remote command on the guest.
# Do not use inside a while-read loop that shares the same stdin.
#
# Inputs:
# - $@: remote command and arguments
#
# Returns:
# - Status of the SSH command
guest_ssh_stdin() {
	remote_ssh_stdin "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

# Runs a command on the guest as GUEST_USER over SSH with a TTY.
#
# Inputs:
# - $@: remote command and arguments
#
# Returns:
# - Status of the SSH command
guest_ssh_tty() {
	remote_ssh_tty "${GUEST_USER}" "${GUEST_NAME}" "$@"

	return $?
}

# Runs rsync to a guest host through the guest SSH options.
#
# Inputs:
# - $1: SSH user name
# - $@: rsync arguments
#
# Returns:
# - 0 when rsync succeeds
# - 1 when the SSH arguments cannot be built
# - Nonzero when rsync fails
remote_rsync() {
	local username="$1"
	shift

	build_guest_ssh_args || return 1
	local rsync_shell="ssh"
	local arg escaped
	for arg in "${GUEST_SSH_ARGS[@]}" -l "${username}"; do
		escaped="${arg//\'/\'\\\'\'}"
		rsync_shell+=" '${escaped}'"
	done

	rsync -a -e "${rsync_shell}" "$@"

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "transport.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
