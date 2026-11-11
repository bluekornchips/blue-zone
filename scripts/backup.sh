#!/usr/bin/env bash
#
# Copy configured guest paths and selected local paths into a staged backup.
# Optional providers load from scripts/guests/<provider>/backup.sh.
#

# Populated by the CLI before run_backup. Default empty for library consumers.
SELECTED_PATHS=()

# Prints the backup provider named in the backup config, defaulting to paths.
#
# Outputs:
# - Provider name on stdout
#
# Returns:
# - 0 when the provider is printed
# - 1 when the config is missing or the provider is not a string
backup_provider() {
	local target
	target="$(backup_config_path)" || return 1

	if [[ ! -f "${target}" ]]; then
		echo "backup_provider:: missing ${target}" >&2
		return 1
	fi
	jq -er '(.provider // "paths") | select(type == "string")' "${target}"

	return $?
}

# Load scripts/guests/<provider>/backup.sh when a provider hook is needed.
#
# Inputs:
# - $1: provider name from backup-paths.json
#
# Side Effects:
# - Sources the provider module once when present
#
# Returns:
# - 0 when provider is paths, or a hook is available after load
# - 1 when provider is unknown and no module defines the hook
backup_ensure_provider() {
	local provider="$1"
	local hook="backup_provider_${provider}"

	if [[ "${provider}" == "paths" ]]; then
		return 0
	fi
	if declare -F "${hook}" >/dev/null 2>&1; then
		return 0
	fi
	local module="${REPO_ROOT}/scripts/guests/${provider}/backup.sh"
	if [[ -f "${module}" ]]; then
		# shellcheck disable=SC1090
		source "${module}" || return 1
	fi
	if ! declare -F "${hook}" >/dev/null 2>&1; then
		echo "backup_ensure_provider:: unsupported provider '${provider}'" >&2
		return 1
	fi

	return 0
}

# Prints each validated backup path from the backup config, one per line.
#
# Outputs:
# - Backup paths on stdout
#
# Returns:
# - 0 when the config is readable and every path is valid
# - 1 when the config is missing, malformed, or holds an invalid path
list_config_paths() {
	local target
	target="$(backup_config_path)" || return 1

	if [[ ! -f "${target}" ]]; then
		echo "list_config_paths:: missing ${target}" >&2
		return 1
	fi
	if ! jq -e 'type == "object" and (.paths | type == "array") and
		all(.paths[]; type == "string")' "${target}" >/dev/null; then
		echo "list_config_paths:: invalid backup path schema in ${target}" >&2
		return 1
	fi

	local path
	while IFS= read -r path; do
		[[ -n "${path}" ]] || continue
		validate_backup_path "configured backup path" "${path}" || return 1
		printf '%s\n' "${path}"
	done < <(jq -r '.paths[]' "${target}")

	return 0
}

# Checks that every selected backup path is valid and exists locally.
#
# Returns:
# - 0 when every selected path is valid and present
# - 1 otherwise
validate_selected_paths() {
	local path
	for path in "${SELECTED_PATHS[@]}"; do
		validate_backup_path "selected backup path" "${path}" || return 1
		if [[ ! -e "${path}" ]]; then
			echo "validate_selected_paths:: missing: ${path}" >&2
			return 1
		fi
	done

	return 0
}

# Checks that a destination path stays inside the staging root.
#
# Inputs:
# - $1: staging root
# - $2: destination path
#
# Returns:
# - 0 when the destination is inside the staging root
# - 1 when it escapes the staging root
require_contained_destination() {
	local root="$1"
	local destination="$2"

	case "${destination}/" in
	"${root}/"*)
		return 0
		;;
	*)
		echo "require_contained_destination:: destination escapes staging directory" >&2
		return 1
		;;
	esac
}

# Pulls one remote path from a guest into the staging tree.
#
# Inputs:
# - $1: guest host
# - $2: remote path
# - $3: staging root
#
# Side Effects:
# - Creates the staged destination directory and copies files into it over rsync
#
# Returns:
# - 0 when the copy succeeds
# - 1 when a check or the copy fails
pull_remote_path() {
	local host="$1"
	local remote_path="$2"
	local staging_root="$3"
	local remote_dir
	remote_dir="$(dirname "${remote_path}")" || return 1
	local destination="${staging_root}/remote/${host}${remote_dir}"

	require_contained_destination "${staging_root}" "${destination}" || return 1
	mkdir -p "${destination}" || return 1
	echo "pull_remote_path:: ${host}:${remote_path} -> staged remote tree"
	remote_rsync "${GUEST_USER}" "${host}:${remote_path}" "${destination}/"

	return $?
}

# Copies one local path into the staging tree.
#
# Inputs:
# - $1: local path
# - $2: staging root
#
# Side Effects:
# - Creates the staged destination directory and copies the path into it with rsync
#
# Returns:
# - 0 when the copy succeeds
# - 1 when a check or the copy fails
copy_selected_path() {
	local path="$1"
	local staging_root="$2"
	local local_dir
	local_dir="$(dirname "${path}")" || return 1
	local destination="${staging_root}/local${local_dir}"

	require_contained_destination "${staging_root}" "${destination}" || return 1
	mkdir -p "${destination}" || return 1
	echo "copy_selected_path:: ${path} -> staged local tree"
	rsync -a -- "${path}" "${destination}/"

	return $?
}

