#!/usr/bin/env bats

setup_file() {
	load ../helpers.sh
	_setup_file proxmox.sh

	return 0
}

setup() {
	load ../helpers.sh
	load ../mocks.sh
	_setup
	_setup_ssh_keys_tmpdir
	_setup_local_config
	mkdir -p "${BLUE_ZONE_HOME}/proxmox"
	cat >"${BLUE_ZONE_HOME}/proxmox/secrets.env" <<'EOF'
TS_AUTHKEY=tskey-auth-test
SMTP_USERNAME=proxmox@example.test
SMTP_PASSWORD=secret-test
EOF
	cat >"${BLUE_ZONE_HOME}/proxmox/notifications.json" <<'EOF'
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
	DRY_RUN="false"
	export DRY_RUN

	return 0
}

@test "proxmox_dir:: lives under blue-zone home" {
	run proxmox_dir
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${BLUE_ZONE_HOME}/proxmox" ]]
}

@test "proxmox_setup:: dry-run does not SSH" {
	run proxmox_setup test-pve --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"would harden, install Tailscale, and apply notifications"* ]]
}

@test "proxmox_setup:: fails without secrets.env" {
	rm -f "${BLUE_ZONE_HOME}/proxmox/secrets.env"

	run proxmox_setup test-pve --dry-run
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"* ]]
}

@test "proxmox_setup:: fails on placeholder TS_AUTHKEY" {
	cat >"${BLUE_ZONE_HOME}/proxmox/secrets.env" <<'EOF'
TS_AUTHKEY=CHANGEME
SMTP_PASSWORD=secret-test
EOF

	run proxmox_setup test-pve
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"real TS_AUTHKEY"* ]]
}

@test "blue-zone proxmox:: setup dry-run via entrypoint" {
	_run_entry proxmox setup test-pve --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"would harden, install Tailscale, and apply notifications"* ]]
}

@test "proxmox_setup:: runs harden then tailscale then smtp" {
	: >"${BATS_TEST_TMPDIR}/order"

	proxmox_harden_apply() {
		printf 'harden\n' >>"${BATS_TEST_TMPDIR}/order"

		return 0
	}
	proxmox_tailscale_apply() {
		printf 'tailscale\n' >>"${BATS_TEST_TMPDIR}/order"

		return 0
	}
	proxmox_smtp_apply() {
		printf 'smtp\n' >>"${BATS_TEST_TMPDIR}/order"

		return 0
	}

	proxmox_setup test-pve
	# $(cat) strips a trailing newline; compare without that final newline.
	[[ "$(cat "${BATS_TEST_TMPDIR}/order")" == $'harden\ntailscale\nsmtp' ]]
}

@test "proxmox_setup:: fails without notifications.json" {
	rm -f "${BLUE_ZONE_HOME}/proxmox/notifications.json"

	run proxmox_setup test-pve --dry-run
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"* ]]
}

@test "proxmox_setup:: fails without SMTP_PASSWORD" {
	cat >"${BLUE_ZONE_HOME}/proxmox/secrets.env" <<'EOF'
TS_AUTHKEY=tskey-auth-test
EOF

	run proxmox_setup test-pve
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SMTP_PASSWORD"* ]]
}
