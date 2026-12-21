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
	source "${REPO_ROOT}/config/defaults.sh"
	source "${REPO_ROOT}/scripts/lib/config.sh"
	source "${REPO_ROOT}/scripts/lib/transport.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/webhost.sh"
	VMID=105
	GUEST_VMID=105
	TEST_PVE_HOST="test-pve"
	PVE_HOST="test-pve"
	TS_AUTHKEY="tskey-test"
	TS_EXTRA_ARGS=""
	SERVICES=""
	LAN_CIDR=""
	FRIGATE_TARGET=""
	WEBHOST_PORT="4173"
	WEBHOST_HEALTH_PATH="/api/health"
	WEBHOST_MODE="serve"
	WEBHOST_STATE_TARGET="/var/lib/webhost"
	WEBHOST_COMPOSE_BASE64="$(printf 'services:\n  app:\n    image: example:latest\n' | base64 | tr -d '\n')"
	WEBHOST_APP_ENV_BASE64=""
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	HOST_DEV_ROOT="${FAKE_ROOT}"
	export VMID GUEST_VMID TEST_PVE_HOST PVE_HOST TS_AUTHKEY TS_EXTRA_ARGS
	export SERVICES LAN_CIDR FRIGATE_TARGET
	export WEBHOST_PORT WEBHOST_HEALTH_PATH WEBHOST_MODE WEBHOST_STATE_TARGET
	export WEBHOST_COMPOSE_BASE64 WEBHOST_APP_ENV_BASE64
	export BLUE_ZONE_HOME HOST_DEV_ROOT
	mkdir -p "${FAKE_ROOT}/dev/net"
	: >"${FAKE_ROOT}/dev/net/tun"
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
exit 0
INNER

	return 0
}

_write_webhost_files() {
	local dir="${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/${GUEST_VMID}/webhost"
	mkdir -p "${dir}"
	cat >"${dir}/docker-compose.yaml" <<'EOF'
services:
  app:
    image: ghcr.io/example/app:latest
    ports:
      - "127.0.0.1:4173:4173"
EOF
	cat >"${dir}/app.env" <<'EOF'
HOST=0.0.0.0
PORT=4173
APP_SECRET=super-secret
EOF
	chmod 0600 "${dir}/app.env"

	return 0
}

@test "webhost_resource_defaults:: uses Webhost defaults" {
	webhost_resource_defaults
	[[ "${GUEST_CONFIG_MEMORY_DEFAULT}" == "${DEFAULT_WEBHOST_MEMORY_MB}" ]]
	[[ "${GUEST_CONFIG_CORES_DEFAULT}" == "${DEFAULT_WEBHOST_CORES}" ]]
	[[ "${GUEST_CONFIG_LXC_ROOTFS_GB}" == "${DEFAULT_WEBHOST_ROOTFS_GB}" ]]
}

@test "webhost_parse_config:: applies defaults when webhost object is absent" {
	local config="${BATS_TEST_TMPDIR}/config.json"
	printf '%s\n' '{}' >"${config}"

	webhost_parse_config "${config}"
	[[ "${GUEST_CONFIG_SERVICES}" == "" ]]
	[[ "${GUEST_CONFIG_WEBHOST_PORT}" == "${DEFAULT_WEBHOST_PORT}" ]]
	[[ "${GUEST_CONFIG_WEBHOST_HEALTH_PATH}" == "${DEFAULT_WEBHOST_HEALTH_PATH}" ]]
	[[ "${GUEST_CONFIG_WEBHOST_MODE}" == "serve" ]]
}

@test "webhost_parse_config:: parses custom port, health_path, and funnel mode" {
	local config="${BATS_TEST_TMPDIR}/config.json"
	cat >"${config}" <<'EOF'
{
  "webhost": {
    "port": 8080,
    "health_path": "/healthz?check=1&ready=true",
    "mode": "funnel"
  }
}
EOF

	webhost_parse_config "${config}"
	[[ "${GUEST_CONFIG_WEBHOST_PORT}" == "8080" ]]
	[[ "${GUEST_CONFIG_WEBHOST_HEALTH_PATH}" == "/healthz?check=1&ready=true" ]]
	[[ "${GUEST_CONFIG_WEBHOST_MODE}" == "funnel" ]]
}

@test "webhost_parse_config:: rejects unknown webhost keys" {
	local config="${BATS_TEST_TMPDIR}/config.json"
	printf '{"webhost":{"unknown":true}}\n' >"${config}"

	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsupported webhost key"* ]]
}

