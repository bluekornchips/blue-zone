#!/usr/bin/env bats

load ../../../helpers.sh

setup_file() {
	_setup_file "guests/opnsense/restore-config.sh"

	return 0
}

setup() {
	_setup
	_setup_local_config
	unset AGE_IDENTITY
	GUEST_VMID="100"
	PVE_HOST="${TEST_PVE_HOST}"
	export GUEST_VMID PVE_HOST
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense" "${BLUE_ZONE_HOME}/keys"
	: >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/config.xml.age"

	return 0
}

@test "restore_opnsense_config:: reads the age identity from the bundle keys directory" {
	run restore_opnsense_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"age identity missing at ${BLUE_ZONE_HOME}/keys/age.txt"* ]]
}

@test "restore_opnsense_config:: rejects an age identity that is not mode 0600" {
	: >"${BLUE_ZONE_HOME}/keys/age.txt"
	chmod 0644 "${BLUE_ZONE_HOME}/keys/age.txt"

	run restore_opnsense_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must be mode 0600"* ]]
}

@test "restore_opnsense_config:: removes plaintext when age decrypt fails" {
	_setup_fake_root
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR
	: >"${BLUE_ZONE_HOME}/keys/age.txt"
	chmod 0600 "${BLUE_ZONE_HOME}/keys/age.txt"
	_write_fake_bin age <<'EOF'
exit 1
EOF

	run restore_opnsense_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"age decrypt failed"* ]]
	[[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'blue-zone-opnsense.*')" ]]
}

@test "restore_opnsense_config:: removes plaintext when interrupted during decrypt" {
	_setup_fake_root
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR
	: >"${BLUE_ZONE_HOME}/keys/age.txt"
	chmod 0600 "${BLUE_ZONE_HOME}/keys/age.txt"
	_write_fake_bin age <<'EOF'
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		printf '<opnsense></opnsense>\n' >"${argument}"
	fi
	previous="${argument}"
done
kill -TERM "${PPID}"
EOF

	run restore_opnsense_config
	[[ "${status}" -eq 130 ]]
	[[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'blue-zone-opnsense.*')" ]]
}
