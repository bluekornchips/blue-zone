#!/usr/bin/env bash
#
# Run Docker Compose commands on a configured guest.
#

compose_files_for() {
	local service="$1"
	local name

	if [[ -n "${service}" ]]; then
		service_compose_path "${service}"
		return 0
	fi
	for name in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
		service_compose_path "${name}"
	done

	return 0
}

run_compose() {
	local action="$1"
	local service="${2:-}"

	if [[ -n "${service}" ]] && ! is_install_service "${service}"; then
		echo "run_compose:: unsupported service '${service}'" >&2
		return 1
	fi

	local compose_args=()
	local file
	while IFS= read -r file; do
		compose_args+=(-f "${file}")
	done < <(compose_files_for "${service}")

	case "${action}" in
	up)
		local up_args=(docker compose "${compose_args[@]}" up -d)
		[[ -n "${service}" ]] && up_args+=("${service}")
		guest_ssh "${up_args[@]}"
		;;
	down)
		if [[ -n "${service}" ]]; then
			echo "run_compose:: down does not accept a service" >&2
			return 1
		fi
		guest_ssh docker compose "${compose_args[@]}" down
		;;
	logs)
		local log_args=(docker compose "${compose_args[@]}" logs --follow)
		[[ -n "${service}" ]] && log_args+=("${service}")
		guest_ssh "${log_args[@]}"
		;;
	*)
		echo "run_compose:: action must be up, down, or logs" >&2
		return 1
		;;
	esac

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "compose.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
