#!/usr/bin/env bats

load ../helpers.sh
load ../mocks.sh

setup_file() {
	_setup_file "compose.sh"

	return 0
}

setup() {
	_setup
	source "${REPO_ROOT}/scripts/lib/services.sh"
	_setup_ssh_keys_tmpdir
	_setup_local_config
	GUEST_NAME="test-guest"
	GUEST_USER="test-user"
	export GUEST_NAME GUEST_USER

	return 0
}

@test "run_compose:: up uses guest transport and selected service" {
	mock_ssh

	run run_compose up forgejo
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"sudo -n docker compose"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/forgejo/docker-compose.yaml up -d forgejo"* ]]
	[[ "${output}" != *"frigate"* ]]
}

@test "run_compose:: up with no service composes every supported service" {
	mock_ssh

	run run_compose up
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/forgejo/docker-compose.yaml"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/frigate/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d"* ]]
}

@test "run_compose:: down composes every supported service" {
	mock_ssh

	run run_compose down
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/forgejo/docker-compose.yaml"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/frigate/docker-compose.yaml"* ]]
	[[ "${output}" == *"down"* ]]
}

@test "run_compose:: down rejects a service argument" {
	mock_ssh

	run run_compose down forgejo
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"does not accept"* ]]
}

@test "blue-zone compose:: CLI dispatches logs through guest SSH" {
	mock_ssh

	run env \
		REPO_ROOT="${REPO_ROOT}" \
		LOCAL_CONFIG_DIR="${LOCAL_CONFIG_DIR}" \
		SSH_KEYS_DIR="${SSH_KEYS_DIR}" \
		"${ENTRY}" compose 201 logs frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"logs --follow frigate"* ]]
}
