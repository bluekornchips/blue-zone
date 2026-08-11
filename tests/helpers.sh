#!/usr/bin/env bash
#
# Shared Bats test helpers.
#

# Resolve REPO_ROOT and ENTRY for bats suites. Optionally set SCRIPT.
#
# Arguments:
# - $1 optional script path relative to scripts/, e.g. backup.sh or bin/shodan-audit.sh
#
# Side Effects:
# - Exports REPO_ROOT and ENTRY
# - Exports SCRIPT when $1 is set
#
# Returns:
# - 0 on success
# - 1 when the repository root, entrypoint, or script cannot be resolved
_setup_file() {
	local script_name="${1:-}"

	if [[ -z "${REPO_ROOT:-}" ]]; then
		REPO_ROOT="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)" || {
			echo "_setup_file:: cannot resolve repository root" >&2
			return 1
		}
	fi
	export REPO_ROOT

	ENTRY="${REPO_ROOT}/scripts/bin/blue-zone.sh"
	[[ -f "${ENTRY}" ]] || {
		echo "_setup_file:: entrypoint not found: ${ENTRY}" >&2
		return 1
	}
	export ENTRY

	if [[ -n "${script_name}" ]]; then
		SCRIPT="${REPO_ROOT}/scripts/${script_name}"
		[[ -f "${SCRIPT}" ]] || {
			echo "_setup_file:: script not found: ${SCRIPT}" >&2
			return 1
		}
		export SCRIPT
	fi

	return 0
}

_setup() {
	source "${REPO_ROOT}/scripts/lib/common.sh"
	if [[ -n "${SCRIPT:-}" ]]; then
		source "${SCRIPT}"
	fi

	return 0
}

_setup_ssh_keys_tmpdir() {
	SSH_KEYS_DIR="${BATS_TEST_TMPDIR}/ssh-keys"
	mkdir -p "${SSH_KEYS_DIR}"
	export SSH_KEYS_DIR
	write_mock_ssh_keys

	return 0
}

_setup_local_config() {
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	mkdir -p "${BLUE_ZONE_HOME}/guests/100"
	LOCAL_CONFIG_FILE="${BLUE_ZONE_HOME}/guests/100/config.json"
	export BLUE_ZONE_HOME LOCAL_CONFIG_FILE
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "debian",
  "pve_host": "test-pve",
  "name": "test-guest",
  "storage": "local-lvm",
  "template": 9000,
  "memory_mb": 2048,
  "cores": 1,
  "data_disk": "",
  "ip": "",
  "gateway": ""
}
EOF

	BLUE_ZONE_SSH_CONFIG="${BATS_TEST_TMPDIR}/ssh-config"
	export BLUE_ZONE_SSH_CONFIG
	cat >"${BLUE_ZONE_SSH_CONFIG}" <<'EOF'
Host test-pve
  HostName 203.0.113.10
  User root

Host test-guest
  HostName 203.0.113.50
  User root
EOF

	return 0
}

_setup_backup_targets() {
	mkdir -p "${BLUE_ZONE_HOME}/guests/100"
	cat >"${BLUE_ZONE_HOME}/guests/100/backup-paths.json" <<'EOF'
{
  "paths": [
    "/opt/blue-zone/data/forgejo",
    "/opt/blue-zone/data/frigate/config/config.yaml"
  ]
}
EOF

	return 0
}

_setup_backups_tmpdir() {
	BACKUPS_DIR="${BATS_TEST_TMPDIR}/backups"
	mkdir -p "${BACKUPS_DIR}"
	export BACKUPS_DIR

	return 0
}

_run_entry() {
	run env \
		REPO_ROOT="${REPO_ROOT}" \
		BLUE_ZONE_HOME="${BLUE_ZONE_HOME}" \
		SSH_KEYS_DIR="${SSH_KEYS_DIR}" \
		BLUE_ZONE_SSH_CONFIG="${BLUE_ZONE_SSH_CONFIG}" \
		BACKUPS_DIR="${BACKUPS_DIR:-}" \
		"${ENTRY}" "$@"

	return 0
}

_assert_all_service_compose_flags() {
	local output_text="$1"
	local service

	while IFS= read -r service; do
		[[ "${output_text}" == *"--project-directory /opt/blue-zone/data/${service}"* ]] || return 1
		[[ "${output_text}" == *"-f /opt/blue-zone/data/${service}/docker-compose.yaml"* ]] || return 1
	done < <(list_install_services)

	return 0
}

_setup_fake_root() {
	FAKE_ROOT="${BATS_TEST_TMPDIR}/fake-root"
	mkdir -p "${FAKE_ROOT}/bin"
	: >"${FAKE_ROOT}/calls.log"
	PATH="${FAKE_ROOT}/bin:${PATH}"
	export FAKE_ROOT PATH

	return 0
}

_write_fake_bin() {
	local name="$1"
	local path="${FAKE_ROOT}/bin/${name}"

	{
		cat <<EOF
#!/usr/bin/env bash
printf '%s' '${name}' >>"\${FAKE_ROOT}/calls.log"
printf ' <%s>' "\$@" >>"\${FAKE_ROOT}/calls.log"
printf '\n' >>"\${FAKE_ROOT}/calls.log"
EOF
		cat
	} >"${path}"
	chmod +x "${path}"

	return 0
}

_assert_fake_call() {
	grep -Fq -- "$1" "${FAKE_ROOT}/calls.log"
	return $?
}

_assert_no_fake_call() {
	if grep -Fq -- "$1" "${FAKE_ROOT}/calls.log"; then
		echo "_assert_no_fake_call:: unexpected: $1" >&2
		return 1
	fi

	return 0
}

_load_default_values() {
	source "${REPO_ROOT}/config/defaults.sh"

	return 0
}
