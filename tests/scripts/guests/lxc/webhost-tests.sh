#!/usr/bin/env bats
#
# Tests for scripts/guests/lxc/webhost.sh profile helpers.
#

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	_setup_fake_root
	# shellcheck disable=SC1091
	source "${REPO_ROOT}/scripts/lib/common.sh"
	# shellcheck disable=SC1091
	source "${REPO_ROOT}/scripts/guests/lxc/webhost.sh"

	VMID="105"
	TEST_PVE_HOST="test-pve"
	PVE_HOST="${TEST_PVE_HOST}"
	GUEST_VMID="105"
	GUEST_NAME="web-host"
	GUEST_USER="root"
	LXC_PROFILE="webhost"
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	CLOUDFLARE_TUNNEL_TOKEN="cf-test-token"
	WEBHOST_PORT="4173"
	WEBHOST_HEALTH_PATH="/api/health"
	WEBHOST_STATE_TARGET="/var/lib/webhost"
	WEBHOST_SOURCE_DIR=""
	WEBHOST_DATA_OWNER=""
	WEBHOST_DEFER_COMPOSE="0"
	WEBHOST_COMPOSE_BASE64="$(printf 'services:\n  app:\n    image: example:latest\n' | base64 | tr -d '\n')"
	WEBHOST_APP_ENV_BASE64=""
	export VMID TEST_PVE_HOST PVE_HOST GUEST_VMID GUEST_NAME GUEST_USER LXC_PROFILE
	export BLUE_ZONE_HOME CLOUDFLARE_TUNNEL_TOKEN
	export WEBHOST_PORT WEBHOST_HEALTH_PATH WEBHOST_STATE_TARGET
	export WEBHOST_SOURCE_DIR WEBHOST_DATA_OWNER WEBHOST_DEFER_COMPOSE
	export WEBHOST_COMPOSE_BASE64 WEBHOST_APP_ENV_BASE64

	return 0
}

# Stage webhost secrets.env, docker-compose.yaml, and optional app.env.
#
# Inputs:
# - $1: optional mode; pass without_app_env to omit app.env
#
# Side Effects:
# - Creates webhost/secrets.env, webhost/docker-compose.yaml, and optional webhost/app.env
#
# Returns:
# - 0 always
_write_webhost_files() {
	local dir="${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/${GUEST_VMID}/webhost"
	mkdir -p "${dir}"
	printf 'CLOUDFLARE_TUNNEL_TOKEN=cf-test-token\n' >"${dir}/secrets.env"
	chmod 0600 "${dir}/secrets.env"
	cat >"${dir}/docker-compose.yaml" <<'EOF'
services:
  app:
    image: example:latest
    ports:
      - "127.0.0.1:4173:4173"
EOF
	if [[ "${1:-with_app_env}" == "with_app_env" ]]; then
		printf 'APP_SECRET=unit-test-secret\n' >"${dir}/app.env"
		chmod 0600 "${dir}/app.env"
	fi

	return 0
}

@test "webhost_resource_defaults:: uses Webhost defaults" {
	webhost_resource_defaults
	[[ "${GUEST_CONFIG_MEMORY_DEFAULT}" == "2048" ]]
	[[ "${GUEST_CONFIG_CORES_DEFAULT}" == "2" ]]
	[[ "${GUEST_CONFIG_LXC_ROOTFS_GB}" == "16" ]]
}

@test "webhost_parse_config:: applies defaults when webhost object is absent" {
	local config="${FAKE_ROOT}/config.json"
	printf '{"type":"lxc","profile":"webhost"}\n' >"${config}"

	webhost_parse_config "${config}"
	[[ "${GUEST_CONFIG_SERVICES}" == "" ]]
	[[ "${GUEST_CONFIG_WEBHOST_PORT}" == "4173" ]]
	[[ "${GUEST_CONFIG_WEBHOST_HEALTH_PATH}" == "/api/health" ]]
}

@test "webhost_parse_config:: parses custom port and health_path" {
	local config="${FAKE_ROOT}/config.json"
	cat >"${config}" <<'EOF'
{
  "webhost": {
    "port": 8080,
    "health_path": "/healthz"
  }
}
EOF

	webhost_parse_config "${config}"
	[[ "${GUEST_CONFIG_WEBHOST_PORT}" == "8080" ]]
	[[ "${GUEST_CONFIG_WEBHOST_HEALTH_PATH}" == "/healthz" ]]
}

@test "webhost_parse_config:: rejects unknown webhost keys" {
	local config="${FAKE_ROOT}/config.json"
	printf '{"webhost":{"unknown":true}}\n' >"${config}"

	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsupported webhost key"* ]]
}

