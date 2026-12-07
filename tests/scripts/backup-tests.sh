#!/usr/bin/env bats

setup_file() {
	load ../helpers.sh
	_setup_file backup.sh

	return 0
}

setup() {
	load ../helpers.sh
	load ../mocks.sh
	_setup
	_setup_local_config
	_setup_backup_targets
	_setup_ssh_keys_tmpdir
	_setup_backups_tmpdir
	_setup_fake_root
	DRY_RUN="false"
	SELECTED_PATHS=()
	GUEST_VMID="100"
	GUEST_NAME="test-guest"
	GUEST_USER="root"
	export DRY_RUN GUEST_VMID GUEST_NAME GUEST_USER

	return 0
}

@test "list_config_paths:: returns validated remote paths" {
	run list_config_paths
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"/opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"/opt/blue-zone/data/frigate/config/config.yaml"* ]]
}

@test "list_config_paths:: rejects parent traversal" {
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/backup-paths.json" <<'EOF'
{"paths":["/opt/blue-zone/../etc"]}
EOF

	run list_config_paths
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"parent path"* ]]
}

@test "require_contained_destination:: rejects paths that escape the staging root" {
	run require_contained_destination \
		"${BACKUPS_DIR}/run.mock.partial" \
		"${BACKUPS_DIR}/other/escape"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"escapes staging directory"* ]]
}

@test "require_contained_destination:: accepts a path under the staging root" {
	run require_contained_destination \
		"${BACKUPS_DIR}/run.mock.partial" \
		"${BACKUPS_DIR}/run.mock.partial/remote/test-guest/opt"
	[[ "${status}" -eq 0 ]]
}

