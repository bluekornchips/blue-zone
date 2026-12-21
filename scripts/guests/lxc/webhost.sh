#!/usr/bin/env bash
#
# Webhost LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Composes Tailscale Serve or Funnel with Docker Compose bound to loopback.
# scripts/guests/lxc.sh loads scripts/guests/lxc/tailscale.sh before this file.
#

WEBHOST_PORT="${WEBHOST_PORT:-${DEFAULT_WEBHOST_PORT}}"
WEBHOST_HEALTH_PATH="${WEBHOST_HEALTH_PATH:-${DEFAULT_WEBHOST_HEALTH_PATH}}"
WEBHOST_MODE="${WEBHOST_MODE:-${DEFAULT_WEBHOST_MODE}}"
WEBHOST_STATE_TARGET="${WEBHOST_STATE_TARGET:-${DEFAULT_WEBHOST_STATE_TARGET}}"
WEBHOST_SOURCE_DIR="${WEBHOST_SOURCE_DIR:-}"
WEBHOST_DATA_OWNER="${WEBHOST_DATA_OWNER:-}"
WEBHOST_DEFER_COMPOSE="${WEBHOST_DEFER_COMPOSE:-0}"
WEBHOST_COMPOSE_BASE64="${WEBHOST_COMPOSE_BASE64:-}"
WEBHOST_APP_ENV_BASE64="${WEBHOST_APP_ENV_BASE64:-}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-${DEFAULT_OS_RELEASE_FILE}}"
APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS:-${DEFAULT_APT_LOCK_WAIT_SECONDS}}"

# Validate WEBHOST_PORT, WEBHOST_HEALTH_PATH, and WEBHOST_MODE locally so the
# remote bundle stays independent of scripts/lib/validate.sh.
#
# Reads environment:
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_MODE
#
# Returns:
# - 0 when all three settings are valid
# - 1 otherwise
_validate_webhost_settings() {
	if [[ ! "${WEBHOST_PORT}" =~ ^[1-9][0-9]*$ ]] ||
		[[ "${#WEBHOST_PORT}" -gt 5 ]] ||
		((10#${WEBHOST_PORT} < 1 || 10#${WEBHOST_PORT} > 65535)); then
		echo "_validate_webhost_settings:: invalid WEBHOST_PORT '${WEBHOST_PORT}'" >&2
		return 1
	fi

	local path_pattern='^/[A-Za-z0-9._/@:?&=%+-]*$'
	if [[ ! "${WEBHOST_HEALTH_PATH}" =~ ${path_pattern} ]]; then
		echo "_validate_webhost_settings:: invalid WEBHOST_HEALTH_PATH '${WEBHOST_HEALTH_PATH}'" >&2
		return 1
	fi

	case "${WEBHOST_MODE}" in
	serve | funnel) ;;
	*)
		echo "_validate_webhost_settings:: WEBHOST_MODE must be serve or funnel" >&2
		return 1
		;;
	esac

	return 0
}

# Set workstation parse defaults for memory, cores, and rootfs.
#
# Side Effects:
# - Sets GUEST_CONFIG_MEMORY_DEFAULT, GUEST_CONFIG_CORES_DEFAULT, GUEST_CONFIG_LXC_ROOTFS_GB
#
# Returns:
# - 0 always
webhost_resource_defaults() {
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_WEBHOST_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_WEBHOST_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_WEBHOST_ROOTFS_GB}"

	return 0
}

