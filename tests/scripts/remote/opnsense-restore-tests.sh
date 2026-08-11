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
	IMAGE_DIR="${FAKE_ROOT}/iso"
	export IMAGE_DIR
	mkdir -p "${IMAGE_DIR}"
	_write_fake_bin genisoimage <<'EOF'
prev=""
for a in "$@"; do
	if [[ "${prev}" == "-o" ]]; then
		: >"${a}"
	fi
	prev="${a}"
done
EOF

	return 0
}

@test "opnsense-restore:: rejects non-XML config" {
	local config="${BATS_TEST_TMPDIR}/bad.xml"
	printf 'not xml\n' >"${config}"

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		IMAGE_DIR="${IMAGE_DIR}" CONFIG_FILE="${config}" \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"not OPNsense XML"* ]]
}

@test "opnsense-restore:: cleans workdir after guest-exec failure" {
	local config="${BATS_TEST_TMPDIR}/config.xml"
	printf '<opnsense></opnsense>\n' >"${config}"
	_write_fake_bin qm <<'EOF'
cmd="${1:-}"
case "${cmd}" in
agent)
	exit 0
	;;
guest)
	# qm guest exec <vmid> -- ...
	[[ "${2:-}" == "exec" ]] && exit 1
	exit 0
	;;
set | start | stop | reboot) ;;
*) exit 1 ;;
esac
EOF

	run env PATH="${FAKE_ROOT}/bin:${PATH}" FAKE_ROOT="${FAKE_ROOT}" \
		TMPDIR="${BATS_TEST_TMPDIR}" IMAGE_DIR="${IMAGE_DIR}" CONFIG_FILE="${config}" \
		WAIT_AGENT_SECONDS=1 WAIT_AGENT_SLEEP=0 \
		bash "${SCRIPT}" 200
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"guest-exec copy failed"* ]]
	local leftover
	leftover="$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -type d -name 'blue-zone-opnsense-iso.*' 2>/dev/null | wc -l)"
	[[ "${leftover}" -eq 0 ]]
	[[ -e "${IMAGE_DIR}/blue-zone-opnsense-200-config.iso" ]]
}