@test "webhost_parse_config:: rejects invalid mode, port, and health_path" {
	local config="${BATS_TEST_TMPDIR}/config.json"

	printf '{"webhost":{"mode":"public"}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"serve or funnel"* ]]

	printf '{"webhost":{"port":70000}}\n' >"${config}"
	run webhost_parse_config "${config}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"out of range"* ]]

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

@test "webhost_provision_env:: stages compose in env and mode 0600 app.env in secrets" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	_write_webhost_files

	webhost_provision_env

	local env_joined="${GUEST_PROVISION_ENV[*]}"
	local secrets_joined="${GUEST_PROVISION_SECRETS[*]}"
	[[ "${secrets_joined}" == *"TS_AUTHKEY=tskey-test"* ]]
	[[ "${secrets_joined}" == *"WEBHOST_APP_ENV_BASE64="* ]]
	[[ "${env_joined}" != *"TS_AUTHKEY="* ]]
	[[ "${env_joined}" != *"WEBHOST_APP_ENV_BASE64="* ]]
	[[ "${env_joined}" == *"WEBHOST_COMPOSE_BASE64="* ]]
	[[ "${env_joined}" == *"WEBHOST_PORT=4173"* ]]
	[[ "${env_joined}" == *"WEBHOST_MODE=serve"* ]]
}

@test "webhost_provision_env:: fails when docker-compose.yaml is missing" {
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()

	run webhost_provision_env
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"*"docker-compose.yaml"* ]]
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

@test "webhost_preflight:: requires valid compose base64 and settings" {
	WEBHOST_COMPOSE_BASE64=""
	export WEBHOST_COMPOSE_BASE64

	run webhost_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"WEBHOST_COMPOSE_BASE64 is required"* ]]

	WEBHOST_COMPOSE_BASE64="dGVzdA=="
	WEBHOST_MODE="invalid"
	export WEBHOST_COMPOSE_BASE64 WEBHOST_MODE

	run webhost_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"serve or funnel"* ]]
}

@test "webhost_attach_devices:: delegates Tailscale TUN" {
	webhost_attach_devices
	grep -Fq -- '/dev/net/tun' "${FAKE_ROOT}/pct.log"
}

@test "prepare_webhost_layout_guest:: creates state directories and links tailscale state" {
	WEBHOST_STATE_TARGET="${FAKE_ROOT}/var/lib/webhost"
	WEBHOST_TAILSCALE_LINK="${FAKE_ROOT}/var/lib/tailscale"
	mkdir -p "${FAKE_ROOT}/var/lib/tailscale"
	export WEBHOST_STATE_TARGET WEBHOST_TAILSCALE_LINK

	run prepare_webhost_layout_guest
	[[ "${status}" -eq 0 ]]
	[[ -d "${WEBHOST_STATE_TARGET}/tailscale" ]]
	[[ -d "${WEBHOST_STATE_TARGET}/app" ]]
	[[ -d "${WEBHOST_STATE_TARGET}/data" ]]
	[[ -L "${WEBHOST_TAILSCALE_LINK}" ]]
	[[ "$(readlink "${WEBHOST_TAILSCALE_LINK}")" == "${WEBHOST_STATE_TARGET}/tailscale" ]]
}

@test "install_webhost_docker_guest:: installs Docker packages and writes repo sources" {
	APT_KEYRINGS_DIR="${FAKE_ROOT}/etc/apt/keyrings"
	APT_SOURCES_DIR="${FAKE_ROOT}/etc/apt/sources.list.d"
	OS_RELEASE_FILE="${FAKE_ROOT}/etc/os-release"
	mkdir -p "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}"
	printf 'VERSION_CODENAME=trixie\n' >"${OS_RELEASE_FILE}"
	export APT_KEYRINGS_DIR APT_SOURCES_DIR OS_RELEASE_FILE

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
	grep -Fq -- 'docker-compose-plugin' "${FAKE_ROOT}/calls.log"
	_assert_fake_call "systemctl <enable> <--now> <docker>"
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
	grep -Fq -- 'image: example:latest' "${FAKE_ROOT}/pushed-compose.yaml"
	grep -Fq -- 'APP_SECRET=top-secret-value' "${FAKE_ROOT}/pushed-app.env"
	grep -Fq -- '/var/lib/webhost/app/docker-compose.yaml --perms 0644' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '/var/lib/webhost/app/app.env --perms 0600' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'docker compose --project-directory /var/lib/webhost/app -f /var/lib/webhost/app/docker-compose.yaml up -d --remove-orphans' "${FAKE_ROOT}/pct.log"

	run ! grep -Fq -- 'top-secret-value' "${FAKE_ROOT}/pct.log"
}

@test "configure_webhost_publish:: resets and enables Serve in serve mode" {
	WEBHOST_MODE="serve"
	WEBHOST_PORT="4173"
	export WEBHOST_MODE WEBHOST_PORT

	run configure_webhost_publish
	[[ "${status}" -eq 0 ]]
	grep -Fq -- 'tailscale funnel reset' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'tailscale serve reset' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'tailscale serve --bg http://127.0.0.1:4173' "${FAKE_ROOT}/pct.log"
	run ! grep -Fq -- 'tailscale funnel --bg' "${FAKE_ROOT}/pct.log"
}

@test "configure_webhost_publish:: resets and enables Funnel in funnel mode" {
	WEBHOST_MODE="funnel"
	WEBHOST_PORT="4173"
	export WEBHOST_MODE WEBHOST_PORT

	run configure_webhost_publish
	[[ "${status}" -eq 0 ]]
	grep -Fq -- 'tailscale funnel reset' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'tailscale serve reset' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'tailscale funnel --bg http://127.0.0.1:4173' "${FAKE_ROOT}/pct.log"
	run ! grep -Fq -- 'tailscale serve --bg' "${FAKE_ROOT}/pct.log"
}

