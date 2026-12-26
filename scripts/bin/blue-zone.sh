#!/usr/bin/env bash
#
# blue-zone command line entrypoint.
#

# Print usage text for the blue-zone CLI.
#
# Outputs:
# - Usage text on stdout
#
# Returns:
# - 0 always
usage() {
	cat <<EOF
Usage: $(basename "$0") <command> [args]

Commands:
  guest <pve_host> <vmid> [destroy|--force] [-r|--dry-run]
  guest <pve_host> <vmid> start|stop|restart [-r|--dry-run]   LXC only
  install <pve_host> <vmid> (--forgejo|--frigate)... [--force] [-r|--dry-run]
  backup <pve_host> <vmid> [-r|--dry-run] [PATH...]
  compose <pve_host> <vmid> create|destroy|start|stop|restart [service]
  compose <pve_host> <vmid> logs <service>
  proxmox setup <pve_host> [-r|--dry-run]
  health

Default guest config path: ~/.config/blue-zone/hosts/<pve_host>/guests/<vmid>/config.json.
Default Proxmox node config path: ~/.config/blue-zone/hosts/<pve_host>/proxmox/.
Override the blue-zone root with BLUE_ZONE_HOME. Copy each examples/guests
profile into that guest path and edit.

Global:
  -h, --help    Show this help
EOF

	return 0
}

# Resolves and validates REPO_ROOT when it is not already set.
#
# Side Effects:
# - Sets REPO_ROOT when it is empty
#
# Returns:
# - 0 when REPO_ROOT is a valid repository root
# - 1 otherwise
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

	export REPO_ROOT
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${REPO_ROOT}/scripts/lib/services.sh"

	return 0
}

# Sources one module from the scripts directory.
#
# Inputs:
# - $1: module path relative to scripts
#
# Side Effects:
# - Defines the functions and variables of the sourced module
#
# Returns:
# - 0 when the module is sourced
# - 1 when the module file is missing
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

# Checks the required commands, then sources the module for one command.
#
# Inputs:
# - $1: module file name under scripts
# - $2...: commands that must exist
#
# Returns:
# - 0 when the commands exist and the module loads
# - 1 otherwise
bootstrap_command() {
	local module="$1"
	shift

	require_commands "$@" || return 1
	source_module "${module}"

	return $?
}

# Parses guest arguments, loads the guest config, and runs the requested mode.
#
# Inputs:
# - $@: guest options, Proxmox host alias, VMID, and mode
#
# Returns:
# - 0 when the mode succeeds or help is shown
# - 1 on invalid arguments or failure
_guest() {
	bootstrap_command "guest.sh" jq ssh ssh-keygen tee mktemp || return 1
	DRY_RUN="false"
	local mode=""
	local pve_host=""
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
			if [[ -z "${pve_host}" ]]; then
				pve_host="${1}"
			elif [[ -z "${vmid}" && "${1}" =~ ^[0-9]+$ ]]; then
				vmid="${1}"
			else
				echo "_guest:: unknown argument '${1}'" >&2
				return 1
			fi
			;;
		esac
		shift
	done

	load_guest_config "${pve_host}" "${vmid}" || return 1

	case "${mode}" in
	destroy)
		destroy_guest
		return $?
		;;
	start | stop | restart)
		if [[ "${GUEST_TYPE}" != "lxc" ]]; then
			echo "_guest:: ${mode} is supported for lxc guests only" >&2
			return 1
		fi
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

# Parses install arguments, loads the guest config, and runs the install.
#
# Inputs:
# - $@: install options, Proxmox host alias, VMID, and services
#
# Returns:
# - 0 when the install completes or help is shown
# - 1 on invalid arguments or failure
_install() {
	bootstrap_command "install.sh" jq ssh find || return 1
	DRY_RUN="false"
	FORCE="false"
	SELECTED_PROGRAMS=()
	local pve_host=""
	local vmid=""
	local service=""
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
			if [[ -z "${pve_host}" ]]; then
				pve_host="${1}"
			elif [[ -z "${vmid}" && "${1}" =~ ^[0-9]+$ ]]; then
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
	load_guest_config "${pve_host}" "${vmid}" || return 1
	run_install

	return $?
}

# Parses backup arguments, loads the guest config, and runs the backup.
#
# Inputs:
# - $@: backup options, Proxmox host alias, VMID, and paths
#
# Returns:
# - 0 when the backup completes or help is shown
# - 1 on invalid arguments or failure
_backup() {
	bootstrap_command "backup.sh" jq rsync ssh date mktemp mkdir mv find || return 1
	DRY_RUN="false"
	SELECTED_PATHS=()
	local pve_host=""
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
			if [[ -z "${pve_host}" ]]; then
				pve_host="${1}"
			elif [[ -z "${vmid}" ]]; then
				vmid="${1}"
			else
				SELECTED_PATHS+=("${1}")
			fi
			;;
		esac
		shift
	done

	load_guest_config "${pve_host}" "${vmid}" || return 1
	if [[ -z "${BACKUPS_DIR:-}" ]]; then
		BACKUPS_DIR="$(default_backups_dir "${pve_host}")" || return 1
	fi
	validate_absolute_path "backups directory" "${BACKUPS_DIR}" || return 1
	export BACKUPS_DIR
	if [[ "${GUEST_TYPE}" == "opnsense" ]] && [[ "${DRY_RUN}" != "true" ]]; then
		require_commands curl age || return 1
	fi
	run_backup

	return $?
}

# Runs one compose action for a guest after checking the arguments.
#
# Inputs:
# - $1: OpenSSH Host alias for the Proxmox node
# - $2: VMID
# - $3: compose action
# - $4: optional service name
#
# Returns:
# - 0 when the action succeeds
# - 1 on invalid arguments or failure
_compose() {
	bootstrap_command "compose.sh" jq ssh || return 1
	local pve_host="${1:-}"
	local vmid="${2:-}"
	local action="${3:-}"
	local service="${4:-}"

	if [[ $# -gt 4 ]]; then
		echo "_compose:: too many arguments" >&2
		return 1
	fi
	load_guest_config "${pve_host}" "${vmid}" || return 1
	run_compose "${action}" "${service}"

	return $?
}

# Runs one Proxmox action, or prints usage when no action is given.
#
# Inputs:
# - $1: action name
# - $2...: arguments passed to the action
#
# Returns:
# - 0 when the action succeeds or usage is shown
# - 1 for an unknown action or failure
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

# Runs health checks for configured running LXC and OPNsense guests.
#
# Returns:
# - 0 when there is nothing to check or every check passes
# - 1 on failure
_health() {
	bootstrap_command "health.sh" jq ssh || return 1
	if [[ $# -gt 0 ]]; then
		echo "_health:: unexpected argument '${1}'" >&2
		return 1
	fi
	run_health

	return $?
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
	health)
		_health "$@"
		;;
	home)
		blue_zone_home || return 1
		printf '\n'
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
