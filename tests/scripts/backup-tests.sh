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
	cat >"${BLUE_ZONE_HOME}/guests/100/backup-paths.json" <<'EOF'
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
	_run_entry backup 100 --dry-run "${SCRIPT}"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"dry-run"* ]]
	[[ "${output}" == *"${SCRIPT}"* ]]
}

@test "backup_provider:: defaults to paths and reads opnsense" {
	run backup_provider
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "paths" ]]

	cat >"${BLUE_ZONE_HOME}/guests/100/backup-paths.json" <<'EOF'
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
	cat >"${BLUE_ZONE_HOME}/guests/100/backup-paths.json" <<'EOF'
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
