#!/usr/bin/env bash
#
# Advertise this host as a Tailscale exit node and LAN subnet router.
# Tailscale must already be up. Run as root.
#
# Usage:
#   LAN_CIDR=192.168.6.0/24 ./scripts/remote/tailscale-exit-node.sh
#

SYSCTL_DROP_IN="${SYSCTL_DROP_IN:-/etc/sysctl.d/99-blue-zone-tailscale-exit.conf}"

enable_ip_forwarding() {
	mkdir -p "$(dirname "${SYSCTL_DROP_IN}")" || return 1
	cat >"${SYSCTL_DROP_IN}" <<EOF
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
	sysctl --system >/dev/null || return 1

	return 0
}

advertise_exit_node() {
	tailscale set \
		--advertise-exit-node \
		--advertise-routes="${LAN_CIDR}" \
		--advertise-tags=tag:exit || return 1

	return 0
}

main() {
	local uid="${EFFECTIVE_UID:-${EUID}}"

	if [[ "${uid}" -ne 0 ]]; then
		echo "main:: must run as root" >&2
		return 1
	fi
	if [[ -z "${LAN_CIDR:-}" ]]; then
		echo "main:: set LAN_CIDR, for example 192.168.6.0/24" >&2
		return 1
	fi
	if ! command -v tailscale >/dev/null 2>&1; then
		echo "main:: tailscale not found" >&2
		return 1
	fi
	enable_ip_forwarding || return 1
	advertise_exit_node || return 1
	echo "main:: done; approve exit node and routes in the admin console"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
