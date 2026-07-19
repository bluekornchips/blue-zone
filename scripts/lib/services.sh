#!/usr/bin/env bash
#
# Service names supported by install and compose.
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

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "services.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
