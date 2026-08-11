#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	source "${REPO_ROOT}/scripts/lib/proxmox/common.sh"
	source "${REPO_ROOT}/scripts/lib/proxmox/harden.sh"
	PVE_HOST="test-pve"
	export PVE_HOST

	return 0
}

@test "proxmox_harden_apply:: runs remote harden script" {
	local saw="${BATS_TEST_TMPDIR}/saw"

	pve_run_remote_script() {
		printf '%s' "$1" >"${saw}"

		return 0
	}

	proxmox_harden_apply
	grep -Fq "${REPO_ROOT}/scripts/remote/proxmox-harden.sh" "${saw}"
}

@test "proxmox_harden_apply:: fails when remote harden fails" {
	pve_run_remote_script() {
		return 1
	}

	local status=0
	local output
	output="$(proxmox_harden_apply 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"remote harden failed"* ]]
}
