#!/usr/bin/env bash
#
# Install Docker and stage service files on a configured guest.
#

DOCKER_READY="false"

preflight_install_assets() {
	local assets=("scripts/remote/docker.sh")
	local asset_root="${INSTALL_ASSET_ROOT:-${REPO_ROOT}}"
	local service
	for service in "${SELECTED_PROGRAMS[@]}"; do
		if ! is_install_service "${service}"; then
			echo "preflight_install_assets:: unsupported service '${service}'" >&2
			return 1
		fi
		assets+=("config/service/${service}/docker-compose.yaml")
		if [[ "${service}" == "frigate" ]]; then
			assets+=("config/service/frigate/config.yaml")
		fi
	done

	local asset
	for asset in "${assets[@]}"; do
		if [[ ! -f "${asset_root}/${asset}" ]]; then
			echo "preflight_install_assets:: missing ${asset_root}/${asset}" >&2
			return 1
		fi
	done

	return 0
}

preflight_install_guest() {
	if [[ "${DRY_RUN}" == "true" ]]; then
		return 0
	fi
	if ! guest_ssh true; then
		echo "preflight_install_guest:: passwordless sudo is required" >&2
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

	local check='for cmd in apt-get chmod dpkg install mktemp mv systemctl; do command -v "$cmd" >/dev/null || exit 1; done'
	if ! guest_ssh sh -c "${check}"; then
		echo "preflight_install_guest:: guest lacks a Docker installer dependency" >&2
		return 1
	fi

	return 0
}

remove_remote_temp() {
	local path="$1"

	if ! guest_ssh rm -f "${path}"; then
		echo "remove_remote_temp:: failed to remove ${path}" >&2
		return 1
	fi

	return 0
}

stage_remote_temp() {
	local local_source="$1"
	local template="$2"
	local remote_temp
	remote_temp="$(guest_ssh mktemp "${template}")" || return 1

	if [[ "${remote_temp}" != /* || "${remote_temp}" =~ [[:cntrl:]] ]]; then
		echo "stage_remote_temp:: guest returned an unsafe temporary path" >&2
		return 1
	fi
	if ! guest_ssh tee "${remote_temp}" >/dev/null <"${local_source}"; then
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
	fi
	printf '%s' "${remote_temp}"

	return 0
}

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
		"${REPO_ROOT}/config/default-values.sh" \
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
	if guest_ssh test -e "${destination}"; then
		confirm_overwrite "${destination}" || return 1
	fi

	local destination_dir
	destination_dir="$(dirname "${destination}")" || return 1
	local remote_temp
	remote_temp="$(stage_remote_temp \
		"${local_source}" \
		"${destination_dir}/.blue-zone-copy.XXXXXX")" || return 1
	case "${remote_temp}" in
	"${destination_dir}/"*)
		;;
	*)
		echo "copy_file:: temporary path escaped destination directory" >&2
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
		;;
	esac

	echo "copy_file:: ${source} -> ${GUEST_NAME}:${destination}"
	if ! guest_ssh mv "${remote_temp}" "${destination}"; then
		remove_remote_temp "${remote_temp}" >/dev/null 2>&1
		return 1
	fi

	return 0
}

# Push every local file below <blue-zone home>/vm/<vmid>/<name>/ onto the
# guest at the matching relative path below /opt/blue-zone/data/<name>/.
# This is how operator secrets such as a service .env reach the guest; there
# is no local directory to walk when an operator has not created one, so
# absence is not an error.
copy_local_overrides() {
	local name="$1"
	local vmid="$2"
	local vm_root
	vm_root="$(vm_dir "${vmid}")" || return 1
	local local_dir="${vm_root}/${name}"

	if [[ ! -d "${local_dir}" ]]; then
		return 0
	fi

	local file relative
	while IFS= read -r -d '' file; do
		relative="${file#"${local_dir}"/}"
		copy_file "${file}" "/opt/blue-zone/data/${name}/${relative}" || return 1
	done < <(find "${local_dir}" -type f -print0 | LC_ALL=C sort -z)

	return 0
}

prepare_program() {
	local name="$1"
	local compose_destination
	compose_destination="$(service_compose_path "${name}")" || return 1

	if ! is_install_service "${name}"; then
		echo "prepare_program:: unsupported service '${name}'" >&2
		return 1
	fi

	case "${name}" in
	frigate)
		ensure_dirs \
			"/opt/blue-zone/data/frigate/config" \
			"/opt/blue-zone/data/frigate/media" \
			"$(dirname "${compose_destination}")" || return 1
		copy_file "config/service/frigate/docker-compose.yaml" "${compose_destination}" || return 1
		copy_file \
			"config/service/frigate/config.yaml" \
			"/opt/blue-zone/data/frigate/config/config.yaml" || return 1
		;;
	*)
		ensure_dirs \
			"/opt/blue-zone/data/${name}" \
			"$(dirname "${compose_destination}")" || return 1
		copy_file "config/service/${name}/docker-compose.yaml" "${compose_destination}" || return 1
		;;
	esac

	copy_local_overrides "${name}" "${GUEST_VMID}"

	return $?
}

run_install() {
	preflight_install_assets || return 1
	preflight_install_guest || return 1
	ensure_docker || return 1

	local service
	for service in "${SELECTED_PROGRAMS[@]}"; do
		prepare_program "${service}" || return 1
	done

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "install.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
