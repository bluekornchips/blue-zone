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
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-${DEFAULT_OS_RELEASE_FILE}}"
APT_LOCK_WAIT_SECONDS="${APT_LOCK_WAIT_SECONDS:-${DEFAULT_APT_LOCK_WAIT_SECONDS}}"
SYSTEMD_UNITS_DIR="${SYSTEMD_UNITS_DIR:-/etc/systemd/system}"
DOCKER_APT_KEY_SHA256="${DOCKER_APT_KEY_SHA256:-${DEFAULT_DOCKER_APT_KEY_SHA256}}"
CLOUDFLARE_APT_KEY_SHA256="${CLOUDFLARE_APT_KEY_SHA256:-${DEFAULT_CLOUDFLARE_APT_KEY_SHA256}}"
NFTABLES_CONF="${NFTABLES_CONF:-/etc/nftables.conf}"
NFTABLES_DROPIN_DIR="${NFTABLES_DROPIN_DIR:-/etc/nftables.d}"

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
# - Chowns LXC_STATE_PATH to 100000:100000 with mode 0750
#
# Returns:
# - 0 on success
# - 1 on failure
webhost_prepare_state() {
	chown --no-dereference 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0750 "${LXC_STATE_PATH}" || return 1
	return 0
}

# Append Cloudflare Tunnel token and webhost payload entries for remote provisioning.
#
# Reads environment:
# - PVE_HOST, GUEST_VMID, CLOUDFLARE_TUNNEL_TOKEN
# - WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_SOURCE_DIR, WEBHOST_DATA_OWNER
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

	if [[ -z "${CLOUDFLARE_TUNNEL_TOKEN:-}" || "${CLOUDFLARE_TUNNEL_TOKEN}" == "CHANGEME" ]]; then
		echo "webhost_provision_env:: CLOUDFLARE_TUNNEL_TOKEN is required" >&2
		return 1
	fi

	GUEST_PROVISION_SECRETS+=("CLOUDFLARE_TUNNEL_TOKEN=${CLOUDFLARE_TUNNEL_TOKEN}")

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
	chmod 0750 "${state_target}" "${state_target}/src" || return 1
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

# Download an apt keyring, verify its SHA-256 digest, and write a deb822 sources file atomically.
#
# Inputs:
# - $1: keyring destination path
# - $2: keyring download URL
# - $3: expected SHA-256 hex digest of the keyring
# - $4: deb822 sources destination path
# - $5...: deb822 stanza lines
#
# Side Effects:
# - Creates parent directories and writes the keyring and sources files
#
# Returns:
# - 0 on success
# - 1 on download, checksum, or write failure
_webhost_write_apt_repo() {
	local keyring_dest="$1"
	local key_url="$2"
	local key_sha256="$3"
	local sources_dest="$4"
	shift 4

	if [[ ! "${key_sha256}" =~ ^[a-f0-9]{64}$ ]]; then
		echo "_webhost_write_apt_repo:: invalid keyring SHA-256 digest" >&2
		return 1
	fi

	install -m 0755 -d "${keyring_dest%/*}" "${sources_dest%/*}" || return 1

	local key_temp
	key_temp="$(mktemp "${keyring_dest}.XXXXXX")" || return 1
	if ! curl -fsSL "${key_url}" -o "${key_temp}"; then
		rm -f "${key_temp}"
		return 1
	fi

	if ! printf '%s  %s\n' "${key_sha256}" "${key_temp}" | sha256sum -c - >/dev/null; then
		rm -f "${key_temp}"
		echo "_webhost_write_apt_repo:: keyring SHA-256 mismatch for ${key_url}" >&2
		return 1
	fi

	chmod 0644 "${key_temp}" || {
		rm -f "${key_temp}"
		return 1
	}

	mv -f "${key_temp}" "${keyring_dest}" || {
		rm -f "${key_temp}"
		return 1
	}

	local sources_temp
	sources_temp="$(mktemp "${sources_dest}.XXXXXX")" || return 1
	# printf avoids heredoc breakage when sent through declare -f.
	if ! printf '%s\n' "$@" >"${sources_temp}"; then
		rm -f "${sources_temp}"
		return 1
	fi

	mv -f "${sources_temp}" "${sources_dest}" || {
		rm -f "${sources_temp}"
		return 1
	}

	return 0
}