# Parse the optional webhost object from config.json.
#
# Inputs:
# - $1: path to config.json
#
# Side Effects:
# - Sets GUEST_CONFIG_WEBHOST_PORT, GUEST_CONFIG_WEBHOST_HEALTH_PATH,
#   GUEST_CONFIG_WEBHOST_MODE, and clears GUEST_CONFIG_SERVICES
#
# Returns:
# - 0 when the webhost object is valid or absent
# - 1 when keys or values are invalid
webhost_parse_config() {
	local config="$1"
	local section_type
	section_type="$(jq -er '(.webhost // {}) | type' "${config}")" || return 1
	if [[ "${section_type}" != "object" ]]; then
		echo "load_guest_config:: webhost must be an object" >&2
		return 1
	fi

	local unknown_keys
	unknown_keys="$(jq -er \
		'(.webhost // {}) | (keys - ["port", "health_path", "mode", "source_dir", "data_owner"]) | join(",")' \
		"${config}")" || return 1
	if [[ -n "${unknown_keys}" ]]; then
		echo "load_guest_config:: unsupported webhost key '${unknown_keys}'" >&2
		return 1
	fi

	local port
	port="$(jq -er --argjson d "${DEFAULT_WEBHOST_PORT}" \
		'(.webhost.port // $d) | select(type == "number" and floor == .) | floor | tostring' \
		"${config}")" || return 1
	validate_positive_int "webhost.port" "${port}" 1 65535 || return 1

	local health_path
	health_path="$(jq -er --arg d "${DEFAULT_WEBHOST_HEALTH_PATH}" \
		'(.webhost.health_path // $d) | select(type == "string")' \
		"${config}")" || return 1
	local path_pattern='^/[A-Za-z0-9._/@:?&=%+-]*$'
	if [[ ! "${health_path}" =~ ${path_pattern} ]]; then
		echo "load_guest_config:: invalid webhost.health_path '${health_path}'" >&2
		return 1
	fi

	local mode
	mode="$(jq -er --arg d "${DEFAULT_WEBHOST_MODE}" \
		'(.webhost.mode // $d) | select(type == "string")' \
		"${config}")" || return 1
	case "${mode}" in
	serve | funnel) ;;
	*)
		echo "load_guest_config:: webhost.mode must be serve or funnel" >&2
		return 1
		;;
	esac

	local source_dir
	source_dir="$(jq -er '(.webhost.source_dir // "") | select(type == "string")' "${config}")" || return 1
	if [[ -n "${source_dir}" ]]; then
		validate_absolute_path "webhost.source_dir" "${source_dir}" || return 1
		if [[ ! -d "${source_dir}" || ! -f "${source_dir}/Dockerfile" ]]; then
			echo "load_guest_config:: webhost.source_dir must be a directory containing a Dockerfile" >&2
			return 1
		fi
	fi

	local data_owner
	data_owner="$(jq -er '(.webhost.data_owner // "") | select(type == "string")' "${config}")" || return 1
	if [[ -n "${data_owner}" && ! "${data_owner}" =~ ^[0-9]+:[0-9]+$ ]]; then
		echo "load_guest_config:: webhost.data_owner must match uid:gid" >&2
		return 1
	fi

	GUEST_CONFIG_SERVICES=""
	GUEST_CONFIG_WEBHOST_PORT="${port}"
	GUEST_CONFIG_WEBHOST_HEALTH_PATH="${health_path}"
	GUEST_CONFIG_WEBHOST_MODE="${mode}"
	GUEST_CONFIG_WEBHOST_SOURCE_DIR="${source_dir}"
	GUEST_CONFIG_WEBHOST_DATA_OWNER="${data_owner}"

	return 0
}

# Print the Proxmox features string required for unprivileged Docker in this CT.
#
# Outputs:
# - Proxmox features string on stdout
#
# Returns:
# - 0 always
webhost_features() {
	printf '%s' "${DEFAULT_WEBHOST_FEATURES}"
	return 0
}

# Set the guest mount target for the webhost state directory.
#
# Side Effects:
# - Sets MOUNT_TARGET
#
# Returns:
# - 0 always
webhost_set_mount_target() {
	MOUNT_TARGET="${WEBHOST_STATE_TARGET}"
	return 0
}

# Set ownership and mode of the webhost bind path for the unprivileged CT.
#
# Side Effects:
# - Changes owner and mode on LXC_STATE_PATH
#
# Returns:
# - 0 when preparation succeeds
# - 1 otherwise
webhost_prepare_state() {
	tailscale_prepare_state || return 1
	return 0
}

