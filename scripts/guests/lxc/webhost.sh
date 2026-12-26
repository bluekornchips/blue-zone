#!/usr/bin/env bash
#
# Webhost LXC profile: Docker Compose on loopback published through
# Cloudflare Tunnel with Cloudflare Zero Trust Access.
#

WEBHOST_PORT="${WEBHOST_PORT:-${DEFAULT_WEBHOST_PORT}}"
WEBHOST_HEALTH_PATH="${WEBHOST_HEALTH_PATH:-${DEFAULT_WEBHOST_HEALTH_PATH}}"
WEBHOST_STATE_TARGET="${WEBHOST_STATE_TARGET:-${DEFAULT_WEBHOST_STATE_TARGET}}"
WEBHOST_SOURCE_DIR="${WEBHOST_SOURCE_DIR:-}"
WEBHOST_DATA_OWNER="${WEBHOST_DATA_OWNER:-}"
WEBHOST_DEFER_COMPOSE="${WEBHOST_DEFER_COMPOSE:-0}"
WEBHOST_COMPOSE_BASE64="${WEBHOST_COMPOSE_BASE64:-}"
WEBHOST_APP_ENV_BASE64="${WEBHOST_APP_ENV_BASE64:-}"
CLOUDFLARE_TUNNEL_TOKEN="${CLOUDFLARE_TUNNEL_TOKEN:-}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS:-180}"
SYSTEMD_UNITS_DIR="${SYSTEMD_UNITS_DIR:-/etc/systemd/system}"

