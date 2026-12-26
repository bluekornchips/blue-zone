#!/usr/bin/env bash
#
# Install Docker CE from Docker's Debian repository.
#

APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-${DEFAULT_OS_RELEASE_FILE}}"
APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS:-${DEFAULT_APT_LOCK_WAIT_SECONDS}}"
APT_OPTS=(-o "DPkg::Lock::Timeout=${APT_LOCK_WAIT_SECONDS}")

main() {
	if dpkg -s docker-ce >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
		return 0
	fi

	# shellcheck disable=SC1090
	. "${OS_RELEASE_FILE}" || return 1
	if [[ ! "${VERSION_CODENAME:-}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "docker.sh:: invalid VERSION_CODENAME in ${OS_RELEASE_FILE}" >&2
		return 1
	fi
	local architecture
	architecture="$(dpkg --print-architecture)" || return 1
	if [[ ! "${architecture}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "docker.sh:: invalid package architecture" >&2
		return 1
	fi

	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y ca-certificates curl || return 1
	install -m 0755 -d "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}" || return 1

	local key_temp
	key_temp="$(mktemp "${APT_KEYRINGS_DIR}/docker.asc.XXXXXX")" || return 1
	trap 'rm -f "${key_temp}"' EXIT
	curl -fsSL "https://download.docker.com/linux/debian/gpg" -o "${key_temp}" || return 1
	chmod 0644 "${key_temp}" || return 1
	mv "${key_temp}" "${APT_KEYRINGS_DIR}/docker.asc" || return 1
	trap - EXIT

	local sources_temp
	sources_temp="$(mktemp "${APT_SOURCES_DIR}/docker.sources.XXXXXX")" || return 1
	if ! cat >"${sources_temp}" <<SRC
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: ${architecture}
Signed-By: ${APT_KEYRINGS_DIR}/docker.asc
SRC
	then
		rm -f "${sources_temp}"
		return 1
	fi

	mv -f "${sources_temp}" "${APT_SOURCES_DIR}/docker.sources" || {
		rm -f "${sources_temp}"
		return 1
	}

	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y \
		docker-ce \
		docker-ce-cli \
		containerd.io \
		docker-buildx-plugin \
		docker-compose-plugin || return 1
	systemctl enable --now docker || return 1
	docker compose version >/dev/null || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
