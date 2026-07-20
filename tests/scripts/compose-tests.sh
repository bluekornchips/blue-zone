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

@test "run_compose:: create uses guest transport and selected service" {
	mock_ssh

	run run_compose create forgejo
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"sudo -n docker compose"* ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/data/forgejo/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d forgejo"* ]]
	[[ "${output}" != *"frigate"* ]]
}

@test "run_compose:: create with no service composes every supported service" {
	mock_ssh

	run run_compose create
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"up -d"* ]]
}

@test "run_compose:: destroy removes every supported service's containers" {
	mock_ssh

	run run_compose destroy
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"docker compose"*"down"* ]]
}

@test "run_compose:: destroy with a service only removes that service" {
	mock_ssh

	run run_compose destroy frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"docker compose"*"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: start starts every supported service without recreating it" {
	mock_ssh

	run run_compose start
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"start"* ]]
	[[ "${output}" != *"up -d"* ]]
}

@test "run_compose:: start with a service only starts that service" {
	mock_ssh

	run run_compose start frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"start frigate"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: stop stops every supported service without removing it" {
	mock_ssh

	run run_compose stop
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"stop"* ]]
	[[ "${output}" != *"down"* ]]
}

@test "run_compose:: stop with a service only stops that service" {
	mock_ssh

	run run_compose stop frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"stop"* ]]
	[[ "${output}" != *"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: unsupported action fails closed" {
	mock_ssh

	run run_compose restart
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"action must be create, destroy, start, stop, or logs"* ]]
}

@test "run_compose:: logs requires a service" {
	mock_ssh

	run run_compose logs
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"requires a service"* ]]
}

@test "blue-zone compose:: CLI dispatches logs through guest SSH" {
	mock_ssh

	_run_entry compose 100 logs frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"logs --follow"* ]]
}

@test "blue-zone compose:: create tailscale uses the Tailscale project directory" {
	mock_ssh

	_run_entry compose 100 create tailscale
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/tailscale"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/data/tailscale/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d tailscale"* ]]
}

@test "blue-zone compose:: destroy with a service targets only that service" {
	mock_ssh

	_run_entry compose 100 destroy frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"docker compose"*"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "blue-zone compose:: stop with a service targets only that service" {
	mock_ssh

	_run_entry compose 100 stop frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"stop"* ]]
	[[ "${output}" != *"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "blue-zone compose:: start with a service targets only that service" {
	mock_ssh

	_run_entry compose 100 start frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"start frigate"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}
