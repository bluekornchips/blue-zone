#!/usr/bin/env bash
#
# Run Docker Compose commands on a configured guest.
#

# Run docker compose for one staged service with that service's project directory.
#
# Inputs:
# - $1: install service name
# - remaining args: docker compose arguments after the file selection
#
# Returns:
# - status from guest_ssh / docker compose
_compose_service_cmd() {
	local service="$1"
	shift

	local compose_file
	compose_file="$(service_compose_path "${service}")" || return 1
	local project_dir
	project_dir="$(dirname "${compose_file}")"

	# guest_ssh_tty forces a pty so pull/extract progress redraws on one line
	# in a real terminal instead of flooding it with one line per update.
	guest_ssh_tty docker compose \
		--project-directory "${project_dir}" \
		-f "${compose_file}" \
		"$@"

	return $?
}

run_compose() {
	local action="$1"
	local service="${2:-}"

	if [[ -n "${service}" ]] && ! is_install_service "${service}"; then
		echo "run_compose:: unsupported service '${service}'" >&2
		return 1
	fi

	local name
	case "${action}" in
	create)
		if [[ -n "${service}" ]]; then
			_compose_service_cmd "${service}" up -d "${service}" || return 1
		else
			for name in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
				_compose_service_cmd "${name}" up -d || return 1
			done
		fi
		;;
	destroy)
		if [[ -n "${service}" ]]; then
			_compose_service_cmd "${service}" down || return 1
		else
			for name in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
				_compose_service_cmd "${name}" down || return 1
			done
		fi
		;;
	start)
		if [[ -n "${service}" ]]; then
			_compose_service_cmd "${service}" start "${service}" || return 1
		else
			for name in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
				_compose_service_cmd "${name}" start || return 1
			done
		fi
		;;
	stop)
		# Keeps the container instead of removing it, so a later start or
		# create reuses it rather than creating a new one. Keeps first-boot
		# state that only prints once, such as Frigate's generated admin
		# password, and keeps prior `docker compose logs` history.
		if [[ -n "${service}" ]]; then
			_compose_service_cmd "${service}" stop || return 1
		else
			for name in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
				_compose_service_cmd "${name}" stop || return 1
			done
		fi
		;;
	logs)
		if [[ -z "${service}" ]]; then
			echo "run_compose:: logs requires a service" >&2
			return 1
		fi
		_compose_service_cmd "${service}" logs --follow || return 1
		;;
	*)
		echo "run_compose:: action must be create, destroy, start, stop, or logs" >&2
		return 1
		;;
	esac

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "compose.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