@test "webhost_parse_config:: rejects invalid port and health_path" {
	local config="${FAKE_ROOT}/config.json"

	printf '{"webhost":{"port":70000}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"webhost.port"* ]]

	printf '{"webhost":{"health_path":"api/health"}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"invalid webhost.health_path"* ]]
}

@test "webhost_features:: enables keyctl and nesting" {
	run webhost_features
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "keyctl=1,nesting=1" ]]
}

@test "webhost_provision_env:: stages compose in env and tunnel token plus 0600 app.env in secrets" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files

	webhost_provision_env
	local env_joined
	env_joined="$(printf '%s\n' "${GUEST_PROVISION_ENV[@]}")"
	local secrets_joined
	secrets_joined="$(printf '%s\n' "${GUEST_PROVISION_SECRETS[@]}")"
	[[ "${secrets_joined}" == *"CLOUDFLARE_TUNNEL_TOKEN=cf-test-token"* ]]
	[[ "${secrets_joined}" == *"WEBHOST_APP_ENV_BASE64="* ]]
	[[ "${env_joined}" != *"APP_SECRET"* ]]
	[[ "${env_joined}" != *"cf-test-token"* ]]
	[[ "${env_joined}" == *"WEBHOST_COMPOSE_BASE64="* ]]
	[[ "${env_joined}" == *"WEBHOST_PORT=4173"* ]]
}

@test "webhost_provision_env:: fails when CLOUDFLARE_TUNNEL_TOKEN is placeholder" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files
	CLOUDFLARE_TUNNEL_TOKEN="CHANGEME"
	export CLOUDFLARE_TUNNEL_TOKEN

	run webhost_provision_env
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"CLOUDFLARE_TUNNEL_TOKEN is required"* ]]
}

@test "webhost_provision_env:: fails when docker-compose.yaml is missing" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files without_app_env
	rm -f "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/${GUEST_VMID}/webhost/docker-compose.yaml"

	run webhost_provision_env
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"docker-compose.yaml"* ]]
}

@test "webhost_provision_env:: rejects app.env that is not mode 0600" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files
	chmod 0644 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/${GUEST_VMID}/webhost/app.env"

	run webhost_provision_env
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must be mode 0600"* ]]
}

@test "webhost_preflight:: requires valid token, compose base64, and settings" {
	WEBHOST_COMPOSE_BASE64=""
	export WEBHOST_COMPOSE_BASE64

	run webhost_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"WEBHOST_COMPOSE_BASE64 is required"* ]]

	WEBHOST_COMPOSE_BASE64="$(printf 'services: {}\n' | base64 | tr -d '\n')"
	CLOUDFLARE_TUNNEL_TOKEN="CHANGEME"
	export WEBHOST_COMPOSE_BASE64 CLOUDFLARE_TUNNEL_TOKEN

	run webhost_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"CLOUDFLARE_TUNNEL_TOKEN is required"* ]]
}

@test "webhost_attach_devices:: requires no host devices" {
	run webhost_attach_devices
	[[ "${status}" -eq 0 ]]
}

@test "prepare_webhost_layout_guest:: creates durable state directories" {
	WEBHOST_STATE_TARGET="${FAKE_ROOT}/var/lib/webhost"
	export WEBHOST_STATE_TARGET

	run prepare_webhost_layout_guest
	[[ "${status}" -eq 0 ]]
	[[ -d "${WEBHOST_STATE_TARGET}/cloudflared" ]]
	[[ -d "${WEBHOST_STATE_TARGET}/app" ]]
	[[ -d "${WEBHOST_STATE_TARGET}/data" ]]
	[[ -d "${WEBHOST_STATE_TARGET}/src" ]]
}

