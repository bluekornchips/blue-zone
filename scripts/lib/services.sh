#!/usr/bin/env bash
#
# Service registry for install and compose.
#

source "${BASH_SOURCE%/*}/../../config/defaults.sh"

SUPPORTED_INSTALL_SERVICES=(forgejo frigate)
SERVICE_STAGING_DIR="${SERVICE_STAGING_DIR:-${DEFAULT_SERVICE_STAGING_DIR}}"

# Checks that a name is one of the supported install services.
#
# Inputs:
# - $1: service name
#
# Returns:
# - 0 when the service is supported
# - 1 otherwise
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

# Prints the staged compose file path for one service.
#
# Inputs:
# - $1: service name
#
# Outputs:
# - Compose file path on stdout
#
# Returns:
# - 0 always
service_compose_path() {
	local name="$1"

	printf '%s/%s/docker-compose.yaml\n' "${SERVICE_STAGING_DIR}" "${name}"

	return 0
}

# List install services staged under the guest home tree.
#
# Inputs:
# - $1: guest VMID
#
# Reads environment:
# - PVE_HOST: Proxmox Host alias used to resolve the guest directory
#
# Outputs:
# - one service name per line
#
# Returns:
# - 0 when at least one staged service is found
# - 1 when the guest dir is missing or no install service is staged
guest_staged_install_services() {
	local vmid="$1"
	local found=0

	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${vmid}")" || return 1
	local service
	for service in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
		if [[ -d "${guest_root}/${service}" ]]; then
			printf '%s\n' "${service}"
			found=1
		fi
	done
	if [[ "${found}" -eq 0 ]]; then
		echo "guest_staged_install_services:: no staged services under ${guest_root}" >&2
		return 1
	fi

	return 0
}

# Load one service's install metadata into caller arrays.
#
# Inputs:
# - $1: service name
#
# Side Effects:
# - Sets _svc_assets, _svc_dirs, and _svc_files
#
# Returns:
# - 0 when the service metadata is loaded
# - 1 when the service is unsupported
_service_load() {
	local name="$1"
	local root="config/service/${name}"
	local data="/opt/blue-zone/data/${name}"

	if ! is_install_service "${name}"; then
		echo "_service_load:: unsupported service '${name}'" >&2
		return 1
	fi

	local compose_dest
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
	esac

	return 0
}

# Prints each argument on its own line.
#
# Inputs:
# - $@: values to print
#
# Outputs:
# - One value per line on stdout
#
# Returns:
# - 0 always
_service_print_lines() {
	local line
	for line in "$@"; do
		printf '%s\n' "${line}"
	done

	return 0
}

# Prints the tracked asset paths for one service.
#
# Inputs:
# - $1: service name
#
# Outputs:
# - Asset paths on stdout, one per line
#
# Returns:
# - 0 when the service loads
# - 1 when the service cannot be loaded
service_tracked_assets() {
	local name="$1"
	_service_load "${name}" || return 1
	_service_print_lines "${_svc_assets[@]}"

	return 0
}

# Prints the guest directories for one service.
#
# Inputs:
# - $1: service name
#
# Outputs:
# - Guest directories on stdout, one per line
#
# Returns:
# - 0 when the service loads
# - 1 when the service cannot be loaded
service_guest_dirs() {
	local name="$1"
	_service_load "${name}" || return 1
	_service_print_lines "${_svc_dirs[@]}"

	return 0
}

# Prints the install file rows for one service.
#
# Inputs:
# - $1: service name
#
# Outputs:
# - Install file rows on stdout, one per line
#
# Returns:
# - 0 when the service loads
# - 1 when the service cannot be loaded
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
