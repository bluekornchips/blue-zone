#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	load ../../mocks.sh
	DESTROY="${REPO_ROOT}/scripts/guests/destroy.sh"
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/qemu"
	SNIPPETS_DIR="${FAKE_ROOT}/snippets"
	mkdir -p "${CONF_DIR}" "${SNIPPETS_DIR}"
	export CONF_DIR SNIPPETS_DIR
	_install_qm

	return 0
}

_write_guest_config() {
	printf '%s' "$1" >"${CONF_DIR}/100.config"

	return 0
}

_run_destroy() {
	local detach="${1:-false}"
	local ignore_name="${2:-false}"

	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		CONF_DIR="${CONF_DIR}" \
		SNIPPETS_DIR="${SNIPPETS_DIR}" \
		QM_QUERY_ERROR_ID="${QM_QUERY_ERROR_ID:-}" \
		bash <(cat \
			"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
			"${DESTROY}") \
		100 test-guest "${detach}" "${ignore_name}"

	return 0
}

_write_vendor_snippet() {
	printf '#cloud-config\npackages: []\n' >"${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"

	return 0
}

@test "destroy.sh:: absent guest is success without destroy" {
	_run_destroy
	[[ "${status}" -eq 0 ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: absent guest still removes stale vendor snippet" {
	_write_vendor_snippet

	_run_destroy
	[[ "${status}" -eq 0 ]]
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
}

@test "destroy.sh:: query error fails closed" {
	QM_QUERY_ERROR_ID=100
	export QM_QUERY_ERROR_ID

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to query"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: unmanaged guest is rejected" {
	_write_guest_config $'name: test-guest\ntags: other\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: template is rejected" {
	_write_guest_config $'name: test-guest\ntemplate: 1\ntags: blue-zone\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"template"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: unexpected name is rejected" {
	_write_guest_config $'name: other-guest\ntags: blue-zone\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unexpected name"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: ignore name destroys managed guest with mismatched name" {
	_write_guest_config $'name: other-guest\ntags: blue-zone\n'
	_write_vendor_snippet

	_run_destroy false true
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "qm <destroy> <100> <--purge>"
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
}

@test "destroy.sh:: ignore name still refuses unmanaged guest" {
	_write_guest_config $'name: other-guest\ntags: other\n'

	_run_destroy false true
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: unexpected data disk fails closed" {
	_write_guest_config $'name: test-guest\ntags: blue-zone\nscsi2: /dev/mock,backup=0\n'

	_run_destroy false
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unexpected scsi2"* ]]
	_assert_no_fake_call "qm <destroy> <100>"
}

@test "destroy.sh:: managed guest detaches and destroys" {
	_write_guest_config $'name: test-guest\ntags: blue-zone\nscsi2: /dev/mock,backup=0\n'
	_write_vendor_snippet

	_run_destroy true
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "qm <set> <100> <--delete> <scsi2>"
	_assert_fake_call "qm <destroy> <100> <--purge>"
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
}
