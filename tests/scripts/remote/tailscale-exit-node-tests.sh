#!/usr/bin/env bats
#
# Tests for scripts/remote/tailscale-exit-node.sh
#

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	EXIT_SCRIPT="${REPO_ROOT}/scripts/remote/tailscale-exit-node.sh"
	_setup_fake_root
	SYSCTL_DROP_IN="${FAKE_ROOT}/etc/sysctl.d/99-blue-zone-tailscale-exit.conf"
	EFFECTIVE_UID=0
	LAN_CIDR="192.168.6.0/24"
	export SYSCTL_DROP_IN EFFECTIVE_UID LAN_CIDR
	_write_fake_bin sysctl <<'INNER'
exit 0
INNER
	_write_fake_bin tailscale <<'INNER'
exit "${TAILSCALE_STATUS:-0}"
INNER

	return 0
}

_source_exit_node() {
	# shellcheck disable=SC1090
	source "${EXIT_SCRIPT}"

	return 0
}

@test "tailscale-exit-node:: main requires LAN_CIDR" {
	_source_exit_node
	unset LAN_CIDR

	local status=0
	local output
	output="$(main 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"set LAN_CIDR"* ]]
}

@test "tailscale-exit-node:: main requires root" {
	_source_exit_node
	EFFECTIVE_UID=1000
	export EFFECTIVE_UID

	local status=0
	local output
	output="$(main 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must run as root"* ]]
}

@test "tailscale-exit-node:: main writes forwarding and advertises" {
	_source_exit_node

	main
	[[ -f "${SYSCTL_DROP_IN}" ]]
	grep -Fq 'net.ipv4.ip_forward=1' "${SYSCTL_DROP_IN}"
	_assert_fake_call "sysctl <--system>"
	_assert_fake_call "tailscale <set> <--advertise-exit-node> <--advertise-routes=192.168.6.0/24> <--advertise-tags=tag:exit>"
}