# Append Tailscale and webhost payload entries for remote provisioning.
#
# Reads environment:
# - PVE_HOST, GUEST_VMID, WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_MODE
#
# Side Effects:
# - Appends TS_AUTHKEY and optional WEBHOST_APP_ENV_BASE64 to GUEST_PROVISION_SECRETS
# - Appends Compose payload and webhost settings to GUEST_PROVISION_ENV
#
# Returns:
# - 0 on success
# - 1 when docker-compose.yaml is missing or app.env permissions are not 0600
webhost_provision_env() {
	tailscale_provision_env || return 1
	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")" || return 1
	local compose_path="${guest_root}/webhost/docker-compose.yaml"
	if [[ ! -f "${compose_path}" ]]; then
		echo "webhost_provision_env:: missing ${compose_path}" >&2
		return 1
	fi

	local compose_b64
	compose_b64="$(base64_encode_file "${compose_path}")" || return 1

	local app_env_path="${guest_root}/webhost/app.env"
	if [[ -f "${app_env_path}" ]]; then
		if [[ -z "$(find "${app_env_path}" -maxdepth 0 -perm 600)" ]]; then
			echo "webhost_provision_env:: ${app_env_path} must be mode 0600" >&2
			return 1
		fi

		local app_env_b64
		app_env_b64="$(base64_encode_file "${app_env_path}")" || return 1
		GUEST_PROVISION_SECRETS+=("WEBHOST_APP_ENV_BASE64=${app_env_b64}")
	fi

	local defer_compose=0
	if [[ -n "${WEBHOST_SOURCE_DIR:-}" ]]; then
		if [[ ! -d "${WEBHOST_SOURCE_DIR}" || ! -f "${WEBHOST_SOURCE_DIR}/Dockerfile" ]]; then
			echo "webhost_provision_env:: invalid WEBHOST_SOURCE_DIR '${WEBHOST_SOURCE_DIR}'" >&2
			return 1
		fi

		defer_compose=1
	fi

	GUEST_PROVISION_ENV+=(
		"WEBHOST_COMPOSE_BASE64=${compose_b64}"
		"WEBHOST_PORT=${WEBHOST_PORT:-${DEFAULT_WEBHOST_PORT}}"
		"WEBHOST_HEALTH_PATH=${WEBHOST_HEALTH_PATH:-${DEFAULT_WEBHOST_HEALTH_PATH}}"
		"WEBHOST_MODE=${WEBHOST_MODE:-${DEFAULT_WEBHOST_MODE}}"
		"WEBHOST_DATA_OWNER=${WEBHOST_DATA_OWNER:-}"
		"WEBHOST_DEFER_COMPOSE=${defer_compose}"
	)

	return 0
}

# Validate Tailscale inputs, webhost settings, and encoded Compose files.
#
# Reads environment:
# - WEBHOST_COMPOSE_BASE64, WEBHOST_APP_ENV_BASE64
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_MODE, WEBHOST_DATA_OWNER
#
# Returns:
# - 0 when preflight passes
# - 1 otherwise
webhost_preflight() {
	tailscale_preflight || return 1
	_validate_webhost_settings || return 1
	if [[ -n "${WEBHOST_DATA_OWNER}" && ! "${WEBHOST_DATA_OWNER}" =~ ^[0-9]+:[0-9]+$ ]]; then
		echo "webhost_preflight:: invalid WEBHOST_DATA_OWNER '${WEBHOST_DATA_OWNER}'" >&2
		return 1
	fi

	if [[ -z "${WEBHOST_COMPOSE_BASE64}" ]]; then
		echo "webhost_preflight:: WEBHOST_COMPOSE_BASE64 is required" >&2
		return 1
	fi

	if ! command -v base64 >/dev/null 2>&1; then
		echo "webhost_preflight:: base64 is required" >&2
		return 1
	fi

	if ! printf '%s' "${WEBHOST_COMPOSE_BASE64}" | base64 -d >/dev/null 2>&1; then
		echo "webhost_preflight:: docker-compose.yaml payload is invalid base64" >&2
		return 1
	fi

	if [[ -n "${WEBHOST_APP_ENV_BASE64}" ]]; then
		if ! printf '%s' "${WEBHOST_APP_ENV_BASE64}" | base64 -d >/dev/null 2>&1; then
			echo "webhost_preflight:: app.env payload is invalid base64" >&2
			return 1
		fi
	fi

	return 0
}

# Attach the host TUN device required by Tailscale.
#
# Side Effects:
# - Sets dev0 on the CT via pct set
#
# Returns:
# - 0 on success
# - 1 on failure
webhost_attach_devices() {
	tailscale_attach_devices || return 1
	return 0
}