@test "install_webhost_docker_guest:: installs Docker packages, rsync, nftables, and writes repo sources" {
	APT_KEYRINGS_DIR="${FAKE_ROOT}/etc/apt/keyrings"
	APT_SOURCES_DIR="${FAKE_ROOT}/etc/apt/sources.list.d"
	OS_RELEASE_FILE="${FAKE_ROOT}/etc/os-release"
	DOCKER_APT_KEY_SHA256="$(printf '' | sha256sum | awk '{print $1}')"
	mkdir -p "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}"
	printf 'VERSION_CODENAME=trixie\n' >"${OS_RELEASE_FILE}"
	export APT_KEYRINGS_DIR APT_SOURCES_DIR OS_RELEASE_FILE DOCKER_APT_KEY_SHA256

	_write_fake_bin dpkg <<'INNER'
if [[ "${1:-}" == "-s" && "${2:-}" == "docker-ce" ]]; then
	exit 1
fi
if [[ "${1:-}" == "--print-architecture" ]]; then
	printf 'amd64\n'
fi
INNER
	_write_fake_bin docker <<'INNER'
exit 0
INNER
	_write_fake_bin apt-get <<'INNER'
exit 0
INNER
	_write_fake_bin install <<'INNER'
exit 0
INNER
	_write_fake_bin curl <<'INNER'
output=""
previous=""
for arg in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${arg}"
	fi
	previous="${arg}"
done
: >"${output}"
INNER
	_write_fake_bin systemctl <<'INNER'
exit 0
INNER

	run install_webhost_docker_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${APT_KEYRINGS_DIR}/docker.asc" ]]
	[[ -f "${APT_SOURCES_DIR}/docker.sources" ]]
	grep -Fq -- 'rsync' "${FAKE_ROOT}/calls.log"
	grep -Fq -- 'nftables' "${FAKE_ROOT}/calls.log"
	grep -Fq -- 'docker-compose-plugin' "${FAKE_ROOT}/calls.log"
	_assert_fake_call "systemctl <enable> <--now> <docker>"
}

@test "install_webhost_cloudflared_guest:: writes Cloudflare apt sources and installs cloudflared" {
	APT_KEYRINGS_DIR="${FAKE_ROOT}/etc/apt/keyrings"
	APT_SOURCES_DIR="${FAKE_ROOT}/etc/apt/sources.list.d"
	CLOUDFLARE_APT_KEY_SHA256="$(printf '' | sha256sum | awk '{print $1}')"
	mkdir -p "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}"
	export APT_KEYRINGS_DIR APT_SOURCES_DIR CLOUDFLARE_APT_KEY_SHA256

	_write_fake_bin dpkg <<'INNER'
if [[ "${1:-}" == "-s" && "${2:-}" == "cloudflared" ]]; then
	exit 1
fi
INNER
	_write_fake_bin apt-get <<'INNER'
exit 0
INNER
	_write_fake_bin install <<'INNER'
exit 0
INNER
	_write_fake_bin curl <<'INNER'
output=""
previous=""
for arg in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${arg}"
	fi
	previous="${arg}"
done
: >"${output}"
INNER

	run install_webhost_cloudflared_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${APT_KEYRINGS_DIR}/cloudflare-public-v2.gpg" ]]
	[[ -f "${APT_SOURCES_DIR}/cloudflared.sources" ]]
	grep -Fq -- 'cloudflared' "${FAKE_ROOT}/calls.log"
}

@test "_webhost_write_apt_repo:: rejects mismatched keyring SHA-256 digest" {
	local key_dest="${FAKE_ROOT}/etc/apt/keyrings/test.gpg"
	local src_dest="${FAKE_ROOT}/etc/apt/sources.list.d/test.sources"
	mkdir -p "${key_dest%/*}" "${src_dest%/*}"

	_write_fake_bin install <<'INNER'
exit 0
INNER
	_write_fake_bin curl <<'INNER'
output=""
previous=""
for arg in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${arg}"
	fi
	previous="${arg}"
done
printf 'unexpected-key-bytes' >"${output}"
INNER

	run _webhost_write_apt_repo "${key_dest}" "https://example.test/key.gpg" "${DEFAULT_DOCKER_APT_KEY_SHA256}" "${src_dest}" "Types: deb"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SHA-256 mismatch"* ]]
	[[ ! -f "${key_dest}" ]]
}

@test "configure_webhost_cloudflared_guest:: writes sandboxed systemd unit reading token.env and restarts service" {
	WEBHOST_STATE_TARGET="${FAKE_ROOT}/var/lib/webhost"
	SYSTEMD_UNITS_DIR="${FAKE_ROOT}/etc/systemd/system"
	mkdir -p "${SYSTEMD_UNITS_DIR}"
	export WEBHOST_STATE_TARGET SYSTEMD_UNITS_DIR

	_write_fake_bin getent <<'INNER'
exit 0
INNER
	_write_fake_bin systemctl <<'INNER'
exit 0
INNER

	run configure_webhost_cloudflared_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${SYSTEMD_UNITS_DIR}/cloudflared.service" ]]
	grep -Fq -- 'User=cloudflared' "${SYSTEMD_UNITS_DIR}/cloudflared.service"
	grep -Fq -- 'NoNewPrivileges=yes' "${SYSTEMD_UNITS_DIR}/cloudflared.service"
	grep -Fq -- 'ProtectSystem=strict' "${SYSTEMD_UNITS_DIR}/cloudflared.service"
	grep -Fq -- "EnvironmentFile=${WEBHOST_STATE_TARGET}/cloudflared/token.env" "${SYSTEMD_UNITS_DIR}/cloudflared.service"
	grep -Fq -- 'ExecStart=/usr/bin/cloudflared tunnel --no-autoupdate --metrics 127.0.0.1:0 run' "${SYSTEMD_UNITS_DIR}/cloudflared.service"
	_assert_fake_call "systemctl <daemon-reload>"
	_assert_fake_call "systemctl <enable> <cloudflared>"
	_assert_fake_call "systemctl <restart> <cloudflared>"
}

