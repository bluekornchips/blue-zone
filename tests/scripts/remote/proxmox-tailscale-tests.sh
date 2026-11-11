#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	TAILSCALE_SCRIPT="${REPO_ROOT}/scripts/remote/proxmox-tailscale.sh"
	_setup_fake_root
	APT_KEYRINGS_DIR="${FAKE_ROOT}/etc/apt/keyrings"
	APT_SOURCES_DIR="${FAKE_ROOT}/etc/apt/sources.list.d"
	OS_RELEASE_FILE="${FAKE_ROOT}/etc/os-release"
	mkdir -p "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}"
	printf 'VERSION_CODENAME=bookworm\n' >"${OS_RELEASE_FILE}"
	_install_tailscale_commands
	SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.env"
	cat >"${SECRETS_FILE}" <<'EOF'
TS_AUTHKEY=tskey-auth-test
TS_EXTRA_ARGS=--advertise-tags=tag:pve
EOF
	export SECRETS_FILE

	return 0
}

_install_tailscale_commands() {
	_write_fake_bin apt-get <<'INNER'
exit "${APT_GET_STATUS:-0}"
INNER

	_write_fake_bin install <<'INNER'
exit 0
INNER

	_write_fake_bin curl <<'INNER'
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${argument}"
	fi
	previous="${argument}"
done
: >"${output}"
INNER

	_write_fake_bin systemctl <<'INNER'
if [[ "${1:-}" == "is-active" ]]; then
	exit "${SYSTEMCTL_ACTIVE_STATUS:-1}"
fi
exit 0
INNER

	_write_fake_bin tailscale <<'INNER'
exit "${TAILSCALE_STATUS:-0}"
INNER

	return 0
}

_source_tailscale() {
	export APT_KEYRINGS_DIR APT_SOURCES_DIR OS_RELEASE_FILE
	# shellcheck disable=SC1090
	source "${TAILSCALE_SCRIPT}"

	return 0
}

@test "proxmox-tailscale:: load_secrets sources and deletes SECRETS_FILE" {
	_source_tailscale
	load_secrets
	[[ "${TS_AUTHKEY}" == "tskey-auth-test" ]]
	[[ ! -f "${SECRETS_FILE}" ]]
}

@test "proxmox-tailscale:: load_secrets fails when SECRETS_FILE is missing" {
	_source_tailscale
	SECRETS_FILE="${BATS_TEST_TMPDIR}/missing.env"
	export SECRETS_FILE

	local status=0
	local output
	output="$(load_secrets 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SECRETS_FILE is required"* ]]
}

@test "proxmox-tailscale:: install_tailscale skips when already active" {
	_write_fake_bin tailscale <<'INNER'
exit 0
INNER
	SYSTEMCTL_ACTIVE_STATUS=0
	export SYSTEMCTL_ACTIVE_STATUS
	_source_tailscale

	local output
	output="$(install_tailscale)"
	[[ "${output}" == *"already installed"* ]]
	_assert_no_fake_call "apt-get"
}

@test "proxmox-tailscale:: install_tailscale writes repo and enables service" {
	_source_tailscale
	install_tailscale
	[[ -f "${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg" ]]
	[[ -f "${APT_SOURCES_DIR}/tailscale.list" ]]
	grep -Fq 'pkgs.tailscale.com' "${APT_SOURCES_DIR}/tailscale.list"
	_assert_fake_call "systemctl <enable> <--now> <tailscaled>"
}

@test "proxmox-tailscale:: bring_up_tailscale reads the auth key from a 0600 file, not argv" {
	_write_fake_bin tailscale <<'INNER'
for argument in "$@"; do
	if [[ "${argument}" == --auth-key=file:* ]]; then
		path="${argument#--auth-key=file:}"
		cp "${path}" "${FAKE_ROOT}/authkey.seen"
		stat -c '%a' "${path}" >"${FAKE_ROOT}/authkey.mode"
	fi
done
INNER
	_source_tailscale
	TS_AUTHKEY="tskey-auth-test"
	TS_EXTRA_ARGS="--advertise-tags=tag:pve"
	export TS_AUTHKEY TS_EXTRA_ARGS

	bring_up_tailscale
	[[ "$(cat "${FAKE_ROOT}/authkey.seen")" == "tskey-auth-test" ]]
	[[ "$(cat "${FAKE_ROOT}/authkey.mode")" == "600" ]]
	grep -Fq -- '--advertise-tags=tag:pve' "${FAKE_ROOT}/calls.log"

	run ! grep -Fq -- 'tskey-auth-test' "${FAKE_ROOT}/calls.log"
}

@test "proxmox-tailscale:: bring_up_tailscale fails when up fails" {
	TAILSCALE_STATUS=1
	export TAILSCALE_STATUS
	_source_tailscale
	TS_AUTHKEY="tskey-auth-test"
	export TS_AUTHKEY

	local status=0
	bring_up_tailscale || status=$?
	[[ "${status}" -eq 1 ]]
}
