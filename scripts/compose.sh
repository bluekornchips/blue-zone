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

# Runs a Compose action for all staged services or for one service.
#
# Inputs:
# - $1: action, one of create, destroy, start, stop, restart, or logs
# - $2: optional service name
#
# Side Effects:
# - Runs Compose for the selected services
#
# Returns:
# - 0 when the action succeeds
# - 1 when the action or service is invalid or Compose fails
run_compose() {
	local action="$1"
	local service="${2:-}"

	if [[ -n "${service}" ]] && ! is_install_service "${service}"; then
		echo "run_compose:: unsupported service '${service}'" >&2
		return 1
	fi

	if [[ "${action}" == "logs" ]]; then
		if [[ -z "${service}" ]]; then
			echo "run_compose:: logs requires a service" >&2
			return 1
		fi
		_compose_service_cmd "${service}" logs --follow || return 1
		return 0
	fi

	# Map each action to Compose args once. stop and restart keep containers,
	# preserving first-boot state and log history.
	local compose_args=()
	case "${action}" in
	create)
		compose_args=(up -d)
		if [[ -n "${service}" ]]; then
			compose_args+=("${service}")
		fi
		;;
	destroy)
		compose_args=(down)
		;;
	start)
		compose_args=(start)
		if [[ -n "${service}" ]]; then
			compose_args+=("${service}")
		fi
		;;
	stop)
		compose_args=(stop)
		;;
	restart)
		compose_args=(restart)
		if [[ -n "${service}" ]]; then
			compose_args+=("${service}")
		fi
		;;
	*)
		echo "run_compose:: action must be create, destroy, start, stop, restart, or logs" >&2
		return 1
		;;
	esac

	local services=()
	if [[ -n "${service}" ]]; then
		services=("${service}")
	else
		local staged
		while IFS= read -r staged; do
			[[ -n "${staged}" ]] || continue
			services+=("${staged}")
		done < <(guest_staged_install_services "${GUEST_VMID}") || return 1
		if [[ "${#services[@]}" -eq 0 ]]; then
			echo "run_compose:: no staged services for VMID ${GUEST_VMID}; pass a service name" >&2
			return 1
		fi
	fi

	local name
	for name in "${services[@]}"; do
		_compose_service_cmd "${name}" "${compose_args[@]}" || return 1
	done

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "compose.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
