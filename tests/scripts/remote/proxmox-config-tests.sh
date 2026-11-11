#!/usr/bin/env bats
#
# Direct tests for shared Proxmox config helpers.

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	load ../../mocks.sh
	source "${REPO_ROOT}/scripts/remote/proxmox-config.sh"
	VM_CONFIG_RESULT=""
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/qemu"
	mkdir -p "${CONF_DIR}"
	export CONF_DIR
	_install_qm

	return 0
}

@test "config_value:: returns the value after the first matching key" {
	run config_value $'name: guest-a\ntags: blue-zone\nmemory: 2048\n' tags
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "blue-zone" ]]
}

@test "config_value:: returns empty for a missing key without failing" {
	run config_value $'name: guest-a\n' tags
	[[ "${status}" -eq 0 ]]
	[[ -z "${output}" ]]
}

@test "config_value:: ignores lines without the key separator" {
	run config_value $'broken-line\ntags: blue-zone\n' tags
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "blue-zone" ]]
}

@test "config_has_managed_tag:: accepts blue-zone among comma-separated tags" {
	run config_has_managed_tag $'tags: other,blue-zone,extra\n'
	[[ "${status}" -eq 0 ]]
}

@test "config_has_managed_tag:: rejects a substring lookalike tag" {
	run config_has_managed_tag $'tags: blue-zone-extra\n'
	[[ "${status}" -eq 1 ]]
}

@test "config_has_managed_tag:: rejects missing tags fail-closed" {
	run config_has_managed_tag $'name: guest-a\n'
	[[ "${status}" -eq 1 ]]
}

@test "read_proxmox_config:: sets VM_CONFIG_RESULT when the qm guest exists" {
	printf 'name: test-guest\ntags: blue-zone\n' >"${CONF_DIR}/100.config"

	local status=0
	read_proxmox_config qm 100 || status=$?
	[[ "${status}" -eq 0 ]]
	[[ "${VM_CONFIG_RESULT}" == *"name: test-guest"* ]]
}

@test "read_proxmox_config:: returns 1 when the qm guest is absent" {
	local status=0
	read_proxmox_config qm 100 || status=$?
	[[ "${status}" -eq 1 ]]
	[[ -z "${VM_CONFIG_RESULT}" ]]
}

@test "read_proxmox_config:: returns 2 and fails closed on qm query errors" {
	QM_QUERY_ERROR_ID=100
	export QM_QUERY_ERROR_ID

	run read_proxmox_config qm 100
	[[ "${status}" -eq 2 ]]
	[[ "${output}" == *"failed to query VMID 100"* ]]
}
