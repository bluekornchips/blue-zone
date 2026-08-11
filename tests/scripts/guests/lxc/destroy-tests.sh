#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	DESTROY="${REPO_ROOT}/scripts/guests/destroy.sh"
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/lxc"
	STATE_PATH="${FAKE_ROOT}/var/lib/blue-zone/guests/101/tailscale"
	mkdir -p "${CONF_DIR}" "${STATE_PATH}"
	printf 'keep-me\n' >"${STATE_PATH}/tailscaled.state"
	export CONF_DIR STATE_PATH
	_install_pct_destroy

	return 0
}

_install_pct_destroy() {
	_write_fake_bin pct <<'EOF'
cmd="${1:-}"
id="${2:-}"
cfg="${CONF_DIR}/${id}.config"
case "${cmd}" in
config)
	[[ "${PCT_QUERY_ERROR_ID:-}" == "${id}" ]] && { echo "query transport failed" >&2; exit 1; }
	[[ -f "${cfg}" ]] || { echo "Configuration file does not exist" >&2; exit 1; }
	cat "${cfg}"
	;;
status) printf 'status: %s\n' "${PCT_STATE:-running}" ;;
stop)
	[[ "${PCT_FAIL_STOP:-}" == "1" ]] && exit 1
	true
	;;
destroy) rm -f "${cfg}" ;;
*) exit 1 ;;
esac
EOF

	return 0
}

_write_guest_config() {
	printf '%s' "$1" >"${CONF_DIR}/101.config"

	return 0
}

_run_destroy() {
	local ignore_name="${1:-false}"

	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		CONF_DIR="${CONF_DIR}" \
		BACKEND=pct \
		PCT_QUERY_ERROR_ID="${PCT_QUERY_ERROR_ID:-}" \
		PCT_FAIL_STOP="${PCT_FAIL_STOP:-}" \
		PCT_STATE="${PCT_STATE:-}" \
		bash <(cat \
			"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
			"${DESTROY}") \
		101 test-guest false "${ignore_name}"

	return 0
}

@test "destroy.sh::pct:: absent guest is success without destroy" {
	_run_destroy
	[[ "${status}" -eq 0 ]]
	_assert_no_fake_call "pct <destroy> <101>"
	[[ -f "${STATE_PATH}/tailscaled.state" ]]
}

@test "destroy.sh::pct:: query error fails closed" {
	PCT_QUERY_ERROR_ID=101
	export PCT_QUERY_ERROR_ID

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to query"* ]]
	_assert_no_fake_call "pct <destroy> <101>"
}

@test "destroy.sh::pct:: unmanaged guest is rejected" {
	_write_guest_config $'hostname: test-guest\ntags: other\nunprivileged: 1\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged"* ]]
	_assert_no_fake_call "pct <destroy> <101>"
	[[ -f "${STATE_PATH}/tailscaled.state" ]]
}

@test "destroy.sh::pct:: destroys managed CT and keeps bind state" {
	_write_guest_config $'hostname: test-guest\ntags: blue-zone\nunprivileged: 1\n'

	_run_destroy
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <destroy> <101>"
	[[ ! -f "${CONF_DIR}/101.config" ]]
	[[ -f "${STATE_PATH}/tailscaled.state" ]]
}

@test "destroy.sh::pct:: ignore name destroys managed CT with mismatched hostname" {
	_write_guest_config $'hostname: other-guest\ntags: blue-zone\nunprivileged: 1\n'

	_run_destroy true
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <destroy> <101>"
	[[ ! -f "${CONF_DIR}/101.config" ]]
	[[ -f "${STATE_PATH}/tailscaled.state" ]]
}

@test "destroy.sh::pct:: refuses privileged CT" {
	_write_guest_config $'hostname: test-guest\ntags: blue-zone\nunprivileged: 0\n'

	_run_destroy
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"privileged"* ]]
	_assert_no_fake_call "pct <destroy> <101>"
}
