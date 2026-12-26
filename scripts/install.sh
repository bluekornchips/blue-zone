#!/usr/bin/env bash
#
# Install Docker and stage service files on a configured guest.
#

DOCKER_READY="false"
INSTALL_REMOTE_STAGE=""
INSTALL_PUBLISH_RECORDS=()

# Checks that every tracked asset for the selected services exists under the asset root.
#
# Returns:
# - 0 when every asset exists
# - 1 when a service is unsupported or an asset is missing
preflight_install_assets() {
	local assets=("scripts/remote/docker.sh")
	local asset_root="${INSTALL_ASSET_ROOT:-${REPO_ROOT}}"

	local service
	for service in "${SELECTED_PROGRAMS[@]}"; do
		if ! is_install_service "${service}"; then
			echo "preflight_install_assets:: unsupported service '${service}'" >&2
			return 1
		fi
		local asset
		while IFS= read -r asset; do
			[[ -n "${asset}" ]] || continue
			assets+=("${asset}")
		done < <(service_tracked_assets "${service}")
	done

	local asset_path
	for asset_path in "${assets[@]}"; do
		if [[ ! -f "${asset_root}/${asset_path}" ]]; then
			echo "preflight_install_assets:: missing ${asset_root}/${asset_path}" >&2
			return 1
		fi
	done

	return 0
}

# Checks that the guest is reachable and can run the Docker installer.
#
# Side Effects:
# - Sets DOCKER_READY when Docker Compose already works on the guest
#
# Returns:
# - 0 when the guest is ready or DRY_RUN is set
# - 1 when a check fails
preflight_install_guest() {
	if [[ "${DRY_RUN}" == "true" ]]; then
		return 0
	fi
	if ! guest_ssh true; then
		echo "preflight_install_guest:: guest must be reachable as root with the managed SSH key" >&2
		return 1
	fi
	if guest_ssh docker compose version >/dev/null 2>&1; then
		DOCKER_READY="true"
		return 0
	fi
	if guest_ssh dpkg -s docker-ce >/dev/null 2>&1; then
		echo "preflight_install_guest:: docker-ce exists but docker compose is unavailable" >&2
		return 1
	fi

	# Expand on the guest, not the workstation.
	if ! guest_ssh_stdin sh -s <<'EOF'
for cmd in apt-get chmod dpkg install mktemp mv systemctl; do command -v "$cmd" >/dev/null || exit 1; done
EOF
	then
		echo "preflight_install_guest:: guest lacks a Docker installer dependency" >&2
		return 1
	fi

	return 0
}

# Removes one staged temp file from the guest.
#
# Inputs:
# - $1: guest path to remove
#
# Returns:
# - 0 when the file is removed
# - 1 when the guest removal fails
remove_remote_temp() {
	local path="$1"

	if ! guest_ssh rm -f "${path}"; then
		echo "remove_remote_temp:: failed to remove ${path}" >&2
		return 1
	fi

	return 0
}