# Install Docker CE, Compose plugin, rsync, and nftables inside the CT, and disable postfix.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, OS_RELEASE_FILE, APT_LOCK_WAIT_SECONDS
# - DOCKER_APT_KEY_SHA256
#
# Side Effects:
# - Writes Docker apt keyring and source definition
# - Installs Docker CE packages, rsync, and nftables, disables postfix, and enables docker.service
#
# Returns:
# - 0 on success
# - 1 on failure
install_webhost_docker_guest() {
	local apt_opts=(-o "DPkg::Lock::Timeout=${APT_LOCK_WAIT_SECONDS}")

	if dpkg -s docker-ce >/dev/null 2>&1 &&
		docker compose version >/dev/null 2>&1 &&
		command -v rsync >/dev/null 2>&1 &&
		command -v nft >/dev/null 2>&1; then
		return 0
	fi

	export DEBIAN_FRONTEND=noninteractive
	# shellcheck disable=SC1090
	. "${OS_RELEASE_FILE}" || return 1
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
	apt-get "${apt_opts[@]}" install -y -qq ca-certificates curl rsync nftables || return 1
	if systemctl list-unit-files postfix.service >/dev/null 2>&1; then
		systemctl disable --now postfix >/dev/null 2>&1 || true
	fi

	_webhost_write_apt_repo \
		"${APT_KEYRINGS_DIR}/docker.asc" \
		"https://download.docker.com/linux/debian/gpg" \
		"${DOCKER_APT_KEY_SHA256}" \
		"${APT_SOURCES_DIR}/docker.sources" \
		'Types: deb' \
		'URIs: https://download.docker.com/linux/debian' \
		"Suites: ${VERSION_CODENAME}" \
		'Components: stable' \
		"Architectures: ${architecture}" \
		"Signed-By: ${APT_KEYRINGS_DIR}/docker.asc" || return 1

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
		DOCKER_APT_KEY_SHA256="${DOCKER_APT_KEY_SHA256}" \
		bash -c "$(declare -f _webhost_write_apt_repo install_webhost_docker_guest); install_webhost_docker_guest"

	return $?
}

# Install cloudflared inside the CT from Cloudflare's official Debian repo.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, APT_LOCK_WAIT_SECONDS
# - CLOUDFLARE_APT_KEY_SHA256
#
# Side Effects:
# - Writes Cloudflare apt keyring and source definition
# - Installs the cloudflared package
#
# Returns:
# - 0 on success
# - 1 on failure
install_webhost_cloudflared_guest() {
	local apt_opts=(-o "DPkg::Lock::Timeout=${APT_LOCK_WAIT_SECONDS}")

	dpkg -s cloudflared >/dev/null 2>&1 && command -v cloudflared >/dev/null 2>&1 && return 0

	export DEBIAN_FRONTEND=noninteractive
	apt-get "${apt_opts[@]}" update -qq || return 1
	apt-get "${apt_opts[@]}" install -y -qq ca-certificates curl || return 1
	_webhost_write_apt_repo \
		"${APT_KEYRINGS_DIR}/cloudflare-public-v2.gpg" \
		"https://pkg.cloudflare.com/cloudflare-public-v2.gpg" \
		"${CLOUDFLARE_APT_KEY_SHA256}" \
		"${APT_SOURCES_DIR}/cloudflared.sources" \
		'Types: deb' \
		'URIs: https://pkg.cloudflare.com/cloudflared' \
		'Suites: any' \
		'Components: main' \
		"Signed-By: ${APT_KEYRINGS_DIR}/cloudflare-public-v2.gpg" || return 1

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
		CLOUDFLARE_APT_KEY_SHA256="${CLOUDFLARE_APT_KEY_SHA256}" \
		bash -c "$(declare -f _webhost_write_apt_repo install_webhost_cloudflared_guest); install_webhost_cloudflared_guest"

	return $?
}