# Create durable webhost subdirectories and link /var/lib/tailscale inside the CT.
#
# Reads environment:
# - WEBHOST_STATE_TARGET
#
# Side Effects:
# - Creates tailscale, app, and data directories under WEBHOST_STATE_TARGET
# - Links /var/lib/tailscale to WEBHOST_STATE_TARGET/tailscale
#
# Returns:
# - 0 on success
# - 1 on failure
prepare_webhost_layout_guest() {
	local state_target="${WEBHOST_STATE_TARGET:-/var/lib/webhost}"
	local tailscale_link="${WEBHOST_TAILSCALE_LINK:-/var/lib/tailscale}"
	local data_owner="${WEBHOST_DATA_OWNER:-}"

	mkdir -p "${state_target}/tailscale" "${state_target}/app" "${state_target}/data" "${state_target}/src" || return 1
	chmod 0700 "${state_target}/tailscale" "${state_target}/app" || return 1
	if [[ -n "${data_owner}" ]]; then
		chown "${data_owner}" "${state_target}/data" || return 1
		chmod 0750 "${state_target}/data" || return 1
	fi

	if [[ -e "${tailscale_link}" && ! -L "${tailscale_link}" ]]; then
		if [[ -d "${tailscale_link}" ]]; then
			rmdir "${tailscale_link}" || {
				echo "prepare_webhost_layout_guest:: ${tailscale_link} is not empty" >&2
				return 1
			}
		else
			echo "prepare_webhost_layout_guest:: ${tailscale_link} is not a symlink or directory" >&2
			return 1
		fi
	fi

	ln -sfn "${state_target}/tailscale" "${tailscale_link}" || return 1

	return 0
}

# Run the persistent state layout setup inside the CT.
#
# Returns:
# - Status of pct exec
prepare_webhost_layout() {
	pct exec "${VMID}" -- env \
		WEBHOST_STATE_TARGET="${WEBHOST_STATE_TARGET}" \
		WEBHOST_DATA_OWNER="${WEBHOST_DATA_OWNER}" \
		bash -c "$(declare -f prepare_webhost_layout_guest); prepare_webhost_layout_guest"

	return $?
}