@test "configure_webhost_firewall_guest:: writes nftables LAN isolation rules and enables service" {
	GATEWAY="203.0.113.1"
	WEBHOST_PORT="4173"
	NFTABLES_CONF="${FAKE_ROOT}/etc/nftables.conf"
	NFTABLES_DROPIN_DIR="${FAKE_ROOT}/etc/nftables.d"
	mkdir -p "${NFTABLES_DROPIN_DIR}"
	export GATEWAY WEBHOST_PORT NFTABLES_CONF NFTABLES_DROPIN_DIR

	_write_fake_bin install <<'INNER'
exit 0
INNER
	_write_fake_bin nft <<'INNER'
exit 0
INNER
	_write_fake_bin systemctl <<'INNER'
exit 0
INNER

	run configure_webhost_firewall_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${NFTABLES_DROPIN_DIR}/blue-zone-webhost.nft" ]]
	[[ -f "${NFTABLES_CONF}" ]]
	grep -Fq -- 'ip daddr 203.0.113.1 udp dport 53 accept' "${NFTABLES_DROPIN_DIR}/blue-zone-webhost.nft"
	grep -Fq -- 'meta skuid "cloudflared" oifname "lo" tcp dport != 4173 drop' "${NFTABLES_DROPIN_DIR}/blue-zone-webhost.nft"
	grep -Fq -- 'oifname "eth0" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } drop' "${NFTABLES_DROPIN_DIR}/blue-zone-webhost.nft"
	_assert_fake_call "nft <-f> <${NFTABLES_CONF}>"
	_assert_fake_call "systemctl <enable> <--now> <nftables>"
}

@test "configure_webhost_cloudflared:: pushes 0600 token.env without leaking token on argv" {
	CLOUDFLARE_TUNNEL_TOKEN="super-secret-cf-token"
	export CLOUDFLARE_TUNNEL_TOKEN
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
if [[ "${1:-}" == "push" ]]; then
	cp "$3" "${FAKE_ROOT}/pushed-token.env"
fi
exit 0
INNER

	run configure_webhost_cloudflared
	[[ "${status}" -eq 0 ]]
	run ! grep -Fq -- 'super-secret-cf-token' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '/var/lib/webhost/cloudflared/token.env --perms 0600' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'TUNNEL_TOKEN=super-secret-cf-token' "${FAKE_ROOT}/pushed-token.env"
}

@test "sync_webhost_compose:: pushes compose and 0600 app.env without secrets on argv" {
	WEBHOST_APP_ENV_BASE64="$(printf 'APP_SECRET=top-secret-value\n' | base64 | tr -d '\n')"
	export WEBHOST_APP_ENV_BASE64
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
if [[ "${1:-}" == "push" ]]; then
	case "${4:-}" in
	*/docker-compose.yaml) cp "$3" "${FAKE_ROOT}/pushed-compose.yaml" ;;
	*/app.env) cp "$3" "${FAKE_ROOT}/pushed-app.env" ;;
	esac
fi
exit 0
INNER

	run sync_webhost_compose
	[[ "${status}" -eq 0 ]]
	run ! grep -Fq -- 'top-secret-value' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'APP_SECRET=top-secret-value' "${FAKE_ROOT}/pushed-app.env"
	grep -Fq -- '/var/lib/webhost/app/docker-compose.yaml --perms 0644' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '/var/lib/webhost/app/app.env --perms 0600' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'docker compose --project-directory /var/lib/webhost/app -f /var/lib/webhost/app/docker-compose.yaml up -d --remove-orphans' "${FAKE_ROOT}/pct.log"
}

@test "webhost_health:: passes when cloudflared, docker, compose, and loopback probe succeed" {
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
case "$*" in
*"ps --status running --quiet"*)
	printf 'container123\n'
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 0 ]]
	grep -Fq -- 'systemctl is-active --quiet cloudflared' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'systemctl is-active --quiet docker' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'systemctl is-active --quiet nftables' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'curl -fsS --retry 15 --retry-delay 1 --retry-connrefused http://127.0.0.1:4173/api/health' "${FAKE_ROOT}/pct.log"
}