# Write the sandboxed cloudflared systemd unit inside the CT and restart the service.
#
# Reads environment:
# - WEBHOST_STATE_TARGET, SYSTEMD_UNITS_DIR
#
# Side Effects:
# - Ensures the unprivileged cloudflared user and group exist
# - Writes cloudflared.service reading TUNNEL_TOKEN from WEBHOST_STATE_TARGET/cloudflared/token.env
# - Reloads systemd and enables and restarts cloudflared.service
#
# Returns:
# - 0 on success
# - 1 on failure
configure_webhost_cloudflared_guest() {
	local state_target="${WEBHOST_STATE_TARGET:-/var/lib/webhost}"
	local units_dir="${SYSTEMD_UNITS_DIR:-/etc/systemd/system}"

	if ! getent group cloudflared >/dev/null 2>&1; then
		groupadd --system cloudflared || return 1
	fi

	if ! getent passwd cloudflared >/dev/null 2>&1; then
		useradd --system --home "${state_target}/cloudflared" \
			--shell /usr/sbin/nologin --gid cloudflared \
			--no-create-home cloudflared || return 1
	fi

	if [[ -d "${state_target}" ]]; then
		chmod 0750 "${state_target}" || return 1
	fi

	if [[ -d "${state_target}/src" ]]; then
		chown -R root:root "${state_target}/src" || return 1
		chmod 0750 "${state_target}/src" || return 1
	fi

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
		'User=cloudflared' \
		'Group=cloudflared' \
		"EnvironmentFile=${state_target}/cloudflared/token.env" \
		'ExecStart=/usr/bin/cloudflared tunnel --no-autoupdate --metrics 127.0.0.1:0 run' \
		'Restart=on-failure' \
		'RestartSec=5s' \
		'NoNewPrivileges=yes' \
		'PrivateTmp=yes' \
		'ProtectSystem=strict' \
		'ProtectHome=yes' \
		'CapabilityBoundingSet=' \
		'AmbientCapabilities=' \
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
	systemctl enable cloudflared || return 1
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

# Write and load the in-guest nftables LAN isolation ruleset inside the CT.
#
# Reads environment:
# - GATEWAY, WEBHOST_PORT, NFTABLES_CONF, NFTABLES_DROPIN_DIR
#
# Side Effects:
# - Writes blue-zone-webhost.nft and nftables.conf
# - Loads the ruleset with nft -f and enables nftables.service
#
# Returns:
# - 0 on success
# - 1 on failure
configure_webhost_firewall_guest() {
	local gateway="${GATEWAY:-}"
	local port="${WEBHOST_PORT:-4173}"
	local nft_conf="${NFTABLES_CONF:-/etc/nftables.conf}"
	local dropin_dir="${NFTABLES_DROPIN_DIR:-/etc/nftables.d}"

	if [[ ! "${gateway}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
		echo "configure_webhost_firewall_guest:: invalid GATEWAY '${gateway}'" >&2
		return 1
	fi

	if [[ ! "${port}" =~ ^[1-9][0-9]*$ ]]; then
		echo "configure_webhost_firewall_guest:: invalid WEBHOST_PORT '${port}'" >&2
		return 1
	fi

	if ! command -v nft >/dev/null 2>&1; then
		export DEBIAN_FRONTEND=noninteractive
		apt-get update -qq || return 1
		apt-get install -y -qq nftables || return 1
	fi

	if systemctl is-active --quiet postfix 2>/dev/null; then
		systemctl disable --now postfix >/dev/null 2>&1 || true
	fi

	install -m 0755 -d "${dropin_dir}" "${nft_conf%/*}" || return 1

	local dropin_temp
	dropin_temp="$(mktemp "${dropin_dir}/blue-zone-webhost.nft.XXXXXX")" || return 1
	if ! printf '%s\n' \
		'table inet blue_zone_webhost {' \
		'	chain input {' \
		'		type filter hook input priority filter; policy drop;' \
		'		iifname "lo" accept' \
		'		ct state established,related accept' \
		'		ct state invalid drop' \
		'		ip protocol icmp accept' \
		'		ip6 nexthdr ipv6-icmp accept' \
		'		iifname "eth0" tcp dport 22 accept' \
		'	}' \
		'' \
		'	chain forward {' \
		'		type filter hook forward priority filter - 10; policy accept;' \
		'		ct state established,related accept' \
		'		ct state invalid drop' \
		'		oifname != "eth0" accept' \
		"		ip daddr ${gateway} udp dport 53 accept" \
		"		ip daddr ${gateway} tcp dport 53 accept" \
		'		ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 127.0.0.0/8 } drop' \
		'		ip6 daddr { fc00::/7, fe80::/10, ::1/128 } drop' \
		'	}' \
		'' \
		'	chain output {' \
		'		type filter hook output priority filter; policy accept;' \
		'		ct state established,related accept' \
		'		ct state invalid drop' \
		'		ip protocol icmp accept' \
		'		ip6 nexthdr ipv6-icmp accept' \
		"		meta skuid \"cloudflared\" oifname \"lo\" tcp dport != ${port} drop" \
		'		meta skuid "cloudflared" oifname != "lo" ip daddr 172.16.0.0/12 drop' \
		'		oifname "lo" accept' \
		'		oifname != "eth0" ip daddr 172.16.0.0/12 accept' \
		"		ip daddr ${gateway} udp dport 53 accept" \
		"		ip daddr ${gateway} tcp dport 53 accept" \
		'		oifname "eth0" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } drop' \
		'		oifname "eth0" ip6 daddr { fc00::/7, fe80::/10 } drop' \
		'	}' \
		'}' \
		>"${dropin_temp}"; then
		rm -f "${dropin_temp}"
		return 1
	fi

	chmod 0644 "${dropin_temp}" || {
		rm -f "${dropin_temp}"
		return 1
	}

	mv -f "${dropin_temp}" "${dropin_dir}/blue-zone-webhost.nft" || {
		rm -f "${dropin_temp}"
		return 1
	}

	local conf_temp
	conf_temp="$(mktemp "${nft_conf}.XXXXXX")" || return 1
	if ! printf '%s\n' \
		'#!/usr/sbin/nft -f' \
		'' \
		'table inet blue_zone_webhost' \
		'delete table inet blue_zone_webhost' \
		'' \
		"include \"${dropin_dir}/*.nft\"" \
		>"${conf_temp}"; then
		rm -f "${conf_temp}"
		return 1
	fi

	chmod 0644 "${conf_temp}" || {
		rm -f "${conf_temp}"
		return 1
	}

	mv -f "${conf_temp}" "${nft_conf}" || {
		rm -f "${conf_temp}"
		return 1
	}

	nft -f "${nft_conf}" || return 1
	systemctl enable --now nftables || return 1

	return 0
}

# Run the in-guest nftables firewall setup inside the CT.
#
# Reads environment:
# - VMID, GATEWAY, WEBHOST_PORT, NFTABLES_CONF, NFTABLES_DROPIN_DIR
#
# Returns:
# - Status of pct exec
configure_webhost_firewall() {
	pct exec "${VMID}" -- env \
		GATEWAY="${GATEWAY:-}" \
		WEBHOST_PORT="${WEBHOST_PORT}" \
		NFTABLES_CONF="${NFTABLES_CONF}" \
		NFTABLES_DROPIN_DIR="${NFTABLES_DROPIN_DIR}" \
		bash -c "$(declare -f configure_webhost_firewall_guest); configure_webhost_firewall_guest"

	return $?
}

# Push docker-compose.yaml and app.env via pct push and start the Compose stack.
#
# Reads environment:
# - VMID, WEBHOST_STATE_TARGET, WEBHOST_COMPOSE_BASE64, WEBHOST_APP_ENV_BASE64, WEBHOST_DEFER_COMPOSE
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

# Run the ordered webhost bootstrap steps, then sync Compose, Cloudflare Tunnel, and firewall.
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
	configure_webhost_firewall || return 1

	return 0
}

# Verify cloudflared, Docker, nftables, Compose containers, and loopback HTTP health.
#
# Reads environment:
# - VMID, WEBHOST_PORT, WEBHOST_HEALTH_PATH, WEBHOST_STATE_TARGET, WEBHOST_DEFER_COMPOSE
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

	if ! pct exec "${VMID}" -- systemctl is-active --quiet nftables; then
		echo "webhost_health:: nftables service is not active; rebuild with --force" >&2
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
		--no-owner \
		--no-group \
		--chmod=Du=rwx,Dg=rx,Do=rx,Fu=rw,Fg=r,Fo=r \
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