# Install Docker CE and the Compose plugin inside the CT from Docker's Debian repo.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, OS_RELEASE_FILE, APT_LOCK_WAIT_SECONDS
#
# Side Effects:
# - Writes Docker apt keyring and source definition
# - Installs Docker CE packages and enables docker.service
#
# Returns:
# - 0 on success
# - 1 on failure
install_webhost_docker_guest() {
	local keyrings_dir="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
	local sources_dir="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
	local os_release="${OS_RELEASE_FILE:-/etc/os-release}"
	local lock_wait="${APT_LOCK_WAIT_SECONDS:-180}"
	local apt_opts=(-o "DPkg::Lock::Timeout=${lock_wait}")

	dpkg -s docker-ce >/dev/null 2>&1 && docker compose version >/dev/null 2>&1 && return 0

	export DEBIAN_FRONTEND=noninteractive
	# shellcheck disable=SC1090
	. "${os_release}" || return 1
	if [[ ! "${VERSION_CODENAME:-}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "install_webhost_docker_guest:: invalid VERSION_CODENAME" >&2
		return 1
	fi

	local architecture
	architecture="$(dpkg --print-architecture)" || return 1
	if [[ ! "${architecture}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "install_webhost_docker_guest:: invalid package architecture" >&2
		return 1
	fi

	apt-get "${apt_opts[@]}" update -qq || return 1
	apt-get "${apt_opts[@]}" install -y -qq ca-certificates curl || return 1
	install -m 0755 -d "${keyrings_dir}" "${sources_dir}" || return 1

	local key_temp
	key_temp="$(mktemp "${keyrings_dir}/docker.asc.XXXXXX")" || return 1
	if ! curl -fsSL "https://download.docker.com/linux/debian/gpg" -o "${key_temp}"; then
		rm -f "${key_temp}"
		return 1
	fi

	chmod 0644 "${key_temp}" || {
		rm -f "${key_temp}"
		return 1
	}

	mv -f "${key_temp}" "${keyrings_dir}/docker.asc" || {
		rm -f "${key_temp}"
		return 1
	}

	local sources_temp
	sources_temp="$(mktemp "${sources_dir}/docker.sources.XXXXXX")" || return 1
	# printf avoids heredoc breakage when sent through declare -f.
	if ! printf '%s\n' \
		'Types: deb' \
		'URIs: https://download.docker.com/linux/debian' \
		"Suites: ${VERSION_CODENAME}" \
		'Components: stable' \
		"Architectures: ${architecture}" \
		"Signed-By: ${keyrings_dir}/docker.asc" \
		>"${sources_temp}"; then
		rm -f "${sources_temp}"
		return 1
	fi

	mv -f "${sources_temp}" "${sources_dir}/docker.sources" || {
		rm -f "${sources_temp}"
		return 1
	}

	apt-get "${apt_opts[@]}" update -qq || return 1
	apt-get "${apt_opts[@]}" install -y -qq \
		docker-ce \
		docker-ce-cli \
		containerd.io \
		docker-buildx-plugin \
		docker-compose-plugin || return 1
	systemctl enable --now docker || return 1
	docker compose version >/dev/null || return 1

	return 0
}

# Run the Docker CE installer inside the CT.
#
# Returns:
# - Status of pct exec
install_webhost_docker() {
	pct exec "${VMID}" -- env \
		APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${APT_SOURCES_DIR}" \
		OS_RELEASE_FILE="${OS_RELEASE_FILE}" \
		APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS}" \
		bash -c "$(declare -f install_webhost_docker_guest); install_webhost_docker_guest"

	return $?
}

# Push docker-compose.yaml and app.env via pct push and start the Compose stack.
#
# Reads environment:
# - VMID, WEBHOST_STATE_TARGET, WEBHOST_COMPOSE_BASE64, WEBHOST_APP_ENV_BASE64
#
# Side Effects:
# - Creates and removes temporary files on the Proxmox node
# - Updates files under WEBHOST_STATE_TARGET/app inside the CT
# - Runs docker compose up -d --remove-orphans inside the CT
#
# Returns:
# - 0 on success
# - 1 on failure
sync_webhost_compose() {
	local app_dir="${WEBHOST_STATE_TARGET}/app"
	local compose_tmp
	compose_tmp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-webhost-compose.XXXXXX")" || return 1
	local app_env_tmp
	app_env_tmp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-webhost-env.XXXXXX")" || {
		rm -f "${compose_tmp}"
		return 1
	}

	if ! printf '%s' "${WEBHOST_COMPOSE_BASE64}" | base64 -d >"${compose_tmp}"; then
		rm -f "${compose_tmp}" "${app_env_tmp}"
		return 1
	fi

	chmod 0600 "${app_env_tmp}" || {
		rm -f "${compose_tmp}" "${app_env_tmp}"
		return 1
	}

	if [[ -n "${WEBHOST_APP_ENV_BASE64}" ]]; then
		if ! printf '%s' "${WEBHOST_APP_ENV_BASE64}" | base64 -d >"${app_env_tmp}"; then
			rm -f "${compose_tmp}" "${app_env_tmp}"
			return 1
		fi
	fi

	if ! pct push "${VMID}" "${compose_tmp}" "${app_dir}/docker-compose.yaml" --perms 0644; then
		rm -f "${compose_tmp}" "${app_env_tmp}"
		return 1
	fi

	if ! pct push "${VMID}" "${app_env_tmp}" "${app_dir}/app.env" --perms 0600; then
		rm -f "${compose_tmp}" "${app_env_tmp}"
		return 1
	fi

	rm -f "${compose_tmp}" "${app_env_tmp}"
	[[ "${WEBHOST_DEFER_COMPOSE}" == "1" ]] && return 0

	pct exec "${VMID}" -- docker compose \
		--project-directory "${app_dir}" \
		-f "${app_dir}/docker-compose.yaml" \
		up -d --remove-orphans || return 1

	return 0
}

# Publish the loopback web app through Tailscale Serve or Funnel.
#
# Reads environment:
# - VMID, WEBHOST_PORT, WEBHOST_MODE
#
# Side Effects:
# - Resets prior Funnel and Serve handlers inside the CT
# - Enables Tailscale Serve or Funnel for http://127.0.0.1:WEBHOST_PORT
#
# Returns:
# - 0 on success
# - 1 on failure
configure_webhost_publish() {
	local target="http://127.0.0.1:${WEBHOST_PORT}"

	# Clear any prior Funnel state without failing on tailnets where Funnel is disabled.
	pct exec "${VMID}" -- tailscale funnel reset >/dev/null 2>&1 || true
	pct exec "${VMID}" -- tailscale serve reset || return 1

	case "${WEBHOST_MODE}" in
	serve)
		pct exec "${VMID}" -- tailscale serve --bg "${target}" || return 1
		;;
	funnel)
		pct exec "${VMID}" -- tailscale funnel --bg "${target}" || return 1
		;;
	*)
		echo "configure_webhost_publish:: unsupported mode '${WEBHOST_MODE}'" >&2
		return 1
		;;
	esac

	return 0
}

# Run one-time bootstrap steps and uncached Compose and Tailscale publish sync.
#
# Returns:
# - 0 on success
# - 1 on failure
webhost_bootstrap() {
	bootstrap_step webhost_layout prepare_webhost_layout || return 1
	bootstrap_step webhost_tailscale_apt install_tailscale_apt || return 1
	bootstrap_step webhost_docker install_webhost_docker || return 1
	bootstrap_step webhost_tailscale_up bring_up_tailscale || return 1
	sync_webhost_compose || return 1
	configure_webhost_publish || return 1

	return 0
}

# Verify Tailscale publishing mode, Docker Compose containers, and loopback HTTP health.
#
# Reads environment:
# - VMID, WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_MODE, WEBHOST_STATE_TARGET
#
# Returns:
# - 0 when every check passes
# - 1 when any check fails
webhost_health() {
	_validate_webhost_settings || return 1
	tailscale_health || return 1

	case "${WEBHOST_MODE}" in
	serve)
		local serve_status
		serve_status="$(pct exec "${VMID}" -- tailscale serve status)" || {
			echo "webhost_health:: tailscale serve status failed" >&2
			return 1
		}

		if [[ "${serve_status}" != *"127.0.0.1:${WEBHOST_PORT}"* ]]; then
			echo "webhost_health:: Tailscale Serve target 127.0.0.1:${WEBHOST_PORT} not configured" >&2
			return 1
		fi

		local funnel_check
		funnel_check="$(pct exec "${VMID}" -- tailscale funnel status 2>/dev/null || true)"
		if [[ "${funnel_check}" == *"Funnel on"* ]]; then
			echo "webhost_health:: Tailscale Funnel is active while mode is serve" >&2
			return 1
		fi
		;;
	funnel)
		local funnel_status
		funnel_status="$(pct exec "${VMID}" -- tailscale funnel status)" || {
			echo "webhost_health:: tailscale funnel status failed" >&2
			return 1
		}

		if [[ "${funnel_status}" != *"127.0.0.1:${WEBHOST_PORT}"* || "${funnel_status}" != *"Funnel on"* ]]; then
			echo "webhost_health:: Tailscale Funnel target 127.0.0.1:${WEBHOST_PORT} is not active" >&2
			return 1
		fi
		;;
	esac

	if ! pct exec "${VMID}" -- systemctl is-active --quiet docker; then
		echo "webhost_health:: docker service is not active; rebuild with --force" >&2
		return 1
	fi

	[[ "${WEBHOST_DEFER_COMPOSE}" == "1" ]] && return 0

	local app_dir="${WEBHOST_STATE_TARGET}/app"
	local running
	running="$(pct exec "${VMID}" -- docker compose \
		--project-directory "${app_dir}" \
		-f "${app_dir}/docker-compose.yaml" \
		ps --status running --quiet)" || return 1
	if [[ -z "${running}" ]]; then
		echo "webhost_health:: no running Compose containers" >&2
		return 1
	fi

	if ! pct exec "${VMID}" -- curl -fsS \
		"http://127.0.0.1:${WEBHOST_PORT}${WEBHOST_HEALTH_PATH}" >/dev/null; then
		echo "webhost_health:: loopback health probe failed" >&2
		return 1
	fi

	return 0
}

