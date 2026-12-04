#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh

	return 0
}

@test "blue-zone:: no arguments prints usage and fails" {
	run "${ENTRY}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"Usage:"* ]]
}

@test "blue-zone:: help lists all commands" {
	run "${ENTRY}" --help
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"guest"* ]]
	[[ "${output}" == *"install"* ]]
	[[ "${output}" == *"backup"* ]]
	[[ "${output}" == *"compose"* ]]
	[[ "${output}" == *"proxmox"* ]]
	[[ "${output}" == *"health"* ]]
	[[ "${output}" == *"guest <pve_host> <vmid> [destroy|--force]"* ]]
	[[ "${output}" == *"guest <pve_host> <vmid> start|stop|restart"* ]]
}

@test "blue-zone:: unknown command fails" {
	run "${ENTRY}" unknown
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown command"* ]]
}

@test "load_repo:: resolves from entrypoint outside a Git working tree" {
	run bash -c '
		cd "$1" || exit 1
		unset REPO_ROOT
		source "$2"
		load_repo || exit 1
		printf "%s\n" "${REPO_ROOT}"
	' _ "${BATS_TEST_TMPDIR}" "${ENTRY}"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"${REPO_ROOT}"* ]]
}
