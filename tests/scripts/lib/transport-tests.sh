#!/usr/bin/env bats

load ../../helpers.sh
load ../../mocks.sh

setup_file() {
	_setup_file

	return 0
}

setup() {
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	_install_ssh
	GUEST_NAME="test-guest"
	GUEST_USER="test-user"
	export GUEST_NAME GUEST_USER
	source "${REPO_ROOT}/scripts/lib/common.sh"

	return 0
}

@test "ssh_config_hostname:: resolves HostName through the mocked ssh -G path" {
	run ssh_config_hostname test-guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "203.0.113.50" ]]
}

@test "require_ssh_config_host:: fails when HostName equals the alias" {
	cat >"${BLUE_ZONE_SSH_CONFIG}" <<'EOF'
Host bare-alias
  User root
EOF

	run require_ssh_config_host bare-alias
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"HostName"* ]]
}

@test "remote_shell_cmd:: shell-escapes every argument" {
	run remote_shell_cmd printf '%s' "two words"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "$(printf '%q %q %q' printf '%s' "two words")" ]]
}

@test "bundle_files_to_temp:: concatenates inputs and leaves a readable file" {
	local one="${BATS_TEST_TMPDIR}/one.sh"
	local two="${BATS_TEST_TMPDIR}/two.sh"
	printf 'one\n' >"${one}"
	printf 'two\n' >"${two}"

	run bundle_files_to_temp "${one}" "${two}"
	[[ "${status}" -eq 0 ]]
	local temp="${output}"
	[[ -f "${temp}" ]]
	[[ "$(cat "${temp}")" == "$(printf 'one\ntwo\n')" ]]
	rm -f "${temp}"
}

@test "pve_ssh:: passes BatchMode and optional config file" {
	PVE_HOST="test-pve"
	export PVE_HOST

	run pve_ssh "true"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"ssh mock"* ]]
	[[ "${output}" == *"<-o>"* ]]
	[[ "${output}" == *"<BatchMode=yes>"* ]]
	[[ "${output}" == *"<ConnectTimeout=10>"* ]]
	[[ "${output}" == *"<-F>"* ]]
	[[ "${output}" == *"<${BLUE_ZONE_SSH_CONFIG}>"* ]]
	[[ "${output}" == *"<test-pve>"* ]]
	[[ "${output}" == *"<bash>"* ]]
	[[ "${output}" == *"<-s>"* ]]
}

@test "remote_ssh_stdin:: omits -n so callers can feed remote stdin" {
	source /dev/stdin <<'EOF'
ssh() {
	printf '<%s>\n' "$@"

	return 0
}
EOF
	export -f ssh

	run remote_ssh_stdin "test-user" "test-guest" tee /tmp/out
	[[ "${status}" -eq 0 ]]
	[[ "${output}" != *"<-n>"* ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<test-user>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
}
