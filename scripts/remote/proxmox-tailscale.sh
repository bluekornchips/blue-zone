#!/usr/bin/env bash
#
# Install Tailscale on a Proxmox node and bring it up.
# Runs on the node via run-script. Sources SECRETS_FILE then deletes it.
#

APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
APT_OPTS=(-o "DPkg::Lock::Timeout=180")

require_var() {
	local name="$1"

	if [[ -z "${!name:-}" ]]; then
		echo "proxmox-tailscale:: ${name} is required" >&2
		return 1
	fi

	return 0
}

# Load SECRETS_FILE into the environment and remove the file.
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

install_tailscale() {
	if command -v tailscale >/dev/null 2>&1 && systemctl is-active --quiet tailscaled; then
		echo "proxmox-tailscale:: Tailscale already installed"
		return 0
	fi

	. "${OS_RELEASE_FILE}"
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

	cat >"${APT_SOURCES_DIR}/tailscale.list" <<SRC
deb [signed-by=${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian ${VERSION_CODENAME} main
SRC

	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y tailscale || return 1
	systemctl enable --now tailscaled || return 1

	return 0
}

bring_up_tailscale() {
	local up_args=(--auth-key="${TS_AUTHKEY}" --accept-routes=false)

	if [[ -n "${TS_EXTRA_ARGS:-}" ]]; then
		# Intentional split of operator-supplied args.
		# shellcheck disable=SC2206
		local extra=(${TS_EXTRA_ARGS})
		up_args+=("${extra[@]}")
	fi

	echo "proxmox-tailscale:: tailscale up"
	tailscale up "${up_args[@]}" || return 1

	return 0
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