# Writes the JSON manifest that lists the sources of one backup run.
#
# Inputs:
# - $1: manifest file path
# - $2: epoch time
# - $3: provider name
# - $4: count of remote paths
# - Remaining arguments: the remote paths followed by the local paths
#
# Side Effects:
# - Writes the manifest file
#
# Returns:
# - 0 when the manifest is written
# - 1 when jq fails
write_backup_manifest() {
	local manifest="$1"
	local epoch="$2"
	local provider="$3"
	shift 3
	local remote_count="$1"
	shift
	local remote_paths=("${@:1:${remote_count}}")
	shift "${remote_count}"
	local selected_paths=("$@")

	local remote_json
	remote_json="$(printf '%s\n' "${remote_paths[@]}" | jq -R -s 'split("\n")[:-1]')" || return 1
	local local_json
	local_json="$(printf '%s\n' "${selected_paths[@]}" | jq -R -s 'split("\n")[:-1]')" || return 1

	jq -n \
		--argjson epoch "${epoch}" \
		--arg guest "${GUEST_NAME}" \
		--arg type "${GUEST_TYPE:-debian}" \
		--arg provider "${provider}" \
		--argjson remote "${remote_json}" \
		--argjson local "${local_json}" \
		'{
			epoch: $epoch,
			guest: $guest,
			type: $type,
			provider: $provider,
			sources: {remote: $remote, local: $local}
		}' \
		>"${manifest}"

	return $?
}

# Removes a backup staging directory when it exists.
#
# Inputs:
# - $1: staging directory
#
# Side Effects:
# - Deletes the directory and its contents
#
# Returns:
# - 0 always
cleanup_backup_stage() {
	local directory="$1"

	if [[ -d "${directory}" ]]; then
		rm -rf -- "${directory}"
	fi

	return 0
}

# Run the provider hook when the provider is not the built-in paths provider.
#
# Inputs:
# - $1: provider name
# - $2: staging root
#
# Returns:
# - 0 when paths provider or the provider hook succeeds
# - 1 when the provider is missing or the hook fails
backup_run_provider() {
	local provider="$1"
	local staging_root="$2"
	local hook="backup_provider_${provider}"

	if [[ "${provider}" == "paths" ]]; then
		return 0
	fi
	backup_ensure_provider "${provider}" || return 1
	"${hook}" "${staging_root}"

	return $?
}

# Runs a backup of the configured and selected paths, or prints the plan for a dry run.
#
# Side Effects:
# - Writes a backup under BACKUPS_DIR outside dry runs
#
# Returns:
# - 0 when the backup or the dry run completes
# - 1 when a step fails
run_backup() {
	local config_paths=()
	local provider
	provider="$(backup_provider)" || return 1
	backup_ensure_provider "${provider}" || return 1

	validate_selected_paths || return 1
	local listed
	listed="$(list_config_paths)" || return 1
	local path
	while IFS= read -r path; do
		[[ -z "${path}" ]] && continue
		config_paths+=("${path}")
	done <<<"${listed}"

	if [[ "${provider}" == "paths" && "${#config_paths[@]}" -eq 0 && "${#SELECTED_PATHS[@]}" -eq 0 ]]; then
		echo "run_backup:: nothing to backup" >&2
		return 1
	fi
	if dry_run_note "run_backup" "would write under ${BACKUPS_DIR}"; then
		echo "run_backup:: dry-run; provider ${provider}"
		for path in "${config_paths[@]}"; do
			echo "run_backup:: remote ${GUEST_NAME}:${path}"
		done
		for path in "${SELECTED_PATHS[@]}"; do
			echo "run_backup:: local ${path}"
		done
		local dry_hook="backup_provider_${provider}_dry_run"
		if declare -F "${dry_hook}" >/dev/null 2>&1; then
			"${dry_hook}" || return 1
		fi
		return 0
	fi

	umask 077
	mkdir -p "${BACKUPS_DIR}" || return 1
	local partial_dir
	partial_dir="$(mktemp -d "${BACKUPS_DIR}/run.XXXXXX.partial")" || return 1
	trap 'cleanup_backup_stage "${partial_dir}"' RETURN

	backup_run_provider "${provider}" "${partial_dir}" || return 1
	for path in "${config_paths[@]}"; do
		pull_remote_path "${GUEST_NAME}" "${path}" "${partial_dir}" || return 1
	done
	for path in "${SELECTED_PATHS[@]}"; do
		copy_selected_path "${path}" "${partial_dir}" || return 1
	done

	local epoch
	epoch="$(date +%s)" || return 1
	write_backup_manifest \
		"${partial_dir}/manifest.json" \
		"${epoch}" \
		"${provider}" \
		"${#config_paths[@]}" \
		"${config_paths[@]}" \
		"${SELECTED_PATHS[@]}" || return 1

	local run_dir="${BACKUPS_DIR}/${epoch}"
	if [[ -e "${run_dir}" ]]; then
		echo "run_backup:: destination already exists: ${run_dir}" >&2
		return 1
	fi
	mv "${partial_dir}" "${run_dir}" || return 1
	trap - RETURN
	echo "run_backup:: wrote ${run_dir}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "backup.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