@test "run_backup:: creates first-run directory and manifest" {
	_install_rsync
	SELECTED_PATHS=("${SCRIPT}")
	export SELECTED_PATHS
	rm -rf -- "${BACKUPS_DIR}"

	run run_backup
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"run_backup:: wrote"* ]]
	local run_directory=""
	local candidate
	for candidate in "${BACKUPS_DIR}"/*; do
		if [[ -d "${candidate}" && "${candidate}" != *.partial ]]; then
			run_directory="${candidate}"
		fi
	done
	[[ -n "${run_directory}" ]]
	local manifest="${run_directory}/manifest.json"
	[[ -f "${manifest}" ]]
	jq -e \
		'.epoch | type == "number"' \
		"${manifest}" >/dev/null
	jq -e \
		'.sources.remote == [
			"/opt/blue-zone/data/forgejo",
			"/opt/blue-zone/data/frigate/config/config.yaml"
		]' "${manifest}" >/dev/null
	jq -e --arg source "${SCRIPT}" \
		'.sources.local == [$source]' \
		"${manifest}" >/dev/null
}

@test "run_backup:: failed transfer leaves no staging or completed directory" {
	MOCK_RSYNC_COUNT=0
	export MOCK_RSYNC_COUNT
	rsync() {
		MOCK_RSYNC_COUNT=$((MOCK_RSYNC_COUNT + 1))
		[[ "${MOCK_RSYNC_COUNT}" -le 1 ]]

		return $?
	}
	export -f rsync

	run run_backup
	[[ "${status}" -eq 1 ]]
	local path
	for path in "${BACKUPS_DIR}"/*; do
		[[ ! -e "${path}" ]]
	done
}

@test "blue-zone backup:: CLI smoke supports dry-run selected paths" {
	_run_entry backup test-pve 100 --dry-run "${SCRIPT}"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"dry-run"* ]]
	[[ "${output}" == *"${SCRIPT}"* ]]
}

@test "blue-zone backup:: dry-run does not create the lab key" {
	rm -f "${SSH_KEYS_DIR}/blue-zone_ed25519" "${SSH_KEYS_DIR}/blue-zone_ed25519.pub"

	_run_entry backup test-pve 100 --dry-run "${SCRIPT}"
	[[ "${status}" -eq 0 ]]
	[[ ! -e "${SSH_KEYS_DIR}/blue-zone_ed25519" ]]
}

@test "backup_provider:: defaults to paths and reads opnsense" {
	run backup_provider
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "paths" ]]

	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/backup-paths.json" <<'EOF'
{"paths":[],"provider":"opnsense","retention":20,"include_rrd":false}
EOF
	run backup_provider
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "opnsense" ]]
}

@test "run_backup:: dry-run reports opnsense provider" {
	GUEST_TYPE="opnsense"
	DRY_RUN="true"
	export GUEST_TYPE DRY_RUN
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/backup-paths.json" <<'EOF'
{"paths":[],"provider":"opnsense","retention":20,"include_rrd":false}
EOF

	run run_backup
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"provider opnsense"* ]]
	[[ "${output}" == *"age-encrypt OPNsense config.xml"* ]]
}

@test "run_backup:: first-run manifest includes provider" {
	_install_rsync
	SELECTED_PATHS=("${SCRIPT}")
	export SELECTED_PATHS
	rm -rf -- "${BACKUPS_DIR}"

	run run_backup
	[[ "${status}" -eq 0 ]]
	local run_directory=""
	local candidate
	for candidate in "${BACKUPS_DIR}"/*; do
		if [[ -d "${candidate}" && "${candidate}" != *.partial ]]; then
			run_directory="${candidate}"
		fi
	done
	[[ -n "${run_directory}" ]]
	jq -e '.provider == "paths" and .type == "debian"' \
		"${run_directory}/manifest.json" >/dev/null
}

@test "backup_provider_opnsense:: passes API credentials through a curl config, not argv" {
	_setup_fake_root
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense"
	local cacert="${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/ca.pem"
	: >"${cacert}"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env" <<EOF
OPNSENSE_URL=https://203.0.113.1
OPNSENSE_API_KEY=key-test
OPNSENSE_API_SECRET=secret-test
AGE_RECIPIENT=age1testrecipient
OPNSENSE_CACERT=${cacert}
EOF
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env"
	_write_fake_bin curl <<'INNER'
printf '%s\n' "$@" >"${FAKE_ROOT}/curl-args"
config=""
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-K" ]]; then
		config="${argument}"
	fi

	if [[ "${previous}" == "-o" ]]; then
		output="${argument}"
	fi

	previous="${argument}"
done

cp "${config}" "${FAKE_ROOT}/curl-config.seen"
printf '<opnsense></opnsense>\n' >"${output}"
INNER
	_write_fake_bin age <<'INNER'
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		: >"${argument}"
	fi

	previous="${argument}"
done
INNER

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BATS_TEST_TMPDIR}/staging"
	[[ "${status}" -eq 0 ]]

	run ! grep -Fq -- 'secret-test' "${FAKE_ROOT}/curl-args"

	run ! grep -Fq -- 'key-test' "${FAKE_ROOT}/curl-args"
	grep -Fxq 'user = "key-test:secret-test"' "${FAKE_ROOT}/curl-config.seen"
	grep -Fxq "cacert = \"${cacert}\"" "${FAKE_ROOT}/curl-config.seen"
	[[ -f "${BATS_TEST_TMPDIR}/staging/opnsense/meta.json" ]]
}

@test "backup_provider_opnsense:: rejects a missing OPNSENSE_CACERT file" {
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env" <<'EOF'
OPNSENSE_URL=https://203.0.113.1
OPNSENSE_API_KEY=key-test
OPNSENSE_API_SECRET=secret-test
AGE_RECIPIENT=age1testrecipient
OPNSENSE_CACERT=/tmp/missing-opnsense-ca.pem
EOF
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env"

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BATS_TEST_TMPDIR}/staging"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"OPNSENSE_CACERT file is missing"* ]]
}

@test "backup_provider_opnsense:: rejects CHANGEME API credentials" {
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env" <<'EOF'
OPNSENSE_URL=https://203.0.113.1
OPNSENSE_API_KEY=CHANGEME
OPNSENSE_API_SECRET=secret-test
AGE_RECIPIENT=age1testrecipient
EOF
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env"

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BATS_TEST_TMPDIR}/staging"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"replace CHANGEME in opnsense/secrets.env"* ]]
}

# Write a valid opnsense/secrets.env under the test BLUE_ZONE_HOME.
_write_opnsense_secrets() {
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env" <<'EOF'
OPNSENSE_URL=https://203.0.113.1
OPNSENSE_API_KEY=key-test
OPNSENSE_API_SECRET=secret-test
AGE_RECIPIENT=age1testrecipient
EOF
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/secrets.env"

	return 0
}

# Write curl and age mocks for the OPNsense provider.
# Knobs: MOCK_INTERRUPT=1 sends TERM to the caller after the download,
# MOCK_AGE_FAIL=1 makes age exit 1.
_write_opnsense_mocks() {
	_write_fake_bin curl <<'EOF'
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${argument}"
	fi
	previous="${argument}"
done
printf '<opnsense></opnsense>\n' >"${output}"
[[ "${MOCK_INTERRUPT:-}" == "1" ]] && kill -TERM "${PPID}"
exit 0
EOF
	_write_fake_bin age <<'EOF'
[[ "${MOCK_AGE_FAIL:-}" == "1" ]] && exit 1
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${argument}"
	fi
	previous="${argument}"
done
printf 'encrypted\n' >"${output}"
EOF

	return 0
}

@test "backup_provider_opnsense:: stages only the encrypted config" {
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR
	_write_opnsense_secrets
	_write_opnsense_mocks

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BACKUPS_DIR}/run.partial"
	[[ "${status}" -eq 0 ]]
	[[ -z "$(find "${BACKUPS_DIR}" -name 'config.xml')" ]]
	[[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'blue-zone-opnsense.*')" ]]
	diff -q "${BACKUPS_DIR}/run.partial/opnsense/config.xml.age" \
		"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/opnsense/config.xml.age"
}

@test "backup_provider_opnsense:: removes plaintext when encryption fails" {
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR MOCK_AGE_FAIL=1
	_write_opnsense_secrets
	_write_opnsense_mocks

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BACKUPS_DIR}/run.partial"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"age encrypt failed"* ]]
	[[ -z "$(find "${BACKUPS_DIR}" -name 'config.xml')" ]]
	[[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'blue-zone-opnsense.*')" ]]
}

@test "backup_provider_opnsense:: removes plaintext and curl config when interrupted" {
	TMPDIR="${BATS_TEST_TMPDIR}"
	export TMPDIR MOCK_INTERRUPT=1
	_write_opnsense_secrets
	_write_opnsense_mocks

	backup_ensure_provider opnsense
	run backup_provider_opnsense "${BACKUPS_DIR}/run.partial"
	[[ "${status}" -eq 130 ]]
	[[ -z "$(find "${BACKUPS_DIR}" -name 'config.xml')" ]]
	[[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'blue-zone-opnsense.*')" ]]
}
