#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	export BLUE_ZONE_HOME
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${REPO_ROOT}/scripts/lib/proxmox/common.sh"
	PVE_HOST="test-pve"
	export PVE_HOST

	return 0
}

@test "pve_write_file:: streams local file over ssh with chmod 0600 and the derived config" {
	local local_path="${BATS_TEST_TMPDIR}/secret.env"
	printf 'KEY=value\n' >"${local_path}"

	ssh() {
		printf '%s\n' "$@" >"${BATS_TEST_TMPDIR}/argv.txt"
		cat >"${BATS_TEST_TMPDIR}/captured.env"

		return 0
	}

	pve_write_file "/tmp/remote.env" "${local_path}"
	cmp -s "${local_path}" "${BATS_TEST_TMPDIR}/captured.env"
	grep -Fxq "${BLUE_ZONE_HOME}/ssh/config" "${BATS_TEST_TMPDIR}/argv.txt"
}

@test "pve_remove_remote_secrets:: always succeeds even when pve_ssh fails" {
	pve_ssh() {
		return 1
	}

	pve_remove_remote_secrets "/tmp/blue-zone-pve-secrets.dead"
}

@test "pve_upload_secrets:: rejects unsafe remote mktemp path" {
	pve_ssh() {
		printf 'relative-bad\n'

		return 0
	}

	local status=0
	local output
	output="$(pve_upload_secrets "${BATS_TEST_TMPDIR}/local.env" 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsafe remote secrets path"* ]]
}

@test "pve_upload_secrets:: uploads and prints remote path" {
	local local_path="${BATS_TEST_TMPDIR}/local.env"
	printf 'TS_AUTHKEY=test\n' >"${local_path}"

	pve_ssh() {
		printf '/tmp/blue-zone-pve-secrets.TEST\n'

		return 0
	}
	pve_write_file() {
		cat "$2" >"${BATS_TEST_TMPDIR}/uploaded.env"

		return 0
	}

	local remote
	remote="$(pve_upload_secrets "${local_path}")"
	[[ "${remote}" == "/tmp/blue-zone-pve-secrets.TEST" ]]
	cmp -s "${local_path}" "${BATS_TEST_TMPDIR}/uploaded.env"
}

@test "pve_run_remote_script:: bundles script and invokes pve_ssh" {
	local script="${BATS_TEST_TMPDIR}/remote.sh"
	printf 'echo remote\n' >"${script}"

	pve_ssh() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/saw"

		return 0
	}

	pve_run_remote_script "${script}"
	[[ -s "${BATS_TEST_TMPDIR}/saw" ]]
	grep -Fq 'run-script' "${BATS_TEST_TMPDIR}/saw"
}

@test "pve_run_remote_script:: passes SECRETS_FILE when provided" {
	local script="${BATS_TEST_TMPDIR}/remote.sh"
	printf 'echo remote\n' >"${script}"

	pve_ssh() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/saw"

		return 0
	}

	pve_run_remote_script "${script}" "/tmp/blue-zone-pve-secrets.ABC"
	grep -Fq 'SECRETS_FILE=/tmp/blue-zone-pve-secrets.ABC' "${BATS_TEST_TMPDIR}/saw"
}
