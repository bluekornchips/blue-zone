#!/usr/bin/env bats

setup_file() {
	load ../helpers.sh
	_setup_file compose.sh

	return 0
}

setup() {
	load ../helpers.sh
	load ../mocks.sh
	_setup
	source "${REPO_ROOT}/scripts/lib/services.sh"
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	_install_ssh
	GUEST_NAME="test-guest"
	GUEST_USER="root"
	GUEST_VMID="100"
	export GUEST_NAME GUEST_USER GUEST_VMID
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/forgejo" \
		"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate"

	return 0
}

@test "run_compose:: create uses guest transport and selected service" {
	run run_compose create forgejo
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"docker compose"* ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"-f /opt/blue-zone/data/forgejo/docker-compose.yaml"* ]]
	[[ "${output}" == *"up -d forgejo"* ]]
	[[ "${output}" != *"frigate"* ]]
}

@test "run_compose:: create with no service composes every staged service" {
	run run_compose create
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"up -d"* ]]
}

@test "run_compose:: create with no service fails when none are staged" {
	rm -rf "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/forgejo" \
		"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate"

	run run_compose create
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"no staged services"* ]]
}

@test "run_compose:: destroy removes every staged service's containers" {
	run run_compose destroy
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"docker compose"*"down"* ]]
}

@test "run_compose:: destroy with a service only removes that service" {
	run run_compose destroy frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"docker compose"*"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: start starts every staged service without recreating it" {
	run run_compose start
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"start"* ]]
	[[ "${output}" != *"up -d"* ]]
}

@test "run_compose:: start with a service only starts that service" {
	run run_compose start frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"start frigate"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: stop stops every staged service without removing it" {
	run run_compose stop
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"stop"* ]]
	[[ "${output}" != *"down"* ]]
}

@test "run_compose:: stop with a service only stops that service" {
	run run_compose stop frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"stop"* ]]
	[[ "${output}" != *"down"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: restart restarts every staged service" {
	run run_compose restart
	[[ "${status}" -eq 0 ]]
	_assert_all_service_compose_flags "${output}"
	[[ "${output}" == *"restart"* ]]
}

@test "run_compose:: restart with a service only restarts that service" {
	run run_compose restart frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"restart frigate"* ]]
	[[ "${output}" != *"forgejo"* ]]
	[[ "${output}" != *"tailscale"* ]]
}

@test "run_compose:: unsupported action fails closed" {
	run run_compose reload
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"action must be create, destroy, start, stop, restart, or logs"* ]]
}

@test "run_compose:: logs requires a service" {
	run run_compose logs
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"requires a service"* ]]
}

@test "blue-zone compose:: CLI smoke dispatches logs through guest SSH" {
	_run_entry compose test-pve 100 logs frigate
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"--project-directory /opt/blue-zone/data/frigate"* ]]
	[[ "${output}" == *"logs --follow"* ]]
}
