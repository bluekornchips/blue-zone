#!/usr/bin/env bash
#
# Shared Bats test helpers.
#

_setup_file() {
	local script_name="$1"

	if [[ -z "${REPO_ROOT:-}" ]]; then
		REPO_ROOT="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)" || {
			echo "Cannot resolve repository root" >&2
			return 1
		}
	fi
	GIT_ROOT="${REPO_ROOT}"
	export REPO_ROOT GIT_ROOT
	ENTRY="${REPO_ROOT}/scripts/bin/blue-zone.sh"
	SCRIPT="${REPO_ROOT}/scripts/${script_name}"
	[[ -f "${ENTRY}" ]] || {
		echo "Entrypoint not found: ${ENTRY}" >&2
		return 1
	}
	[[ -f "${SCRIPT}" ]] || {
		echo "Script not found: ${SCRIPT}" >&2
		return 1
	}
	export ENTRY SCRIPT

	return 0
}

_setup_cli() {
	if [[ -z "${REPO_ROOT:-}" ]]; then
		REPO_ROOT="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)" || {
			echo "Cannot resolve repository root" >&2
			return 1
		}
	fi
	GIT_ROOT="${REPO_ROOT}"
	export REPO_ROOT GIT_ROOT
	ENTRY="${REPO_ROOT}/scripts/bin/blue-zone.sh"
	[[ -f "${ENTRY}" ]] || {
		echo "Entrypoint not found: ${ENTRY}" >&2
		return 1
	}
	export ENTRY

	return 0
}

_setup() {
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${SCRIPT}"

	return 0
}

_setup_ssh_keys_tmpdir() {
	SSH_KEYS_DIR="${BATS_TEST_TMPDIR}/ssh-keys"
	mkdir -p "${SSH_KEYS_DIR}"
	export SSH_KEYS_DIR

	return 0
}

_setup_local_config() {
	LOCAL_CONFIG_DIR="${BATS_TEST_TMPDIR}/config"
	mkdir -p "${LOCAL_CONFIG_DIR}"
	LOCAL_CONFIG_FILE="${LOCAL_CONFIG_DIR}/vm.201.json"
	export LOCAL_CONFIG_DIR LOCAL_CONFIG_FILE
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "debian",
  "pve_host": "test-pve",
  "name": "test-guest",
  "guest_user": "test-user",
  "storage": "local-lvm",
  "template": 9000,
  "memory_mb": 4096,
  "cores": 2,
  "data_disk": "",
  "ip": "",
  "gateway": ""
}
EOF

	return 0
}

_setup_backup_targets() {
	TARGETS_DIR="${BATS_TEST_TMPDIR}/targets"
	mkdir -p "${TARGETS_DIR}"
	export TARGETS_DIR
	cat >"${TARGETS_DIR}/backup.json" <<'EOF'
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