# Validate WEBHOST_PORT and WEBHOST_HEALTH_PATH locally so the
# module works when bundled remotely without scripts/lib/validate.sh.
#
# Reads environment:
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH
#
# Returns:
# - 0 when all webhost settings are valid
# - 1 otherwise
_validate_webhost_settings() {
	if [[ ! "${WEBHOST_PORT}" =~ ^[1-9][0-9]*$ ]] ||
		[[ "${#WEBHOST_PORT}" -gt 5 ]] ||
		((10#${WEBHOST_PORT} < 1 || 10#${WEBHOST_PORT} > 65535)); then
		echo "_validate_webhost_settings:: invalid WEBHOST_PORT '${WEBHOST_PORT}'" >&2
		return 1
	fi

	local path_pattern='^/[A-Za-z0-9._/@:-]*$'
	if [[ ! "${WEBHOST_HEALTH_PATH}" =~ ${path_pattern} ]]; then
		echo "_validate_webhost_settings:: invalid WEBHOST_HEALTH_PATH '${WEBHOST_HEALTH_PATH}'" >&2
		return 1
	fi

	return 0
}

# Set default memory, core, and rootfs sizes for a webhost LXC.
#
# Side Effects:
# - Sets GUEST_CONFIG_MEMORY_DEFAULT, GUEST_CONFIG_CORES_DEFAULT,
#   and GUEST_CONFIG_LXC_ROOTFS_GB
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
#   GUEST_CONFIG_WEBHOST_SOURCE_DIR, GUEST_CONFIG_WEBHOST_DATA_OWNER,
#   and clears GUEST_CONFIG_SERVICES
#
# Returns:
# - 0 when the webhost object is valid or absent
# - 1 otherwise
webhost_parse_config() {
	local config="$1"
	local section_type
	section_type="$(jq -er '(.webhost // {}) | type' "${config}")" || return 1
	if [[ "${section_type}" != "object" ]]; then
		echo "load_guest_config:: webhost must be an object" >&2
		return 1
	fi

	local unknown_keys
	unknown_keys="$(jq -r \
		'(.webhost // {}) | (keys - ["port", "health_path", "source_dir", "data_owner"]) | join(",")' \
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
	local path_pattern='^/[A-Za-z0-9._/@:-]*$'
	if [[ ! "${health_path}" =~ ${path_pattern} ]]; then
		echo "load_guest_config:: invalid webhost.health_path '${health_path}'" >&2
		return 1
	fi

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
	GUEST_CONFIG_WEBHOST_SOURCE_DIR="${source_dir}"
	GUEST_CONFIG_WEBHOST_DATA_OWNER="${data_owner}"
	return 0
}

# Print the Proxmox LXC features required for Docker inside an unprivileged CT.
#
# Outputs:
# - Prints DEFAULT_WEBHOST_FEATURES on stdout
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
# - Sets MOUNT_TARGET to WEBHOST_STATE_TARGET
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
# - Chowns LXC_STATE_PATH to 100000:100000 with mode 0755
#
# Returns:
# - 0 on success
# - 1 on failure
webhost_prepare_state() {
	chown 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0755 "${LXC_STATE_PATH}" || return 1
	return 0
}

# Append Cloudflare Tunnel token and webhost payload entries for remote provisioning.
#
# Reads environment:
# - PVE_HOST, GUEST_VMID, WEBHOST_PORT, WEBHOST_HEALTH_PATH
#
# Side Effects:
# - Appends CLOUDFLARE_TUNNEL_TOKEN and optional WEBHOST_APP_ENV_BASE64 to GUEST_PROVISION_SECRETS
# - Appends Compose payload and webhost settings to GUEST_PROVISION_ENV
#
# Returns:
# - 0 when secrets and compose inputs are valid
# - 1 otherwise
webhost_provision_env() {
	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")" || return 1

	local secrets_path="${guest_root}/webhost/secrets.env"
	if [[ ! -f "${secrets_path}" ]]; then
		echo "webhost_provision_env:: missing ${secrets_path}" >&2
		return 1
	fi

	CLOUDFLARE_TUNNEL_TOKEN=""
	load_secrets_env "${secrets_path}" || return 1
	if [[ -z "${CLOUDFLARE_TUNNEL_TOKEN}" || "${CLOUDFLARE_TUNNEL_TOKEN}" == "CHANGEME" ]]; then
		echo "webhost_provision_env:: CLOUDFLARE_TUNNEL_TOKEN is required in ${secrets_path}" >&2
		return 1
	fi

	GUEST_PROVISION_SECRETS+=("CLOUDFLARE_TUNNEL_TOKEN=${CLOUDFLARE_TUNNEL_TOKEN}")

	local compose_path="${guest_root}/webhost/docker-compose.yaml"
	if [[ ! -f "${compose_path}" ]]; then
		echo "webhost_provision_env:: missing ${compose_path}" >&2
		return 1
	fi

	local compose_b64
	compose_b64="$(base64 <"${compose_path}" | tr -d '\n')" || return 1

	local app_env_path="${guest_root}/webhost/app.env"
	if [[ -f "${app_env_path}" ]]; then
		if [[ -z "$(find "${app_env_path}" -maxdepth 0 -perm 600)" ]]; then
			echo "webhost_provision_env:: ${app_env_path} must be mode 0600" >&2
			return 1
		fi

		local app_env_b64
		app_env_b64="$(base64 <"${app_env_path}" | tr -d '\n')" || return 1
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
		"WEBHOST_DATA_OWNER=${WEBHOST_DATA_OWNER:-}"
		"WEBHOST_DEFER_COMPOSE=${defer_compose}"
	)
	return 0
}

# Validate Cloudflare Tunnel token, webhost settings, and encoded Compose files.
#
# Reads environment:
# - CLOUDFLARE_TUNNEL_TOKEN, WEBHOST_COMPOSE_BASE64, WEBHOST_APP_ENV_BASE64
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_DATA_OWNER
#
# Returns:
# - 0 when preflight passes
# - 1 otherwise
webhost_preflight() {
	if [[ -z "${CLOUDFLARE_TUNNEL_TOKEN}" || "${CLOUDFLARE_TUNNEL_TOKEN}" == "CHANGEME" ]]; then
		echo "webhost_preflight:: CLOUDFLARE_TUNNEL_TOKEN is required" >&2
		return 1
	fi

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

# No host devices are required for Cloudflare Tunnel and Docker Compose.
#
# Returns:
# - 0 always
webhost_attach_devices() {
	return 0
}

# Create durable webhost subdirectories inside the CT.
#
# Reads environment:
# - WEBHOST_STATE_TARGET, WEBHOST_DATA_OWNER
#
# Side Effects:
# - Creates cloudflared, app, data, and src directories under WEBHOST_STATE_TARGET
#
# Returns:
# - 0 on success
# - 1 on failure
prepare_webhost_layout_guest() {
	local state_target="${WEBHOST_STATE_TARGET:-/var/lib/webhost}"
	local data_owner="${WEBHOST_DATA_OWNER:-}"

	mkdir -p "${state_target}/cloudflared" "${state_target}/app" "${state_target}/data" "${state_target}/src" || return 1
	chmod 0700 "${state_target}/cloudflared" "${state_target}/app" || return 1
	if [[ -n "${data_owner}" ]]; then
		chown "${data_owner}" "${state_target}/data" || return 1
		chmod 0750 "${state_target}/data" || return 1
	fi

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

# Install Docker CE, Compose plugin, and rsync inside the CT from Docker's Debian repo.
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

	dpkg -s docker-ce >/dev/null 2>&1 && docker compose version >/dev/null 2>&1 && command -v rsync >/dev/null 2>&1 && return 0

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
	apt-get "${apt_opts[@]}" install -y -qq ca-certificates curl rsync || return 1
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

# Install cloudflared inside the CT from Cloudflare's official Debian repo.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, APT_LOCK_WAIT_SECONDS
#
# Side Effects:
# - Writes Cloudflare apt keyring and source definition
# - Installs the cloudflared package
#
# Returns:
# - 0 on success
# - 1 on failure
install_webhost_cloudflared_guest() {
	local keyrings_dir="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
	local sources_dir="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
	local lock_wait="${APT_LOCK_WAIT_SECONDS:-180}"
	local apt_opts=(-o "DPkg::Lock::Timeout=${lock_wait}")

	dpkg -s cloudflared >/dev/null 2>&1 && command -v cloudflared >/dev/null 2>&1 && return 0

	export DEBIAN_FRONTEND=noninteractive
	apt-get "${apt_opts[@]}" update -qq || return 1
	apt-get "${apt_opts[@]}" install -y -qq ca-certificates curl || return 1
	install -m 0755 -d "${keyrings_dir}" "${sources_dir}" || return 1

	local key_temp
	key_temp="$(mktemp "${keyrings_dir}/cloudflare-public-v2.gpg.XXXXXX")" || return 1
	if ! curl -fsSL "https://pkg.cloudflare.com/cloudflare-public-v2.gpg" -o "${key_temp}"; then
		rm -f "${key_temp}"
		return 1
	fi

	chmod 0644 "${key_temp}" || {
		rm -f "${key_temp}"
		return 1
	}

	mv -f "${key_temp}" "${keyrings_dir}/cloudflare-public-v2.gpg" || {
		rm -f "${key_temp}"
		return 1
	}

	local sources_temp
	sources_temp="$(mktemp "${sources_dir}/cloudflared.sources.XXXXXX")" || return 1
	# printf avoids heredoc breakage when sent through declare -f.
	if ! printf '%s\n' \
		'Types: deb' \
		'URIs: https://pkg.cloudflare.com/cloudflared' \
		'Suites: any' \
		'Components: main' \
		"Signed-By: ${keyrings_dir}/cloudflare-public-v2.gpg" \
		>"${sources_temp}"; then
		rm -f "${sources_temp}"
		return 1
	fi

	mv -f "${sources_temp}" "${sources_dir}/cloudflared.sources" || {
		rm -f "${sources_temp}"
		return 1
	}

	apt-get "${apt_opts[@]}" update -qq || return 1
	apt-get "${apt_opts[@]}" install -y -qq cloudflared || return 1

	return 0
}

# Run the cloudflared installer inside the CT.
#
# Returns:
# - Status of pct exec
install_webhost_cloudflared() {
	pct exec "${VMID}" -- env \
		APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${APT_SOURCES_DIR}" \
		APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS}" \
		bash -c "$(declare -f install_webhost_cloudflared_guest); install_webhost_cloudflared_guest"

	return $?
}

# Write the cloudflared systemd unit inside the CT and restart the service.
#
# Reads environment:
# - WEBHOST_STATE_TARGET, SYSTEMD_UNITS_DIR
#
# Side Effects:
# - Writes cloudflared.service reading TUNNEL_TOKEN from WEBHOST_STATE_TARGET/cloudflared/token.env
# - Reloads systemd and enables and restarts cloudflared.service
#
# Returns:
# - 0 on success
# - 1 on failure
configure_webhost_cloudflared_guest() {
	local state_target="${WEBHOST_STATE_TARGET:-/var/lib/webhost}"
	local units_dir="${SYSTEMD_UNITS_DIR:-/etc/systemd/system}"
	local unit_temp
	unit_temp="$(mktemp "${units_dir}/cloudflared.service.XXXXXX")" || return 1

	# printf avoids heredoc breakage when sent through declare -f.
	if ! printf '%s\n' \
		'[Unit]' \
		'Description=Cloudflare Tunnel' \
		'After=network-online.target docker.service' \
		'Wants=network-online.target' \
		'' \
		'[Service]' \
		'Type=simple' \
		"EnvironmentFile=${state_target}/cloudflared/token.env" \
		'ExecStart=/usr/bin/cloudflared tunnel --no-autoupdate run' \
		'Restart=on-failure' \
		'RestartSec=5s' \
		'' \
		'[Install]' \
		'WantedBy=multi-user.target' \
		>"${unit_temp}"; then
		rm -f "${unit_temp}"
		return 1
	fi

	chmod 0644 "${unit_temp}" || {
		rm -f "${unit_temp}"
		return 1
	}

	mv -f "${unit_temp}" "${units_dir}/cloudflared.service" || {
		rm -f "${unit_temp}"
		return 1
	}

	systemctl daemon-reload || return 1
	systemctl enable --now cloudflared || return 1
	systemctl restart cloudflared || return 1

	return 0
}

# Push the mode 0600 tunnel token file and start cloudflared inside the CT.
#
# Reads environment:
# - VMID, WEBHOST_STATE_TARGET, CLOUDFLARE_TUNNEL_TOKEN, SYSTEMD_UNITS_DIR
#
# Side Effects:
# - Creates and removes a temporary token file on the Proxmox node
# - Pushes token.env to WEBHOST_STATE_TARGET/cloudflared/token.env with mode 0600
# - Installs and restarts cloudflared.service inside the CT
#
# Returns:
# - 0 on success
# - 1 on failure
configure_webhost_cloudflared() {
	local token_tmp
	token_tmp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-cf-token.XXXXXX")" || return 1
	chmod 0600 "${token_tmp}" || {
		rm -f "${token_tmp}"
		return 1
	}

	if ! printf 'TUNNEL_TOKEN=%s\n' "${CLOUDFLARE_TUNNEL_TOKEN}" >"${token_tmp}"; then
		rm -f "${token_tmp}"
		return 1
	fi

	if ! pct push "${VMID}" "${token_tmp}" "${WEBHOST_STATE_TARGET}/cloudflared/token.env" --perms 0600; then
		rm -f "${token_tmp}"
		return 1
	fi

	rm -f "${token_tmp}"

	pct exec "${VMID}" -- env \
		WEBHOST_STATE_TARGET="${WEBHOST_STATE_TARGET}" \
		SYSTEMD_UNITS_DIR="${SYSTEMD_UNITS_DIR}" \
		bash -c "$(declare -f configure_webhost_cloudflared_guest); configure_webhost_cloudflared_guest"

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

# Run the ordered webhost bootstrap steps, then sync Compose and Cloudflare Tunnel.
#
# Returns:
# - 0 on success
# - 1 on failure
webhost_bootstrap() {
	bootstrap_step webhost_layout prepare_webhost_layout || return 1
	bootstrap_step webhost_docker install_webhost_docker || return 1
	bootstrap_step webhost_cloudflared_apt install_webhost_cloudflared || return 1
	sync_webhost_compose || return 1
	configure_webhost_cloudflared || return 1

	return 0
}

# Verify cloudflared, Docker, Compose containers, and loopback HTTP health.
#
# Reads environment:
# - VMID, WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_STATE_TARGET
#
# Returns:
# - 0 when every check passes
# - 1 when any check fails
webhost_health() {
	_validate_webhost_settings || return 1

	if ! pct exec "${VMID}" -- systemctl is-active --quiet cloudflared; then
		echo "webhost_health:: cloudflared service is not active; rebuild with --force" >&2
		return 1
	fi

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
		--retry 15 --retry-delay 1 --retry-connrefused \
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
