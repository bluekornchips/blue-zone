#!/usr/bin/env bats
#
# Tests for the Mullvad LXC profile.
#

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	_setup_fake_root
	source "${REPO_ROOT}/config/defaults.sh"
	source "${REPO_ROOT}/scripts/lib/config.sh"
	source "${REPO_ROOT}/scripts/lib/transport.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/mullvad.sh"
	VMID=104
	GUEST_VMID=104
	TEST_PVE_HOST="test-pve"
	PVE_HOST="test-pve"
	TS_AUTHKEY="tskey-test"
	TS_EXTRA_ARGS=""
	SERVICES="exit"
	LAN_CIDR="203.0.113.0/24"
	FRIGATE_TARGET=""
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	HOST_DEV_ROOT="${FAKE_ROOT}"
	export VMID GUEST_VMID TEST_PVE_HOST PVE_HOST TS_AUTHKEY TS_EXTRA_ARGS SERVICES LAN_CIDR
	export FRIGATE_TARGET BLUE_ZONE_HOME HOST_DEV_ROOT
	mkdir -p "${FAKE_ROOT}/dev/net"
	: >"${FAKE_ROOT}/dev/net/tun"
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
exit 0
INNER

	return 0
}

_write_mullvad_config() {
	local dir="${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/${GUEST_VMID}/mullvad"
	mkdir -p "${dir}"
	cat >"${dir}/mullvad.conf" <<'EOF'
[Interface]
PrivateKey = test-private
Address = 10.64.0.2/32

[Peer]
PublicKey = test-public
AllowedIPs = 0.0.0.0/0
Endpoint = 203.0.113.10:51820
EOF

	return 0
}

@test "mullvad_resource_defaults:: uses Mullvad defaults" {
	mullvad_resource_defaults
	[[ "${GUEST_CONFIG_MEMORY_DEFAULT}" == "${DEFAULT_MULLVAD_MEMORY_MB}" ]]
	[[ "${GUEST_CONFIG_CORES_DEFAULT}" == "${DEFAULT_MULLVAD_CORES}" ]]
	[[ "${GUEST_CONFIG_LXC_ROOTFS_GB}" == "${DEFAULT_MULLVAD_ROOTFS_GB}" ]]
}

@test "mullvad_parse_config:: creates an exit-only service" {
	local config="${BATS_TEST_TMPDIR}/config.json"

	printf '%s\n' '{}' >"${config}"
	GUEST_CONFIG_STATIC_IP="203.0.113.52/24"
	export GUEST_CONFIG_STATIC_IP

	mullvad_parse_config "${config}"
	[[ "${GUEST_CONFIG_SERVICES}" == "exit" ]]
	[[ "${GUEST_CONFIG_LAN_CIDR}" == "203.0.113.0/24" ]]
}

@test "mullvad_provision_env:: includes Tailscale and mullvad.conf" {
	GUEST_PROVISION_ENV=()
	_write_mullvad_config

	mullvad_provision_env

	local joined="${GUEST_PROVISION_ENV[*]}"
	local secrets="${GUEST_PROVISION_SECRETS[*]}"
	[[ "${secrets}" == *"TS_AUTHKEY=tskey-test"* ]]
	[[ "${joined}" != *"TS_AUTHKEY="* ]]
	[[ "${joined}" == *"MULLVAD_WG_CONFIG_BASE64="* ]]
	printf '%s' "${MULLVAD_WG_CONFIG_BASE64}" | base64 -d | grep -Fq '[Interface]'
}

@test "mullvad_provision_env:: fails when mullvad.conf is missing" {
	GUEST_PROVISION_ENV=()

	run mullvad_provision_env
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"*"mullvad.conf"* ]]
}

@test "mullvad_preflight:: requires encoded config" {
	MULLVAD_WG_CONFIG_BASE64=""
	export MULLVAD_WG_CONFIG_BASE64

	run mullvad_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"WireGuard config is required"* ]]
}

@test "mullvad_attach_devices:: delegates Tailscale TUN" {
	mullvad_attach_devices
	grep -Fq -- '/dev/net/tun' "${FAKE_ROOT}/pct.log"
	run ! grep -Fq -- '--features nesting=1' "${FAKE_ROOT}/pct.log"
}

@test "install_mullvad_guest:: overwrites config and starts WireGuard" {
	MULLVAD_WG_CONFIG="${FAKE_ROOT}/etc/wireguard/wg-mullvad.conf"
	MULLVAD_WG_CONFIG_BASE64="$(printf '%s\n' \
		'[Interface]' \
		'PrivateKey = test' \
		'Address = 10.64.0.2/32' \
		'DNS = 10.64.0.1' \
		'[Peer]' \
		'PublicKey = test' \
		'AllowedIPs = 0.0.0.0/0' \
		'Endpoint = 203.0.113.10:51820' | base64 | tr -d '\n')"
	export MULLVAD_WG_CONFIG MULLVAD_WG_CONFIG_BASE64
	_write_fake_bin apt-get <<'EOF'
exit 0
EOF
	_write_fake_bin systemctl <<'EOF'
exit 0
EOF

	install_mullvad_guest

	grep -Fq 'PrivateKey = test' "${MULLVAD_WG_CONFIG}"
	grep -Fq 'DNS = 10.64.0.1' "${MULLVAD_WG_CONFIG}"
}

@test "configure_mullvad:: passes WireGuard config" {
	MULLVAD_WG_CONFIG_BASE64="dGVzdA=="
	export MULLVAD_WG_CONFIG_BASE64

	configure_mullvad
	grep -Fq -- 'MULLVAD_WG_CONFIG_BASE64=dGVzdA==' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'install_mullvad_guest' "${FAKE_ROOT}/pct.log"
}

@test "mullvad_health:: checks Tailscale and WireGuard" {
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
case "$*" in
	*"wg show wg-mullvad latest-handshakes"*) printf 'test-public\t1723381200\n' ;;
esac
exit 0
INNER

	mullvad_health
	grep -Fq -- 'wg-quick@wg-mullvad.service' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'wg show wg-mullvad latest-handshakes' "${FAKE_ROOT}/pct.log"
}
