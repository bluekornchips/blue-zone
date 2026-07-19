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
	[[ "${output}" == *"--project-directory /opt/blue-zone/service/forgejo"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/forgejo/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d forgejo"* ]]
	[[ "${output}" != *"frigate"* ]]
}

@test "run_compose:: up with no service composes every supported service" {
	mock_ssh

	run run_compose up
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"up -d"* ]]
}

@test "run_compose:: down composes every supported service" {
	mock_ssh

	run run_compose down
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"down"* ]]
}

@test "run_compose:: down rejects a service argument" {
	mock_ssh

	run run_compose down forgejo
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"does not accept"* ]]
}

@test "run_compose:: logs requires a service" {
	mock_ssh

	run run_compose logs
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"requires a service"* ]]
}

@test "blue-zone compose:: CLI dispatches logs through guest SSH" {
	mock_ssh

	_run_entry compose 201 logs frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/service/frigate"* ]]
	[[ "${output}" == *"logs --follow"* ]]
}

@test "blue-zone compose:: up tailscale uses the Tailscale project directory" {
	mock_ssh

	_run_entry compose 201 up tailscale
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/service/tailscale"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/service/tailscale/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d tailscale"* ]]
}