@test "webhost_health:: fails when cloudflared service is inactive" {
	_write_fake_bin pct <<'INNER'
case "$*" in
*"systemctl is-active --quiet cloudflared"*)
	exit 1
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cloudflared service is not active"* ]]
}

@test "webhost_health:: fails when no Compose containers are running" {
	_write_fake_bin pct <<'INNER'
case "$*" in
*"ps --status running --quiet"*)
	exit 0
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"no running Compose containers"* ]]
}

@test "webhost_health:: fails when loopback HTTP probe fails" {
	_write_fake_bin pct <<'INNER'
case "$*" in
*"ps --status running --quiet"*)
	printf 'container123\n'
	;;
*"curl -fsS"*)
	exit 7
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"loopback health probe failed"* ]]
}

@test "webhost_parse_config:: validates optional source_dir and data_owner" {
	local src_dir="${FAKE_ROOT}/app-src"
	mkdir -p "${src_dir}"
	: >"${src_dir}/Dockerfile"

	local config="${FAKE_ROOT}/config.json"
	cat >"${config}" <<EOF
{
  "webhost": {
    "source_dir": "${src_dir}",
    "data_owner": "1000:1000"
  }
}
EOF

	webhost_parse_config "${config}"
	[[ "${GUEST_CONFIG_WEBHOST_SOURCE_DIR}" == "${src_dir}" ]]
	[[ "${GUEST_CONFIG_WEBHOST_DATA_OWNER}" == "1000:1000" ]]

	printf '{"webhost":{"data_owner":"node:node"}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"uid:gid"* ]]

	printf '{"webhost":{"source_dir":"/nonexistent/src"}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"Dockerfile"* ]]
}

@test "webhost_provision_env:: sets WEBHOST_DEFER_COMPOSE when source_dir is configured" {
	local src_dir="${FAKE_ROOT}/app-src"
	mkdir -p "${src_dir}"
	: >"${src_dir}/Dockerfile"
	WEBHOST_SOURCE_DIR="${src_dir}"
	WEBHOST_DATA_OWNER="1000:1000"
	export WEBHOST_SOURCE_DIR WEBHOST_DATA_OWNER
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files

	webhost_provision_env
	local env_joined
	env_joined="$(printf '%s\n' "${GUEST_PROVISION_ENV[@]}")"
	[[ "${env_joined}" == *"WEBHOST_DEFER_COMPOSE=1"* ]]
	[[ "${env_joined}" == *"WEBHOST_DATA_OWNER=1000:1000"* ]]
}

@test "sync_webhost_compose:: skips compose up when WEBHOST_DEFER_COMPOSE is 1" {
	WEBHOST_DEFER_COMPOSE="1"
	export WEBHOST_DEFER_COMPOSE
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
exit 0
INNER

	run sync_webhost_compose
	[[ "${status}" -eq 0 ]]
	grep -Fq -- '/var/lib/webhost/app/docker-compose.yaml --perms 0644' "${FAKE_ROOT}/pct.log"
	run ! grep -Fq -- 'docker compose' "${FAKE_ROOT}/pct.log"
}

@test "webhost_post_provision:: rsyncs source, builds compose, and runs health" {
	local src_dir="${FAKE_ROOT}/app-src"
	mkdir -p "${src_dir}"
	: >"${src_dir}/Dockerfile"
	WEBHOST_SOURCE_DIR="${src_dir}"
	export WEBHOST_SOURCE_DIR

	_write_fake_bin rsync <<'INNER'
exit 0
INNER
	remote_rsync() {
		printf 'rsync %s\n' "$*" >>"${FAKE_ROOT}/post.log"
		return 0
	}
	guest_ssh() {
		printf 'ssh %s\n' "$*" >>"${FAKE_ROOT}/post.log"
		return 0
	}
	guest_lxc_health() {
		printf 'health\n' >>"${FAKE_ROOT}/post.log"
		return 0
	}

	run webhost_post_provision
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "--no-owner --no-group --chmod=Du=rwx,Dg=rx,Do=rx,Fu=rw,Fg=r,Fo=r --exclude=.git --exclude=node_modules --exclude=dist --exclude=.env --exclude=.env.* --exclude=data ${src_dir}/ web-host:/var/lib/webhost/src/" "${FAKE_ROOT}/post.log"
	grep -Fq -- "ssh docker compose --project-directory /var/lib/webhost/app -f /var/lib/webhost/app/docker-compose.yaml up -d --build --remove-orphans" "${FAKE_ROOT}/post.log"
	grep -Fq -- 'health' "${FAKE_ROOT}/post.log"
}
