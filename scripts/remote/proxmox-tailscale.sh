#!/usr/bin/env bash
#
# Install Tailscale on a Proxmox node and bring it up.
# Runs on the node via run-script. Sources SECRETS_FILE then deletes it.
#

APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
APT_OPTS=(-o "DPkg::Lock::Timeout=180")

# Checks that a named variable is set and not empty.
#
# Inputs:
# - $1: variable name
#
# Side Effects:
# - Writes a missing variable message to stderr
#
# Returns:
# - 0 when the variable is set
# - 1 otherwise
require_var() {
	local name="$1"

	if [[ -z "${!name:-}" ]]; then
		echo "proxmox-tailscale:: ${name} is required" >&2
		return 1
	fi

	return 0
}

# Load SECRETS_FILE into the environment and remove the file.
#
# Reads environment:
# - SECRETS_FILE
#
# Side Effects:
# - Exports variables from SECRETS_FILE and removes SECRETS_FILE
#
# Returns:
# - 0 when SECRETS_FILE is loaded and removed
# - 1 otherwise
load_secrets() {
	if [[ -z "${SECRETS_FILE:-}" || ! -f "${SECRETS_FILE}" ]]; then
		echo "proxmox-tailscale:: SECRETS_FILE is required" >&2
		return 1
	fi

	trap 'rm -f "${SECRETS_FILE}"' EXIT
	set -a
	# shellcheck disable=SC1090
	source "${SECRETS_FILE}" || {
		set +a
		echo "proxmox-tailscale:: failed to load ${SECRETS_FILE}" >&2
		return 1
	}
	set +a
	rm -f "${SECRETS_FILE}"
	trap - EXIT

	return 0
}

# Install Tailscale from its apt repository and enable tailscaled unless it is already active.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, OS_RELEASE_FILE
#
# Side Effects:
# - Writes the apt keyring and tailscale.list
# - Installs the tailscale package and enables tailscaled
#
# Returns:
# - 0 on success or when Tailscale is already active
# - 1 on failure
install_tailscale() {
	if command -v tailscale >/dev/null 2>&1 && systemctl is-active --quiet tailscaled; then
		echo "proxmox-tailscale:: Tailscale already installed"
		return 0
	fi

	# shellcheck disable=SC1090
	. "${OS_RELEASE_FILE}" || return 1
	if [[ ! "${VERSION_CODENAME:-}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "proxmox-tailscale:: invalid VERSION_CODENAME in ${OS_RELEASE_FILE}" >&2
		return 1
	fi

	echo "proxmox-tailscale:: install Tailscale package"
	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y ca-certificates curl || return 1
	install -m 0755 -d "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}" || return 1

	local key_temp
	key_temp="$(mktemp "${APT_KEYRINGS_DIR}/tailscale.asc.XXXXXX")" || return 1
	trap 'rm -f "${key_temp}"' EXIT
	curl -fsSL "https://pkgs.tailscale.com/stable/debian/${VERSION_CODENAME}.noarmor.gpg" \
		-o "${key_temp}" || return 1
	chmod 0644 "${key_temp}" || return 1
	mv "${key_temp}" "${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg" || return 1
	trap - EXIT

	local list_temp
	list_temp="$(mktemp "${APT_SOURCES_DIR}/tailscale.list.XXXXXX")" || return 1
	if ! cat >"${list_temp}" <<SRC
deb [signed-by=${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian ${VERSION_CODENAME} main
SRC
	then
		rm -f "${list_temp}"
		return 1
	fi

	mv -f "${list_temp}" "${APT_SOURCES_DIR}/tailscale.list" || {
		rm -f "${list_temp}"
		return 1
	}

	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y tailscale || return 1
	systemctl enable --now tailscaled || return 1

	return 0
}

# Bring Tailscale up with the auth key from a mktemp file, so the key never reaches argv.
#
# Reads environment:
# - TS_AUTHKEY, TS_EXTRA_ARGS
#
# Side Effects:
# - Writes the key to a temp file and removes it before returning
# - Runs tailscale up
#
# Returns:
# - 0 when tailscale up succeeds
# - 1 when the key file cannot be written or tailscale up fails
bring_up_tailscale() {
	local authkey_file
	authkey_file="$(mktemp)" || return 1
	printf '%s\n' "${TS_AUTHKEY}" >"${authkey_file}" || {
		rm -f "${authkey_file}"
		return 1
	}

	local up_args=(--auth-key="file:${authkey_file}" --accept-routes=false)

	if [[ -n "${TS_EXTRA_ARGS:-}" ]]; then
		# Intentional split of operator-supplied args.
		# shellcheck disable=SC2206
		local extra=(${TS_EXTRA_ARGS})
		up_args+=("${extra[@]}")
	fi

	echo "proxmox-tailscale:: tailscale up"
	local status=0
	tailscale up "${up_args[@]}" || status=$?
	rm -f "${authkey_file}"

	return "${status}"
}

main() {
	if [[ "${EUID}" -ne 0 ]]; then
		echo "proxmox-tailscale:: must run as root" >&2
		return 1
	fi

	load_secrets || return 1
	require_var TS_AUTHKEY || return 1
	if [[ "${TS_AUTHKEY}" == "CHANGEME" ]]; then
		echo "proxmox-tailscale:: set a real TS_AUTHKEY in proxmox/secrets.env" >&2
		return 1
	fi
	install_tailscale || return 1
	bring_up_tailscale || return 1
	echo "proxmox-tailscale:: ready"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