@test "webhost_health:: passes in serve mode when Serve matches and Funnel is off" {
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
case "$*" in
*"tailscale serve status"*)
	printf 'https://web-host.tail12345.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"tailscale funnel status"*)
	printf 'No serve config\n'
	;;
*"ps --status running --quiet"*)
	printf 'abc123def456\n'
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 0 ]]
	grep -Fq -- 'curl -fsS http://127.0.0.1:4173/api/health' "${FAKE_ROOT}/pct.log"
}

@test "webhost_health:: fails closed in serve mode when Funnel is active" {
	_write_fake_bin pct <<'INNER'
case "$*" in
*"tailscale serve status"*)
	printf 'https://web-host.tail12345.ts.net (Funnel on)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"tailscale funnel status"*)
	printf 'https://web-host.tail12345.ts.net (Funnel on)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"ps --status running --quiet"*)
	printf 'abc123def456\n'
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"Funnel is active while mode is serve"* ]]
}

@test "webhost_health:: passes in funnel mode when Funnel is active on target" {
	WEBHOST_MODE="funnel"
	export WEBHOST_MODE
	_write_fake_bin pct <<'INNER'
case "$*" in
*"tailscale funnel status"*)
	printf 'https://web-host.tail12345.ts.net (Funnel on)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"ps --status running --quiet"*)
	printf 'abc123def456\n'
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 0 ]]
}

@test "webhost_health:: fails when no Compose containers are running" {
	_write_fake_bin pct <<'INNER'
case "$*" in
*"tailscale serve status"*)
	printf 'https://web-host.tail12345.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"tailscale funnel status"*)
	printf 'No serve config\n'
	;;
*"ps --status running --quiet"*)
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
*"tailscale serve status"*)
	printf 'https://web-host.tail12345.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:4173\n'
	;;
*"tailscale funnel status"*)
	printf 'No serve config\n'
	;;
*"ps --status running --quiet"*)
	printf 'abc123def456\n'
	;;
*"curl -fsS"*)
	exit 1
	;;
esac
exit 0
INNER

	run webhost_health
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"loopback health probe failed"* ]]
}

@test "webhost_parse_config:: validates optional source_dir and data_owner" {
	local src_dir="${BATS_TEST_TMPDIR}/app-src"
	mkdir -p "${src_dir}"
	printf 'FROM alpine\n' >"${src_dir}/Dockerfile"
	local config="${BATS_TEST_TMPDIR}/config.json"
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
	local src_dir="${BATS_TEST_TMPDIR}/app-src"
	mkdir -p "${src_dir}"
	printf 'FROM alpine\n' >"${src_dir}/Dockerfile"
	WEBHOST_SOURCE_DIR="${src_dir}"
	WEBHOST_DATA_OWNER="1000:1000"
	GUEST_PROVISION_ENV=()
	GUEST_PROVISION_SECRETS=()
	export WEBHOST_SOURCE_DIR WEBHOST_DATA_OWNER
	_write_webhost_files

	webhost_provision_env

	local env_joined="${GUEST_PROVISION_ENV[*]}"
	[[ "${env_joined}" == *"WEBHOST_DEFER_COMPOSE=1"* ]]
	[[ "${env_joined}" == *"WEBHOST_DATA_OWNER=1000:1000"* ]]
}

@test "sync_webhost_compose:: skips compose up when WEBHOST_DEFER_COMPOSE is 1" {
	WEBHOST_DEFER_COMPOSE="1"
	export WEBHOST_DEFER_COMPOSE

	run sync_webhost_compose
	[[ "${status}" -eq 0 ]]
	grep -Fq -- '/var/lib/webhost/app/docker-compose.yaml --perms 0644' "${FAKE_ROOT}/pct.log"
	run ! grep -Fq -- 'docker compose' "${FAKE_ROOT}/pct.log"
}

@test "webhost_post_provision:: rsyncs source, builds compose, and runs health" {
	local src_dir="${BATS_TEST_TMPDIR}/app-src"
	mkdir -p "${src_dir}"
	printf 'FROM alpine\n' >"${src_dir}/Dockerfile"
	WEBHOST_SOURCE_DIR="${src_dir}"
	GUEST_USER="root"
	GUEST_NAME="web-host"
	export WEBHOST_SOURCE_DIR GUEST_USER GUEST_NAME

	require_commands() {
		return 0
	}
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
	grep -Fq -- "--exclude=.env.* --exclude=data ${src_dir}/ web-host:/var/lib/webhost/src/" "${FAKE_ROOT}/post.log"
	grep -Fq -- "ssh docker compose --project-directory /var/lib/webhost/app -f /var/lib/webhost/app/docker-compose.yaml up -d --build --remove-orphans" "${FAKE_ROOT}/post.log"
	grep -Fxq -- "health" "${FAKE_ROOT}/post.log"
}
