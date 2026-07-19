#!/usr/bin/env bats

load ../../helpers.sh

setup_file() {
	_setup_cli

	return 0
}

setup() {
	DESTROY="${REPO_ROOT}/scripts/vm/destroy.sh"
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/qemu"
	SNIPPETS_DIR="${FAKE_ROOT}/snippets"
	mkdir -p "${CONF_DIR}" "${SNIPPETS_DIR}"
	export CONF_DIR SNIPPETS_DIR
	_install_qm

	return 0
}

_install_qm() {
	_write_fake_bin qm <"${REPO_ROOT}/tests/fixtures/vm/qm.sh"

	return 0
}

_write_guest_config() {
	printf '%s' "$1" >"${CONF_DIR}/201.config"

	return 0
}

_run_destroy() {
	local detach="${1:-false}"

	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		CONF_DIR="${CONF_DIR}" \
		SNIPPETS_DIR="${SNIPPETS_DIR}" \
		QM_QUERY_ERROR_ID="${QM_QUERY_ERROR_ID:-}" \
		bash "${DESTROY}" 201 test-guest "${detach}"

	return 0
}

_write_vendor_snippet() {
	mkdir -p "${SNIPPETS_DIR}"
	printf '#cloud-config\npackages: []\n' >"${SNIPPETS_DIR}/blue-zone-vendor-201.yaml"

	return 0
}

@test "destroy.sh:: absent guest is success without destroy" {
	_run_destroy
	[[ "${status}" -eq 0 ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: absent guest still removes stale vendor snippet" {
	_write_vendor_snippet

	_run_destroy
	[[ "${status}" -eq 0 ]]
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-201.yaml" ]]
}

@test "destroy.sh:: query error fails closed" {
	QM_QUERY_ERROR_ID=201
	export QM_QUERY_ERROR_ID

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to query"* ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: unmanaged guest is rejected" {
	_write_guest_config $'name: test-guest\ntags: other\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged"* ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: template is rejected" {
	_write_guest_config $'name: test-guest\ntemplate: 1\ntags: blue-zone\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"template"* ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: unexpected name is rejected" {
	_write_guest_config $'name: other-guest\ntags: blue-zone\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unexpected name"* ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: unexpected data disk fails closed" {
	_write_guest_config $'name: test-guest\ntags: blue-zone\nscsi2: /dev/mock,backup=0\n'

	_run_destroy false
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unexpected scsi2"* ]]
	! grep -Fq -- "qm <destroy> <201>" "${FAKE_ROOT}/calls.log"
}

@test "destroy.sh:: managed guest detaches and destroys" {
	_write_guest_config $'name: test-guest\ntags: blue-zone\nscsi2: /dev/mock,backup=0\n'
	_write_vendor_snippet

	_run_destroy true
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "qm <set> <201> <--delete> <scsi2>" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <destroy> <201> <--purge>" "${FAKE_ROOT}/calls.log"
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-201.yaml" ]]
}
