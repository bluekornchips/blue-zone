#!/usr/bin/env bash
#
# blue-zone command line entrypoint.
#

usage() {
	cat <<EOF
Usage: $(basename "$0") <command> [args]

Commands:
  guest <vmid> [start|stop|restart|destroy|--force] [-r|--dry-run]
	install <vmid> [--forgejo] [--frigate] [--force] [-r|--dry-run]
  backup <vmid> [-r|--dry-run] [PATH...]
  compose <vmid> create|destroy|start|stop|restart [service]
  compose <vmid> logs <service>
  proxmox setup <pve_host> [-r|--dry-run]

Guest config is read from ~/.config/blue-zone/guests/<vmid>/config.json.
Proxmox node config is read from ~/.config/blue-zone/proxmox/.
Copy examples/ into ~/.config/blue-zone and edit.

Global:
  -h, --help    Show this help
EOF

	return 0
}

load_repo() {
	if [[ -z "${REPO_ROOT:-}" ]]; then
		local entry_dir
		entry_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)" || {
			echo "load_repo:: failed to resolve entrypoint directory" >&2
			return 1
		}
		REPO_ROOT="$(cd "${entry_dir}/../.." && pwd -P)" || {
			echo "load_repo:: failed to resolve repository root" >&2
			return 1
		}
	fi
	if [[ ! -f "${REPO_ROOT}/scripts/lib/common.sh" ]]; then
		echo "load_repo:: invalid repository root ${REPO_ROOT}" >&2
		return 1
	fi

	GIT_ROOT="${REPO_ROOT}"
	export REPO_ROOT GIT_ROOT
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${REPO_ROOT}/scripts/lib/services.sh"

	return 0
}

source_module() {
	local module="$1"
	local path="${REPO_ROOT}/scripts/${module}"

	if [[ ! -f "${path}" ]]; then
		echo "source_module:: missing ${path}" >&2
		return 1
	fi
	source "${path}"

	return 0
}

bootstrap_command() {
	local module="$1"
	shift

	require_commands "$@" || return 1
	source_module "${module}"

	return $?
}

_guest() {
	bootstrap_command "guest.sh" jq ssh ssh-keygen tee mktemp || return 1
	DRY_RUN="false"
	local mode=""
	local vmid=""

	while [[ $# -gt 0 ]]; do
		case "${1}" in
		-h | --help)
			usage
			return 0
			;;
		-r | --dry-run)
			DRY_RUN="true"
			;;
		destroy | start | stop | restart)
			if [[ -n "${mode}" ]]; then
				echo "_guest:: cannot combine '${mode}' and '${1}'" >&2
				return 1
			fi
			mode="${1}"
			;;
		--force)
			if [[ -n "${mode}" ]]; then
				echo "_guest:: cannot combine '${mode}' and '${1}'" >&2
				return 1
			fi
			mode="--force"
			;;
		-*)
			echo "_guest:: unknown option '${1}'" >&2
			return 1
			;;
		*)
			if [[ -z "${vmid}" && "${1}" =~ ^[0-9]+$ ]]; then
				vmid="${1}"
			else
				echo "_guest:: unknown argument '${1}'" >&2
				return 1
			fi
			;;
		esac
		shift
	done

	require_guest_and_load "_guest" "${vmid}" || return 1

	case "${mode}" in
	destroy)
		destroy_guest
		return $?
		;;
	start | stop | restart)
		guest_type_call power "${mode}"
		return $?
		;;
	--force)
		guest_force_preflight || return 1
		echo "_guest:: --force; destroy configured VMID ${GUEST_VMID} first, ignore name"
		if ! destroy_guest true; then
			echo "_guest:: --force; destroy failed, refusing to provision" >&2
			return 1
		fi
		;;
	esac
	run_guest

	return $?
}

_install() {
	bootstrap_command "install.sh" jq ssh find || return 1
	DRY_RUN="false"
	FORCE="false"
	SELECTED_PROGRAMS=()
	local vmid=""
	local service

	while [[ $# -gt 0 ]]; do
		case "${1}" in
		-h | --help)
			usage
			return 0
			;;
		-r | --dry-run)
			DRY_RUN="true"
			;;
		--force)
			FORCE="true"
			;;
		--*)
			service="${1#--}"
			if ! is_install_service "${service}"; then
				echo "_install:: unknown service '${service}'; supported: ${SUPPORTED_INSTALL_SERVICES[*]}" >&2
				return 1
			fi
			SELECTED_PROGRAMS+=("${service}")
			;;
		-*)
			echo "_install:: unknown option '${1}'" >&2
			return 1
			;;
		*)
			if [[ -z "${vmid}" && "${1}" =~ ^[0-9]+$ ]]; then
				vmid="${1}"
			else
				echo "_install:: unknown argument '${1}'" >&2
				return 1
			fi
			;;
		esac
		shift
	done

	export FORCE
	require_guest_and_load "_install" "${vmid}" || return 1
	run_install

	return $?
}

_backup() {
	bootstrap_command "backup.sh" jq rsync ssh date mktemp mkdir mv find || return 1
	DRY_RUN="false"
	SELECTED_PATHS=()
	local vmid=""

	while [[ $# -gt 0 ]]; do
		case "${1}" in
		-h | --help)
			usage
			return 0
			;;
		-r | --dry-run)
			DRY_RUN="true"
			;;
		--)
			shift
			SELECTED_PATHS+=("$@")
			break
			;;
		-*)
			echo "_backup:: unknown option '${1}'" >&2
			return 1
			;;
		*)
			if [[ -z "${vmid}" ]]; then
				vmid="${1}"
			else
				SELECTED_PATHS+=("${1}")
			fi
			;;
		esac
		shift
	done

	require_guest_and_load "_backup" "${vmid}" || return 1
	if [[ -z "${BACKUPS_DIR:-}" ]]; then
		BACKUPS_DIR="$(default_backups_dir)" || return 1
	fi
	validate_absolute_path "backups directory" "${BACKUPS_DIR}" || return 1
	export BACKUPS_DIR
	if [[ "${GUEST_TYPE}" == "opnsense" ]] && [[ "${DRY_RUN}" != "true" ]]; then
		require_commands curl age sha256sum || return 1
	fi
	run_backup

	return $?
}

_compose() {
	bootstrap_command "compose.sh" jq ssh || return 1
	local vmid="${1:-}"
	local action="${2:-}"
	local service="${3:-}"

	if [[ $# -gt 3 ]]; then
		echo "_compose:: too many arguments" >&2
		return 1
	fi
	require_guest_and_load "_compose" "${vmid}" || return 1
	run_compose "${action}" "${service}"

	return $?
}

_proxmox() {
	bootstrap_command "proxmox.sh" jq ssh || return 1
	local action="${1:-}"
	shift || true

	case "${action}" in
	-h | --help | "")
		usage
		return 0
		;;
	setup)
		proxmox_setup "$@"
		return $?
		;;
	*)
		echo "_proxmox:: unknown action '${action}'" >&2
		return 1
		;;
	esac
}

main() {
	load_repo || return 1
	if [[ $# -eq 0 ]]; then
		usage >&2
		return 1
	fi

	local command="$1"
	shift
	case "${command}" in
	-h | --help)
		usage
		;;
	guest)
		_guest "$@"
		;;
	install)
		_install "$@"
		;;
	backup)
		_backup "$@"
		;;
	compose)
		_compose "$@"
		;;
	proxmox)
		_proxmox "$@"
		;;
	*)
		echo "main:: unknown command '${command}'" >&2
		usage >&2
		return 1
		;;
	esac
	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
