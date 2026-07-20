#!/usr/bin/env bats

load ../../helpers.sh

setup_file() {
	_setup_file

	return 0
}

setup() {
	_setup_ssh_keys_tmpdir
	_setup_local_config
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${REPO_ROOT}/scripts/lib/services.sh"
	DRY_RUN="false"
	export DRY_RUN

	return 0
}

usage() {
	printf 'usage mock\n'
	return 0
}

@test "blue_zone_home:: defaults under HOME/blue-zone and honors overrides" {
	unset BLUE_ZONE_HOME LOCAL_CONFIG_DIR
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run blue_zone_home
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/blue-zone" ]]

	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/explicit-home"
	export BLUE_ZONE_HOME
	run blue_zone_home
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${BLUE_ZONE_HOME}" ]]
}

@test "default_backups_dir:: defaults under ~/blue-zone/backups" {
	unset BLUE_ZONE_HOME LOCAL_CONFIG_DIR
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run default_backups_dir
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/blue-zone/backups" ]]
}

@test "blue_zone_ssh_keys_home:: defaults under ~/blue-zone/ssh" {
	local home="${BATS_TEST_TMPDIR}/home"
	local custom_keys="${BATS_TEST_TMPDIR}/custom-keys"

	run env -u SSH_KEYS_DIR -u BLUE_ZONE_HOME -u LOCAL_CONFIG_DIR \
		HOME="${home}" bash -c '
		source "'"${REPO_ROOT}"'/scripts/lib/common.sh"
		blue_zone_ssh_keys_home
	'
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${home}/blue-zone/ssh" ]]

	run env SSH_KEYS_DIR="${custom_keys}" HOME="${home}" bash -c '
		source "'"${REPO_ROOT}"'/scripts/lib/common.sh"
		blue_zone_ssh_keys_home
	'
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${custom_keys}" ]]
}

@test "vm_config_path:: uses vm/<vmid>/config.json under blue-zone home" {
	unset BLUE_ZONE_HOME LOCAL_CONFIG_DIR
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run vm_config_path 100
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/blue-zone/vm/100/config.json" ]]
}

@test "load_local_config:: exports validated guest facts" {
	load_local_config 100
	[[ "${GUEST_TYPE}" == "debian" ]]
	[[ "${PVE_HOST}" == "test-pve" ]]
	[[ "${GUEST_NAME}" == "test-guest" ]]
	[[ "${GUEST_USER}" == "test-user" ]]
	[[ "${GUEST_VMID}" == "100" ]]
}

@test "load_local_config:: rejects missing required fields" {
	printf '{"type":"debian","pve_host":"test-pve","name":"test-guest","guest_user":""}\n' \
		>"${LOCAL_CONFIG_FILE}"

	run load_local_config 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"required"* ]]
}

@test "load_local_config:: rejects guest and template ID collision" {
	printf '{"type":"debian","pve_host":"test-pve","name":"test-guest","guest_user":"test-user","template":100}\n' \
		>"${LOCAL_CONFIG_FILE}"

	run load_local_config 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cannot equal"* ]]
}

@test "load_local_config:: rejects SSH aliases without HostName" {
	cat >"${BLUE_ZONE_SSH_CONFIG}" <<'EOF'
Host bare-alias
  User root
EOF
	printf '{"type":"debian","pve_host":"bare-alias","name":"test-guest","guest_user":"test-user"}\n' \
		>"${LOCAL_CONFIG_FILE}"

	run load_local_config 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"HostName"* ]]
}

@test "remote_ssh:: passes exact SSH option arguments with config file" {
	source /dev/stdin <<'EOF'
ssh() {
	printf '<%s>\n' "$@"

	return 0
}
EOF
	export -f ssh

	run remote_ssh "test-user" "test-guest" printf '%s' "two words"
	[[ "${status}" -eq 0 ]]
	local expected
	expected="$(printf '<%s>\n' \
		-n \
		-i \
		"${SSH_KEYS_DIR}/blue-zone_ed25519" \
		-o \
		BatchMode=yes \
		-F \
		"${BLUE_ZONE_SSH_CONFIG}" \
		-l \
		test-user \
		test-guest \
		"$(remote_shell_cmd printf '%s' "two words")")"
	[[ "${output}" == "${expected}" ]]
}

@test "remote_ssh:: uses accept-new and ConnectTimeout without config file" {
	unset BLUE_ZONE_SSH_CONFIG
	source /dev/stdin <<'EOF'
ssh() {
	printf '<%s>\n' "$@"

	return 0
}
EOF
	export -f ssh

	run remote_ssh "test-user" "test-guest" true
	[[ "${status}" -eq 0 ]]
	local expected
	expected="$(printf '<%s>\n' \
		-n \
		-i \
		"${SSH_KEYS_DIR}/blue-zone_ed25519" \
		-o \
		BatchMode=yes \
		-o \
		StrictHostKeyChecking=accept-new \
		-o \
		ConnectTimeout=5 \
		-l \
		test-user \
		test-guest \
		true)"
	[[ "${output}" == "${expected}" ]]
}

@test "remote_ssh_tty:: forces pty allocation with -t before the other options" {
	unset BLUE_ZONE_SSH_CONFIG
	source /dev/stdin <<'EOF'
ssh() {
	printf '<%s>\n' "$@"

	return 0
}
EOF
	export -f ssh

	run remote_ssh_tty "test-user" "test-guest" true
	[[ "${status}" -eq 0 ]]
	local expected
	expected="$(printf '<%s>\n' \
		-t \
		-n \
		-i \
		"${SSH_KEYS_DIR}/blue-zone_ed25519" \
		-o \
		BatchMode=yes \
		-o \
		StrictHostKeyChecking=accept-new \
		-o \
		ConnectTimeout=5 \
		-l \
		test-user \
		test-guest \
		true)"
	[[ "${output}" == "${expected}" ]]
}

@test "services:: install list matches the on-disk service directories" {
	run list_install_services
	[[ "${status}" -eq 0 ]]
	local supported
	supported="$(printf '%s\n' "${lines[@]}" | LC_ALL=C sort)"

	local on_disk
	on_disk="$(cd "${REPO_ROOT}/config/service" && printf '%s\n' */ | sed 's:/$::' | LC_ALL=C sort)"
	[[ "${on_disk}" == "${supported}" ]]
}

@test "services:: compose files validate when integration checks are enabled" {
	[[ "${BLUE_ZONE_INTEGRATION:-}" == "1" ]] || skip "set BLUE_ZONE_INTEGRATION=1"
	command -v docker >/dev/null 2>&1 || skip "docker not available"

	run list_install_services
	[[ "${status}" -eq 0 ]]

	local service
	for service in "${lines[@]}"; do
		run docker compose -f "${REPO_ROOT}/config/service/${service}/docker-compose.yaml" config --services
		[[ "${status}" -eq 0 ]]
		[[ "${output}" == "${service}" ]]
	done
}