# Sync optional local source_dir into the CT, build and start Compose, and run health checks.
#
# Reads environment:
# - WEBHOST_SOURCE_DIR, WEBHOST_STATE_TARGET, GUEST_USER, GUEST_NAME
#
# Side Effects:
# - Rsyncs WEBHOST_SOURCE_DIR to WEBHOST_STATE_TARGET/src on the guest
# - Runs docker compose up -d --build --remove-orphans on the guest
# - Runs guest_lxc_health to verify containers and loopback health
#
# Returns:
# - 0 when source_dir is unset or sync, build, and health succeed
# - 1 on failure
webhost_post_provision() {
	[[ -n "${WEBHOST_SOURCE_DIR:-}" ]] || return 0
	require_commands rsync || return 1

	local app_dir="${WEBHOST_STATE_TARGET}/app"
	local src_dir="${WEBHOST_STATE_TARGET}/src"

	echo "webhost_post_provision:: sync ${WEBHOST_SOURCE_DIR} to ${GUEST_NAME}:${src_dir}"
	remote_rsync "${GUEST_USER}" \
		--delete \
		--exclude='.git' \
		--exclude='node_modules' \
		--exclude='dist' \
		--exclude='.env' \
		--exclude='.env.*' \
		--exclude='data' \
		"${WEBHOST_SOURCE_DIR%/}/" \
		"${GUEST_NAME}:${src_dir}/" || return 1

	echo "webhost_post_provision:: build and start Compose stack on ${GUEST_NAME}"
	guest_ssh docker compose \
		--project-directory "${app_dir}" \
		-f "${app_dir}/docker-compose.yaml" \
		up -d --build --remove-orphans || return 1

	guest_lxc_health || return 1

	return 0
}
