#!/usr/bin/env bash
#
# Service registry for install and compose.
#

source "${BASH_SOURCE%/*}/../../config/default-values.sh"

SUPPORTED_INSTALL_SERVICES=(forgejo frigate tailscale)
SERVICE_STAGING_DIR="${SERVICE_STAGING_DIR:-${DEFAULT_SERVICE_STAGING_DIR}}"

list_install_services() {
	local service
	for service in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
		printf '%s\n' "${service}"
	done

	return 0
}

is_install_service() {
	local name="$1"
	local service
	for service in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
		if [[ "${service}" == "${name}" ]]; then
			return 0
		fi
	done

	return 1
}

service_compose_path() {
	local name="$1"

	printf '%s/%s/docker-compose.yaml\n' "${SERVICE_STAGING_DIR}" "${name}"

	return 0
}

# Load one service's install metadata into caller arrays.
#
# Sets:
# - _svc_assets: checkout-relative tracked files
# - _svc_dirs: guest directories to create
# - _svc_files: rows as source|destination or source|destination|hook
_service_load() {
	local name="$1"
	local root="config/service/${name}"
	local data="/opt/blue-zone/data/${name}"
	local compose_dest

	if ! is_install_service "${name}"; then
		echo "_service_load:: unsupported service '${name}'" >&2
		return 1
	fi

	compose_dest="$(service_compose_path "${name}")" || return 1
	_svc_assets=("${root}/docker-compose.yaml")
	_svc_dirs=("${data}")
	_svc_files=("${root}/docker-compose.yaml|${compose_dest}")

	case "${name}" in
	frigate)
		_svc_assets+=("${root}/config.yaml")
		_svc_dirs=("${data}/config" "${data}/media" "${data}")
		_svc_files+=("${root}/config.yaml|${data}/config/config.yaml")
		;;
	tailscale)
		_svc_assets+=("${root}/99-blue-zone-tailscale.conf")
		_svc_dirs+=("/etc/sysctl.d")
		_svc_files+=("${root}/99-blue-zone-tailscale.conf|${DEFAULT_TAILSCALE_SYSCTL_PATH}|sysctl")
		;;
	esac

	return 0
}

_service_print_lines() {
	local line
	for line in "$@"; do
		printf '%s\n' "${line}"
	done

	return 0
}

service_tracked_assets() {
	local name="$1"
	_service_load "${name}" || return 1
	_service_print_lines "${_svc_assets[@]}"

	return 0
}

service_guest_dirs() {
	local name="$1"
	_service_load "${name}" || return 1
	_service_print_lines "${_svc_dirs[@]}"

	return 0
}

service_install_files() {
	local name="$1"
	_service_load "${name}" || return 1
	_service_print_lines "${_svc_files[@]}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "services.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
