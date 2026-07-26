#!/usr/bin/env bats
#
# Tests for scripts/guests/lxc/tailscale.sh profile helpers.
#

load ../../../helpers.sh
load ../../../mocks.sh

setup_file() {
	_setup_file

	return 0
}

setup() {
	_setup_fake_root
	source "${REPO_ROOT}/config/default-values.sh"
	source "${REPO_ROOT}/scripts/lib/transport.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"
	VMID=101
	TS_AUTHKEY="tskey-test"
	TS_EXTRA_ARGS=""
	SERVICES=""
	LAN_CIDR=""
	FRIGATE_TARGET=""
	PVE_HOST="test-pve"
	HOST_DEV_ROOT="${FAKE_ROOT}"
	export VMID TS_AUTHKEY TS_EXTRA_ARGS SERVICES LAN_CIDR FRIGATE_TARGET PVE_HOST HOST_DEV_ROOT
	mkdir -p "${FAKE_ROOT}/dev/net"
	: >"${FAKE_ROOT}/dev/net/tun"
	_write_fake_bin pct <<'INNER'
printf '%s\n' "$*" >>"${FAKE_ROOT}/pct.log"
exit 0
INNER

	return 0
}

@test "tailscale::_tailscale_has_service finds members" {
	run _tailscale_has_service "exit,frigate" "exit"
	[[ "${status}" -eq 0 ]]

	run _tailscale_has_service "exit,frigate" "frigate"
	[[ "${status}" -eq 0 ]]

	run _tailscale_has_service "exit" "frigate"
	[[ "${status}" -eq 1 ]]
}

@test "tailscale::provision_env derives frigate target from pve_host" {
	_install_ssh
	SERVICES="frigate"
	GUEST_PROVISION_ENV=()
	export SERVICES

	tailscale_provision_env

	local joined="${GUEST_PROVISION_ENV[*]}"
	[[ "${joined}" == *"FRIGATE_TARGET=203.0.113.10:8971"* ]]
}

@test "tailscale::provision_env leaves frigate target empty without service" {
	SERVICES="exit"
	GUEST_PROVISION_ENV=()
	export SERVICES

	tailscale_provision_env

	local joined="${GUEST_PROVISION_ENV[*]}"
	[[ "${joined}" == *"FRIGATE_TARGET="* ]]
	[[ "${joined}" != *"FRIGATE_TARGET=203.0.113.10:8971"* ]]
}

@test "tailscale::preflight requires LAN_CIDR for exit" {
	SERVICES="exit"
	export SERVICES

	run tailscale_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"LAN_CIDR is required"* ]]
}

@test "tailscale::preflight requires FRIGATE_TARGET for frigate" {
	SERVICES="frigate"
	export SERVICES

	run tailscale_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"FRIGATE_TARGET is required"* ]]
}

@test "tailscale::bring_up_tailscale adds exit args from services" {
	SERVICES="exit"
	LAN_CIDR="203.0.113.0/24"
	export SERVICES LAN_CIDR

	bring_up_tailscale
	grep -Fq -- '--advertise-exit-node' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '--advertise-routes=203.0.113.0/24' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '--advertise-tags=tag:exit' "${FAKE_ROOT}/pct.log"
}

@test "tailscale::bring_up_tailscale skips exit args without service" {
	SERVICES=""
	TS_EXTRA_ARGS="--hostname=custom"
	export SERVICES TS_EXTRA_ARGS

	bring_up_tailscale
	! grep -Fq -- '--advertise-exit-node' "${FAKE_ROOT}/pct.log"
	grep -Fq -- '--hostname=custom' "${FAKE_ROOT}/pct.log"
}

@test "tailscale::configure_frigate_serve is a no-op without service" {
	SERVICES="exit"
	export SERVICES

	configure_frigate_serve
	[[ ! -f "${FAKE_ROOT}/pct.log" ]]
}

@test "tailscale::configure_frigate_serve resets and serves target" {
	SERVICES="frigate"
	FRIGATE_TARGET="203.0.113.50:8971"
	export SERVICES FRIGATE_TARGET

	configure_frigate_serve
	grep -Fq -- 'tailscale serve reset' "${FAKE_ROOT}/pct.log"
	grep -Fq -- 'tailscale serve --bg https+insecure://203.0.113.50:8971' \
		"${FAKE_ROOT}/pct.log"
}
