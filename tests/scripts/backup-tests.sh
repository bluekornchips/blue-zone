#!/usr/bin/env bats

load ../helpers.sh
load ../mocks.sh

setup_file() {
	_setup_file "backup.sh"

	return 0
}

setup() {
	_setup
	_setup_local_config
	_setup_backup_targets
	_setup_ssh_keys_tmpdir
	_setup_backups_tmpdir
	DRY_RUN="false"
	SELECTED_PATHS=()
	GUEST_NAME="test-guest"
	GUEST_USER="test-user"
	export DRY_RUN GUEST_NAME GUEST_USER

	return 0
}

@test "list_config_paths:: returns validated remote paths" {
	run list_config_paths
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"/opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"/opt/blue-zone/data/frigate/config/config.yaml"* ]]
}

@test "list_config_paths:: rejects parent traversal" {
	cat >"${TARGETS_DIR}/backup.json" <<'EOF'
{"paths":["/opt/blue-zone/../etc"]}
EOF

	run list_config_paths
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"parent path"* ]]
}

@test "run_backup:: creates first-run directory and manifest" {
	mock_rsync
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

@test "blue-zone backup:: CLI supports dry-run selected paths" {
	run env \
		REPO_ROOT="${REPO_ROOT}" \
		LOCAL_CONFIG_DIR="${LOCAL_CONFIG_DIR}" \
		TARGETS_DIR="${TARGETS_DIR}" \
		BACKUPS_DIR="${BACKUPS_DIR}" \
		SSH_KEYS_DIR="${SSH_KEYS_DIR}" \
		"${ENTRY}" backup 201 --dry-run "${SCRIPT}"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"dry-run"* ]]
	[[ "${output}" == *"${SCRIPT}"* ]]
}
