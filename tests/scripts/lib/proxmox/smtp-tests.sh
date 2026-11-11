#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	source "${REPO_ROOT}/scripts/lib/proxmox/common.sh"
	source "${REPO_ROOT}/scripts/lib/proxmox/smtp.sh"
	PVE_HOST="test-pve"
	SMTP_USERNAME="proxmox@example.test"
	SMTP_PASSWORD="secret-test"
	export PVE_HOST SMTP_USERNAME SMTP_PASSWORD

	NOTIFICATIONS="${BATS_TEST_TMPDIR}/notifications.json"
	cat >"${NOTIFICATIONS}" <<'EOF'
{
  "smtp": {
    "name": "blue-zone-smtp",
    "server": "smtp.example.test",
    "port": 587,
    "mode": "starttls",
    "from_address": "proxmox@example.test",
    "mailto": "alerts@example.test"
  },
  "matcher": {
    "name": "blue-zone-alerts",
    "match_severity": ["error", "warning"],
    "match_field": []
  }
}
EOF
	export NOTIFICATIONS

	return 0
}

@test "proxmox_smtp_apply:: rejects empty or CHANGEME SMTP_PASSWORD" {
	local value
	for value in "" "CHANGEME"; do
		SMTP_PASSWORD="${value}"
		export SMTP_PASSWORD

		local status=0
		local output
		output="$(proxmox_smtp_apply "${NOTIFICATIONS}" 2>&1)" || status=$?
		[[ "${status}" -eq 1 ]]
		[[ "${output}" == *"set a real SMTP_PASSWORD"* ]]
	done
}

@test "proxmox_smtp_apply:: rejects invalid notifications.json" {
	printf '{}\n' >"${NOTIFICATIONS}"

	local status=0
	proxmox_smtp_apply "${NOTIFICATIONS}" >/dev/null 2>&1 || status=$?
	[[ "${status}" -eq 1 ]]
}

@test "proxmox_smtp_apply:: uploads secrets and runs remote script" {
	pve_upload_secrets() {
		cat "$1" >"${BATS_TEST_TMPDIR}/body"
		printf '/tmp/blue-zone-pve-secrets.SMTP\n'

		return 0
	}
	pve_run_remote_script() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/remote-script"
		printf '%s' "$2" >"${BATS_TEST_TMPDIR}/remote-secrets"

		return 0
	}

	proxmox_smtp_apply "${NOTIFICATIONS}"
	grep -Fxq "${REPO_ROOT}/scripts/remote/proxmox-smtp.sh" "${BATS_TEST_TMPDIR}/remote-script"
	grep -Fxq "/tmp/blue-zone-pve-secrets.SMTP" "${BATS_TEST_TMPDIR}/remote-secrets"
	grep -Fq 'SMTP_NAME=blue-zone-smtp' "${BATS_TEST_TMPDIR}/body"
	grep -Fq 'SMTP_PASSWORD=secret-test' "${BATS_TEST_TMPDIR}/body"
	grep -Fq 'MATCHER_NAME=blue-zone-alerts' "${BATS_TEST_TMPDIR}/body"
}

@test "proxmox_smtp_apply:: cleans remote secrets when remote fails" {
	pve_upload_secrets() {
		printf '/tmp/blue-zone-pve-secrets.FAIL\n'

		return 0
	}
	pve_run_remote_script() {
		return 1
	}
	pve_remove_remote_secrets() {
		printf '%s' "$1" >"${BATS_TEST_TMPDIR}/removed"

		return 0
	}

	local status=0
	local output
	output="$(proxmox_smtp_apply "${NOTIFICATIONS}" 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"remote apply failed"* ]]
	grep -Fxq "/tmp/blue-zone-pve-secrets.FAIL" "${BATS_TEST_TMPDIR}/removed"
}
