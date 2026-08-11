#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	source "${REPO_ROOT}/scripts/lib/proxmox/common.sh"
	source "${REPO_ROOT}/scripts/lib/proxmox/tailscale.sh"
	PVE_HOST="test-pve"
	TS_AUTHKEY="tskey-auth-test"
	TS_EXTRA_ARGS="--advertise-tags=tag:pve"
	export PVE_HOST TS_AUTHKEY TS_EXTRA_ARGS

	return 0
}

@test "proxmox_tailscale_apply:: rejects missing TS_AUTHKEY" {
	TS_AUTHKEY=""
	export TS_AUTHKEY

	local status=0
	local output
	output="$(proxmox_tailscale_apply 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"real TS_AUTHKEY"* ]]
}

@test "proxmox_tailscale_apply:: rejects placeholder TS_AUTHKEY" {
	TS_AUTHKEY="CHANGEME"
	export TS_AUTHKEY

	local status=0
	local output
	output="$(proxmox_tailscale_apply 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"real TS_AUTHKEY"* ]]
}

@test "proxmox_tailscale_apply:: uploads secrets and runs remote script" {
	pve_upload_secrets() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/uploaded-path"
		printf '/tmp/blue-zone-pve-secrets.TS\n'

		return 0
	}
	pve_run_remote_script() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/remote-script"
		printf '%s' "$2" >"${BATS_TEST_TMPDIR}/remote-secrets"

		return 0
	}

	proxmox_tailscale_apply
	grep -Fxq "${REPO_ROOT}/scripts/remote/proxmox-tailscale.sh" "${BATS_TEST_TMPDIR}/remote-script"
	grep -Fxq "/tmp/blue-zone-pve-secrets.TS" "${BATS_TEST_TMPDIR}/remote-secrets"
	[[ ! -f "$(cat "${BATS_TEST_TMPDIR}/uploaded-path")" ]]
}

@test "proxmox_tailscale_apply:: cleans remote secrets when remote fails" {
	pve_upload_secrets() {
		printf '/tmp/blue-zone-pve-secrets.FAIL\n'

		return 0
	}
	pve_run_remote_script() {
		return 1
	}
	pve_remove_remote_secrets() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/removed"

		return 0
	}

	local status=0
	local output
	output="$(proxmox_tailscale_apply 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"remote install failed"* ]]
	grep -Fxq "/tmp/blue-zone-pve-secrets.FAIL" "${BATS_TEST_TMPDIR}/removed"
}
