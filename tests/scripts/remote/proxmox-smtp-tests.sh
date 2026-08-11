#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	SMTP_SCRIPT="${REPO_ROOT}/scripts/remote/proxmox-smtp.sh"
	_setup_fake_root
	_install_smtp_commands
	SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.env"
	cat >"${SECRETS_FILE}" <<'EOF'
SMTP_NAME=blue-zone-smtp
SMTP_SERVER=smtp.example.test
SMTP_PORT=587
SMTP_MODE=starttls
SMTP_FROM=proxmox@example.test
SMTP_MAILTO=alerts@example.test
SMTP_USERNAME=proxmox@example.test
SMTP_PASSWORD=secret-test
MATCHER_NAME=blue-zone-alerts
MATCH_SEVERITY=["error","warning"]
MATCH_FIELD=[]
EOF
	export SECRETS_FILE

	return 0
}

_install_smtp_commands() {
	_write_fake_bin pvesh <<'INNER'
case "${1:-}" in
get)
	if [[ "${PVESH_GET_EXISTS:-0}" == "1" ]]; then
		exit 0
	fi
	exit 1
	;;
esac
exit "${PVESH_STATUS:-0}"
INNER

	return 0
}

_source_smtp() {
	# shellcheck disable=SC1090
	source "${SMTP_SCRIPT}"

	return 0
}

@test "proxmox-smtp:: load_secrets sources and deletes SECRETS_FILE" {
	_source_smtp
	load_secrets
	[[ "${SMTP_NAME}" == "blue-zone-smtp" ]]
	[[ "${SMTP_PASSWORD}" == "secret-test" ]]
	[[ ! -f "${SECRETS_FILE}" ]]
}

@test "proxmox-smtp:: validate_secrets requires pvesh" {
	_source_smtp
	load_secrets
	PATH="/usr/bin:/bin"
	export PATH

	local status=0
	local output
	output="$(validate_secrets 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"pvesh is required"* ]]
}

@test "proxmox-smtp:: apply_notifications creates endpoint and matcher" {
	_source_smtp
	load_secrets
	apply_notifications
	_assert_fake_call "pvesh <create> </cluster/notifications/endpoints/smtp>"
	_assert_fake_call "pvesh <create> </cluster/notifications/matchers>"
	grep -Fq -- '--name' "${FAKE_ROOT}/calls.log"
	grep -Fq -- 'blue-zone-smtp' "${FAKE_ROOT}/calls.log"
	grep -Fq -- 'blue-zone-alerts' "${FAKE_ROOT}/calls.log"
}

@test "proxmox-smtp:: apply_notifications updates existing endpoint and matcher" {
	PVESH_GET_EXISTS=1
	export PVESH_GET_EXISTS
	_source_smtp
	load_secrets
	apply_notifications
	_assert_fake_call "pvesh <set> </cluster/notifications/endpoints/smtp/blue-zone-smtp>"
	_assert_fake_call "pvesh <set> </cluster/notifications/matchers/blue-zone-alerts>"
	_assert_fake_call "pvesh <set> </cluster/notifications/matchers/default-matcher>"
}

@test "proxmox-smtp:: apply_notifications fails when pvesh create fails" {
	PVESH_STATUS=1
	export PVESH_STATUS
	_source_smtp
	load_secrets

	local status=0
	apply_notifications || status=$?
	[[ "${status}" -eq 1 ]]
}