# Copies a local file to a new guest temp file and prints the guest path.
#
# Inputs:
# - $1: local source file
# - $2: mktemp template for the guest path
#
# Outputs:
# - Guest temp path on stdout
#
# Side Effects:
# - Removes the guest temp file when the copy fails
#
# Returns:
# - 0 when the copy succeeds
# - 1 when mktemp, the path check, or the copy fails
stage_remote_temp() {
	local local_source="$1"
	local template="$2"
	local remote_temp
	remote_temp="$(guest_ssh mktemp "${template}")" || return 1

	if [[ "${remote_temp}" != /* || "${remote_temp}" =~ [[:cntrl:]] ]]; then
		echo "stage_remote_temp:: guest returned an unsafe temporary path" >&2
		return 1
	fi
	if ! guest_ssh_stdin tee "${remote_temp}" >/dev/null <"${local_source}"; then
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
	fi
	printf '%s' "${remote_temp}"

	return 0
}

# Installs Docker Compose on the guest unless it is already ready.
#
# Side Effects:
# - Stages the bundled Docker script on the guest and runs it there
#
# Returns:
# - 0 when Docker is ready, installed, or DRY_RUN is set
# - 1 when staging or the install fails
ensure_docker() {
	local remote_script="${REPO_ROOT}/scripts/remote/docker.sh"

	if [[ "${DOCKER_READY}" == "true" ]]; then
		echo "ensure_docker:: Docker Compose already available"
		return 0
	fi
	if dry_run_note "ensure_docker" "would install Docker CE on ${GUEST_NAME}"; then
		return 0
	fi

	local docker_bundle
	docker_bundle="$(bundle_files_to_temp \
		"${DEFAULT_VALUES_FILES[@]}" \
		"${remote_script}")" || return 1
	local remote_temp
	remote_temp="$(stage_remote_temp "${docker_bundle}" "/tmp/blue-zone-docker.XXXXXX")" || {
		rm -f "${docker_bundle}"
		return 1
	}
	rm -f "${docker_bundle}"
	echo "ensure_docker:: install Docker CE on ${GUEST_NAME}"
	if ! guest_ssh bash "${remote_temp}"; then
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
	fi
	remove_remote_temp "${remote_temp}" || return 1
	if ! guest_ssh docker compose version >/dev/null; then
		echo "ensure_docker:: docker compose unavailable after installation" >&2
		return 1
	fi
	DOCKER_READY="true"

	return 0
}

# Creates the given directories on the guest with mkdir -p.
#
# Inputs:
# - $@: guest directories to create
#
# Side Effects:
# - Creates the directories on the guest outside dry runs
#
# Returns:
# - 0 when no directories are given, DRY_RUN is set, or mkdir succeeds
# - Nonzero when the guest mkdir fails
ensure_dirs() {
	if [[ $# -eq 0 ]]; then
		return 0
	fi
	if dry_run_note "ensure_dirs" "would create guest directories: $*"; then
		return 0
	fi
	guest_ssh mkdir -p "$@"

	return $?
}

# Ask before overwriting a file that already exists on the guest.
#
# Inputs:
# - $1: guest destination path, shown in the prompt
#
# Returns:
# - 0 when FORCE is set, or the operator answers y/yes on stdin
# - 1 when the operator declines or gives no answer, such as on a closed
#   or non-interactive stdin
confirm_overwrite() {
	local destination="$1"

	if [[ "${FORCE}" == "true" ]]; then
		return 0
	fi

	local reply=""
	printf 'copy_file:: %s exists; overwrite? [y/N] ' "${destination}" >&2
	read -r reply || true
	case "${reply}" in
	y | Y | yes | YES | Yes)
		return 0
		;;
	*)
		echo "copy_file:: declined to overwrite ${destination}; rerun with --force to skip this prompt" >&2
		return 1
		;;
	esac
}

# Record a published destination for later rollback.
#
# Inputs:
# - $1: guest destination path
# - $2: backup path when an existing file was replaced, or empty for new files
# - $3: optional hook; use sysctl to re-apply the drop-in after restore
#
# Side Effects:
# - Appends a record to INSTALL_PUBLISH_RECORDS
#
# Returns:
# - 0 always
install_record_publish() {
	local destination="$1"
	local backup="${2:-}"
	local hook="${3:-}"

	INSTALL_PUBLISH_RECORDS+=("${destination}"$'\t'"${backup}"$'\t'"${hook}")

	return 0
}

# Undo one published destination. sysctl hooks reload the restored drop-in.
#
# Inputs:
# - $1: guest destination path
# - $2: backup path or empty
# - $3: hook name or empty
#
# Side Effects:
# - Restores the backup or removes the destination on the guest
#
# Returns:
# - 0 when the destination is restored or removed
# - 1 on SSH failure
_rollback_one_publish() {
	local destination="$1"
	local backup="$2"
	local hook="$3"

	if [[ -n "${backup}" ]]; then
		if ! guest_ssh mv "${backup}" "${destination}"; then
			echo "rollback_install_publishes:: failed to restore ${destination}" >&2
			return 1
		fi
	else
		if ! guest_ssh rm -f "${destination}"; then
			echo "rollback_install_publishes:: failed to remove ${destination}" >&2
			return 1
		fi
	fi

	# Reload after restoring a prior drop-in. Skip when undo removed a new file.
	if [[ "${hook}" == "sysctl" && -n "${backup}" ]]; then
		guest_ssh sysctl -p "${destination}" >/dev/null 2>&1 || true
	fi

	return 0
}

# Restore files published earlier in this install run, newest first.
#
# Side Effects:
# - Rolls back each entry in INSTALL_PUBLISH_RECORDS and clears the array
#
# Returns:
# - 0 always
rollback_install_publishes() {
	local index
	for ((index = ${#INSTALL_PUBLISH_RECORDS[@]} - 1; index >= 0; index--)); do
		local record="${INSTALL_PUBLISH_RECORDS[index]}"
		local destination="${record%%$'\t'*}"
		local rest="${record#*$'\t'}"
		local backup="${rest%%$'\t'*}"
		local hook="${rest#*$'\t'}"
		_rollback_one_publish "${destination}" "${backup}" "${hook}" || true
	done
	INSTALL_PUBLISH_RECORDS=()

	return 0
}

# Removes the guest install stage and clears INSTALL_REMOTE_STAGE.
#
# Side Effects:
# - Deletes the stage directory on the guest
#
# Returns:
# - 0 always
remove_install_stage() {
	if [[ -z "${INSTALL_REMOTE_STAGE}" ]]; then
		return 0
	fi
	guest_ssh rm -rf "${INSTALL_REMOTE_STAGE}" >/dev/null 2>&1 || true
	INSTALL_REMOTE_STAGE=""

	return 0
}

# Publish one staged remote file to its final destination with backup and journal.
#
# Inputs:
# - $1: remote staged file path
# - $2: final guest destination
# - $3: human-readable source label for logs
# - $4: optional hook; sysctl loads the drop-in after publish
#
# Side Effects:
# - Backs up an existing destination before replace and records the publish
#
# Returns:
# - 0 when the file is published
# - 1 on failure or declined overwrite
publish_staged_file() {
	local staged="$1"
	local destination="$2"
	local source_label="$3"
	local hook="${4:-}"
	local destination_dir
	destination_dir="$(dirname "${destination}")" || return 1
	local backup=""

	if guest_ssh test -e "${destination}"; then
		confirm_overwrite "${destination}" || return 1
		backup="$(guest_ssh mktemp "${destination_dir}/.blue-zone-backup.XXXXXX")" || return 1
		case "${backup}" in
		"${destination_dir}/"*) ;;
		*)
			echo "publish_staged_file:: backup path escaped destination directory" >&2
			remove_remote_temp "${backup}" >/dev/null 2>&1
			return 1
			;;
		esac
		if ! guest_ssh mv "${destination}" "${backup}"; then
			remove_remote_temp "${backup}" >/dev/null 2>&1
			return 1
		fi
	fi

	echo "copy_file:: ${source_label} -> ${GUEST_NAME}:${destination}"
	if ! guest_ssh mv "${staged}" "${destination}"; then
		if [[ -n "${backup}" ]]; then
			guest_ssh mv "${backup}" "${destination}" >/dev/null 2>&1 || true
		fi
		return 1
	fi

	if [[ "${hook}" == "sysctl" ]]; then
		# Load only this drop-in; avoid sysctl --system which reloads every file.
		if ! guest_ssh sysctl -p "${destination}" >/dev/null; then
			echo "publish_staged_file:: failed to apply sysctl ${destination}" >&2
			_rollback_one_publish "${destination}" "${backup}" "sysctl" || true
			return 1
		fi
	fi

	install_record_publish "${destination}" "${backup}" "${hook}"

	return 0
}

# Stage a local file onto the guest, then publish through the shared journal path.
#
# Inputs:
# - $1: absolute local source path
# - $2: guest destination path
# - $3: human-readable source label
# - $4: optional hook passed to publish_staged_file
#
# Side Effects:
# - Uploads a temp file on the guest and publishes it to the destination
#
# Returns:
# - 0 when the file is staged and published
# - 1 otherwise
publish_local_file() {
	local local_source="$1"
	local destination="$2"
	local source_label="$3"
	local hook="${4:-}"
	local destination_dir
	destination_dir="$(dirname "${destination}")" || return 1
	local remote_temp
	remote_temp="$(stage_remote_temp \
		"${local_source}" \
		"${destination_dir}/.blue-zone-copy.XXXXXX")" || return 1
	case "${remote_temp}" in
	"${destination_dir}/"*) ;;
	*)
		echo "publish_local_file:: temporary path escaped destination directory" >&2
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
		;;
	esac

	publish_staged_file "${remote_temp}" "${destination}" "${source_label}" "${hook}"

	return $?
}

# Check whether a guest file has the same SHA-256 digest as a local file.
#
# Inputs:
# - $1: local source path
# - $2: guest destination path
#
# Returns:
# - 0 when the guest file exists and its digest matches the local file
# - 1 when the guest file is missing, differs, or cannot be hashed
guest_file_matches() {
	local local_source="$1"
	local destination="$2"

	guest_ssh test -f "${destination}" || return 1
	local local_digest
	local_digest="$(sha256_file "${local_source}")" || return 1
	local remote_line
	remote_line="$(guest_ssh sha256sum "${destination}")" || return 1
	if [[ "${remote_line%% *}" != "${local_digest}" ]]; then
		return 1
	fi

	return 0
}

# Copy one file onto the guest through the journaled publisher. Skips files whose
# guest copy already matches, so no overwrite prompt appears for unchanged content.
#
# Inputs:
# - $1: local source path, absolute or relative to REPO_ROOT
# - $2: guest destination path
#
# Returns:
# - 0 when the file is copied, already matches, or DRY_RUN is set
# - 1 on failure or when the operator declines the overwrite prompt
copy_file() {
	local source="$1"
	local destination="$2"
	local local_source
	case "${source}" in
	/*)
		local_source="${source}"
		;;
	*)
		local_source="${REPO_ROOT}/${source}"
		;;
	esac

	if [[ ! -f "${local_source}" ]]; then
		echo "copy_file:: missing ${local_source}" >&2
		return 1
	fi
	if [[ "${DRY_RUN}" == "true" ]]; then
		echo "copy_file:: dry-run; would copy ${source} to ${destination}"
		return 0
	fi
	if guest_file_matches "${local_source}" "${destination}"; then
		echo "copy_file:: ${destination} already matches ${source}; skipped"
		return 0
	fi

	publish_local_file "${local_source}" "${destination}" "${source}" ""

	return $?
}

# Push every local file below hosts/<alias>/guests/<vmid>/<name>/ onto the
# guest at the matching relative path below /opt/blue-zone/data/<name>/.
# Uses the same journaled publisher as tracked assets so mid-run failure
# can restore earlier override destinations.
#
# Inputs:
# - $1: service name
# - $2: guest VMID
#
# Side Effects:
# - Copies each local override file onto the guest
#
# Returns:
# - 0 when no override directory exists or all files copy
# - 1 on failure
copy_local_overrides() {
	local name="$1"
	local vmid="$2"
	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${vmid}")" || return 1
	local local_dir="${guest_root}/${name}"

	if [[ ! -d "${local_dir}" ]]; then
		return 0
	fi

	local file
	while IFS= read -r -d '' -u 3 file; do
		local relative="${file#"${local_dir}"/}"
		copy_file "${file}" "/opt/blue-zone/data/${name}/${relative}" || return 1
	done 3< <(find "${local_dir}" -type f -print0 | LC_ALL=C sort -z)

	return 0
}

# Ensure secrets.env exists for compose env_file services.
# Local overrides are pushed by copy_local_overrides; otherwise write empty.
#
# Inputs:
# - $1: service name
#
# Side Effects:
# - Creates an empty mode-0600 secrets.env on the guest when missing
#
# Returns:
# - 0 when not needed, already present, or created
# - 1 on failure
ensure_service_secrets_env() {
	local name="$1"
	local dest="/opt/blue-zone/data/${name}/secrets.env"

	case "${name}" in
	frigate) ;;
	*)
		return 0
		;;
	esac

	if dry_run_note "ensure_service_secrets_env" "would ensure ${dest}"; then
		return 0
	fi

	if guest_ssh test -f "${dest}"; then
		return 0
	fi

	echo "ensure_service_secrets_env:: create empty ${GUEST_NAME}:${dest}"
	if ! printf '' | guest_ssh_stdin tee "${dest}" >/dev/null; then
		echo "ensure_service_secrets_env:: failed to create ${dest}" >&2
		return 1
	fi
	guest_ssh chmod 0600 "${dest}" || return 1

	return 0
}

# Parse an install row: source|destination or source|destination|hook.
#
# Inputs:
# - $1: pipe-separated install row
#
# Side Effects:
# - Sets INSTALL_ROW_SOURCE, INSTALL_ROW_DESTINATION, and INSTALL_ROW_HOOK
#
# Returns:
# - 0 always
_parse_install_row() {
	local pair="$1"

	INSTALL_ROW_SOURCE="${pair%%|*}"
	local rest="${pair#*|}"
	if [[ "${rest}" == *'|'* ]]; then
		INSTALL_ROW_DESTINATION="${rest%%|*}"
		INSTALL_ROW_HOOK="${rest#*|}"
	else
		INSTALL_ROW_DESTINATION="${rest}"
		INSTALL_ROW_HOOK=""
	fi

	return 0
}

# Upload every tracked service file into the remote stage tree.
#
# Side Effects:
# - Creates INSTALL_REMOTE_STAGE and stages service files onto the guest
#
# Returns:
# - 0 when all selected service files are staged
# - 1 on failure
stage_selected_services() {
	INSTALL_REMOTE_STAGE="$(guest_ssh mktemp -d /tmp/blue-zone-install.XXXXXX)" || return 1
	if [[ "${INSTALL_REMOTE_STAGE}" != /* || "${INSTALL_REMOTE_STAGE}" =~ [[:cntrl:]] ]]; then
		echo "stage_selected_services:: guest returned an unsafe stage path" >&2
		INSTALL_REMOTE_STAGE=""
		return 1
	fi

	local service
	for service in "${SELECTED_PROGRAMS[@]}"; do
		local dirs=()
		local dir
		while IFS= read -r dir; do
			[[ -n "${dir}" ]] || continue
			dirs+=("${dir}")
		done < <(service_guest_dirs "${service}")
		ensure_dirs "${dirs[@]}" || return 1

		local pair
		while IFS= read -r pair; do
			[[ -n "${pair}" ]] || continue
			_parse_install_row "${pair}"
			local local_source="${REPO_ROOT}/${INSTALL_ROW_SOURCE}"
			local relative="${INSTALL_ROW_DESTINATION#/}"
			local staged_path="${INSTALL_REMOTE_STAGE}/${relative}"
			local staged_dir
			staged_dir="$(dirname "${staged_path}")" || return 1
			guest_ssh mkdir -p "${staged_dir}" || return 1
			if ! guest_ssh_stdin tee "${staged_path}" >/dev/null <"${local_source}"; then
				echo "stage_selected_services:: failed to stage ${INSTALL_ROW_SOURCE}" >&2
				return 1
			fi
		done < <(service_install_files "${service}")
	done

	return 0
}

# Move staged trees into final destinations for every selected service. Files whose
# guest copy already matches the source are skipped without an overwrite prompt.
#
# Side Effects:
# - Publishes staged files to their final destinations on the guest
#
# Returns:
# - 0 when all selected service files are published
# - 1 on failure
publish_selected_services() {
	local service
	for service in "${SELECTED_PROGRAMS[@]}"; do
		local pair
		while IFS= read -r pair; do
			[[ -n "${pair}" ]] || continue
			_parse_install_row "${pair}"
			if guest_file_matches "${REPO_ROOT}/${INSTALL_ROW_SOURCE}" "${INSTALL_ROW_DESTINATION}"; then
				echo "copy_file:: ${INSTALL_ROW_DESTINATION} already matches ${INSTALL_ROW_SOURCE}; skipped"
				continue
			fi
			local relative="${INSTALL_ROW_DESTINATION#/}"
			local staged_path="${INSTALL_REMOTE_STAGE}/${relative}"
			publish_staged_file \
				"${staged_path}" \
				"${INSTALL_ROW_DESTINATION}" \
				"${INSTALL_ROW_SOURCE}" \
				"${INSTALL_ROW_HOOK}" || return 1
		done < <(service_install_files "${service}")
	done

	return 0
}

# Plans guest directories and file copies for one program during a dry run.
#
# Inputs:
# - $1: service name
#
# Returns:
# - 0 when the plan completes
# - 1 when a directory or file step fails
dry_run_prepare_program() {
	local name="$1"
	local dirs=()
	local dir
	while IFS= read -r dir; do
		[[ -n "${dir}" ]] || continue
		dirs+=("${dir}")
	done < <(service_guest_dirs "${name}")
	ensure_dirs "${dirs[@]}" || return 1

	local pair
	while IFS= read -r pair; do
		[[ -n "${pair}" ]] || continue
		_parse_install_row "${pair}"
		copy_file "${INSTALL_ROW_SOURCE}" "${INSTALL_ROW_DESTINATION}" || return 1
	done < <(service_install_files "${name}")

	copy_local_overrides "${name}" "${GUEST_VMID}" || return 1
	ensure_service_secrets_env "${name}"

	return $?
}

# Installs every selected program on the guest, or prints the plan for a dry run.
#
# Side Effects:
# - Stages and publishes service files on the guest and rolls back publishes when a later step fails
#
# Returns:
# - 0 when every selected program installs or DRY_RUN is set
# - 1 when a step fails
run_install() {
	if [[ "${#SELECTED_PROGRAMS[@]}" -eq 0 ]]; then
		echo "run_install:: select at least one service" >&2
		return 1
	fi

	preflight_install_assets || return 1
	preflight_install_guest || return 1
	ensure_docker || return 1

	local service
	if [[ "${DRY_RUN}" == "true" ]]; then
		for service in "${SELECTED_PROGRAMS[@]}"; do
			dry_run_prepare_program "${service}" || return 1
		done
		return 0
	fi

	INSTALL_PUBLISH_RECORDS=()
	if ! stage_selected_services; then
		remove_install_stage
		return 1
	fi
	if ! publish_selected_services; then
		rollback_install_publishes
		remove_install_stage
		return 1
	fi

	for service in "${SELECTED_PROGRAMS[@]}"; do
		if ! copy_local_overrides "${service}" "${GUEST_VMID}"; then
			rollback_install_publishes
			remove_install_stage
			return 1
		fi
		if ! ensure_service_secrets_env "${service}"; then
			rollback_install_publishes
			remove_install_stage
			return 1
		fi
	done

	remove_install_stage
	# Drop backup files kept only for rollback after a full success.
	local record
	for record in "${INSTALL_PUBLISH_RECORDS[@]}"; do
		local rest="${record#*$'\t'}"
		local backup="${rest%%$'\t'*}"
		if [[ -n "${backup}" ]]; then
			remove_remote_temp "${backup}" >/dev/null 2>&1 || true
		fi
	done
	INSTALL_PUBLISH_RECORDS=()

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "install.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
