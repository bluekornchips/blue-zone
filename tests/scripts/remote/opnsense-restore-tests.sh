#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	_setup_fake_root
	SCRIPT="${REPO_ROOT}/scripts/remote/opnsense-restore.sh"

	return 0
}

@test "opnsense-restore:: rejects non-XML config" {
	local config="${BATS_TEST_TMPDIR}/bad.xml"
	printf 'not xml\n' >"${config}"

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		CONFIG_FILE="${config}" \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"not OPNsense XML"* ]]
}

@test "opnsense-restore:: rejects guest-exec host failure" {
	local config="${BATS_TEST_TMPDIR}/config.xml"
	printf '<opnsense></opnsense>\n' >"${config}"
	_write_fake_bin qm <<'EOF'
cmd="${1:-}"
case "${cmd}" in
agent)
	exit 0
	;;
guest)
	[[ "${2:-}" == "exec" ]] && exit 1
	exit 0
	;;
reboot) ;;
*) exit 1 ;;
esac
EOF

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		CONFIG_FILE="${config}" \
		WAIT_AGENT_SECONDS=1 WAIT_AGENT_SLEEP=0 \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"guest-exec copy failed"* ]]
}

@test "opnsense-restore:: rejects non-zero guest exitcode in JSON" {
	local config="${BATS_TEST_TMPDIR}/config.xml"
	printf '<opnsense></opnsense>\n' >"${config}"
	_write_fake_bin qm <<'EOF'
cmd="${1:-}"
case "${cmd}" in
agent)
	exit 0
	;;
guest)
	printf '{"exitcode":7,"exited":1}\n'
	exit 0
	;;
reboot) ;;
*) exit 1 ;;
esac
EOF

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		CONFIG_FILE="${config}" \
		WAIT_AGENT_SECONDS=1 WAIT_AGENT_SLEEP=0 \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"guest-exec copy failed"* ]]
}

@test "opnsense-restore:: streams config and reboots on success" {
	local config="${BATS_TEST_TMPDIR}/config.xml"
	printf '<opnsense></opnsense>\n' >"${config}"
	_write_fake_bin qm <<'EOF'
cmd="${1:-}"
case "${cmd}" in
agent)
	exit 0
	;;
guest)
	cat >/dev/null
	printf '{"exitcode":0,"exited":1}\n'
	exit 0
	;;
reboot) ;;
*) exit 1 ;;
esac
EOF

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		CONFIG_FILE="${config}" \
		WAIT_AGENT_SECONDS=1 WAIT_AGENT_SLEEP=0 \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"guest agent ready"* ]]
}
