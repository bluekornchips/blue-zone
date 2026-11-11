#!/usr/bin/env bash
#
# Advertise this host as a Tailscale exit node and LAN subnet router.
# Tailscale must already be up. Run as root.
#
# Usage:
#   LAN_CIDR=192.168.6.0/24 ./scripts/remote/tailscale-exit-node.sh
#

SYSCTL_DROP_IN="${SYSCTL_DROP_IN:-/etc/sysctl.d/99-blue-zone-tailscale-exit.conf}"

# Persist IPv4 and IPv6 forwarding in SYSCTL_DROP_IN, then load all sysctl files.
#
# Side Effects:
# - Writes SYSCTL_DROP_IN
# - Runs sysctl --system
#
# Returns:
# - 0 when forwarding is applied
# - 1 on failure
enable_ip_forwarding() {
	mkdir -p "$(dirname "${SYSCTL_DROP_IN}")" || return 1
	local sysctl_temp
	sysctl_temp="$(mktemp "${SYSCTL_DROP_IN}.XXXXXX")" || return 1
	if ! cat >"${sysctl_temp}" <<EOF
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
	then
		rm -f "${sysctl_temp}"
		return 1
	fi

	mv -f "${sysctl_temp}" "${SYSCTL_DROP_IN}" || {
		rm -f "${sysctl_temp}"
		return 1
	}

	sysctl --system >/dev/null || return 1

	return 0
}

# Advertises this host as an exit node and the LAN route with the exit tag.
#
# Side Effects:
# - Runs tailscale set with the exit node, route, and tag flags
#
# Returns:
# - 0 when tailscale set succeeds
# - 1 otherwise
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
