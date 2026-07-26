#!/usr/bin/env bash
#
# Tailscale LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Hook set: tailscale_set_mount_target, tailscale_preflight,
# tailscale_attach_devices, tailscale_bootstrap.
#

TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_EXTRA_ARGS="${TS_EXTRA_ARGS:-}"
SERVICES="${SERVICES:-}"
LAN_CIDR="${LAN_CIDR:-}"
FRIGATE_TARGET="${FRIGATE_TARGET:-}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-${DEFAULT_OS_RELEASE_FILE}}"

# Return 0 when the comma-separated services list contains the named service.
# Matches a bare name or a name with a colon suffix, such as frigate:100.
# Stays local to this module because the remote provision bundle ships without
# scripts/lib/validate.sh, so csv_contains is not available on the node.
_tailscale_has_service() {
	local services="$1"
	local want="$2"
	local entries
	local entry

	IFS=, read -ra entries <<<"${services}"
	for entry in "${entries[@]}"; do
		if [[ "${entry}" == "${want}" || "${entry}" == "${want}:"* ]]; then
			return 0
		fi
	done

	return 1
}

tailscale_set_mount_target() {
	MOUNT_TARGET="/var/lib/tailscale"

	return 0
}

tailscale_prepare_state() {
	chown --no-dereference 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0750 "${LXC_STATE_PATH}" || return 1

	return 0
}

# Append tailscale-only KEY=VAL entries to GUEST_PROVISION_ENV on the workstation.
#
# When services includes frigate:<vmid>, Serve targets that guest's LAN IP from
# guests/<vmid>/config.json on the default Frigate port.
#
# Reads environment:
# - SERVICES, FRIGATE_VMID, TS_AUTHKEY, TS_EXTRA_ARGS, LAN_CIDR
#
# Side Effects:
# - Appends to GUEST_PROVISION_ENV
#
# Returns:
# - 0 on success
# - 1 when the Frigate guest LAN IP cannot be resolved
tailscale_provision_env() {
	local frigate_target=""

	if _tailscale_has_service "${SERVICES}" "frigate"; then
		local frigate_ip
		frigate_ip="$(guest_lan_ip "${FRIGATE_VMID}")" || return 1
		frigate_target="${frigate_ip}:${DEFAULT_FRIGATE_PORT}"
	fi

	GUEST_PROVISION_ENV+=(
		"TS_AUTHKEY=${TS_AUTHKEY:-}"
		"TS_EXTRA_ARGS=${TS_EXTRA_ARGS:-}"
		"SERVICES=${SERVICES:-}"
		"LAN_CIDR=${LAN_CIDR:-}"
		"FRIGATE_TARGET=${frigate_target}"
	)

	return 0
}

tailscale_preflight() {
	if [[ ! -e "${HOST_DEV_ROOT:-}/dev/net/tun" ]]; then
		echo "tailscale_preflight:: /dev/net/tun is missing on the host" >&2
		return 1
	fi
	if [[ -z "${TS_AUTHKEY}" || "${TS_AUTHKEY}" == "CHANGEME" ]]; then
		echo "tailscale_preflight:: TS_AUTHKEY is required for the tailscale profile" >&2
		return 1
	fi
	if _tailscale_has_service "${SERVICES}" "exit" && [[ -z "${LAN_CIDR}" ]]; then
		echo "tailscale_preflight:: LAN_CIDR is required when services includes exit" >&2
		return 1
	fi
	if _tailscale_has_service "${SERVICES}" "frigate" && [[ -z "${FRIGATE_TARGET}" ]]; then
		echo "tailscale_preflight:: FRIGATE_TARGET is required when services includes frigate" >&2
		return 1
	fi

	return 0
}

tailscale_attach_devices() {
	pct set "${VMID}" --dev0 /dev/net/tun || return 1

	return 0
}

# Install Tailscale from the official apt repository and enable forwarding.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR, OS_RELEASE_FILE
#
# Side Effects:
# - Writes apt keyring and sources list
# - Enables ip forwarding and starts tailscaled
#
# Returns:
# - 0 on success
# - 1 on failure
install_tailscale_apt_guest() {
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq || return 1
	apt-get install -y -qq curl ca-certificates iptables || return 1
	# shellcheck disable=SC1090
	. "${OS_RELEASE_FILE}" || return 1
	if [[ ! "${VERSION_CODENAME:-}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
		echo "install_tailscale_apt_guest:: invalid VERSION_CODENAME" >&2
		return 1
	fi
	install -m 0755 -d "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}" || return 1
	local key_temp
	key_temp="$(mktemp "${APT_KEYRINGS_DIR}/tailscale.asc.XXXXXX")" || return 1
	curl -fsSL "https://pkgs.tailscale.com/stable/debian/${VERSION_CODENAME}.noarmor.gpg" \
		-o "${key_temp}" || return 1
	chmod 0644 "${key_temp}" || return 1
	mv "${key_temp}" "${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg" || return 1
	cat >"${APT_SOURCES_DIR}/tailscale.list" <<SRC
deb [signed-by=${APT_KEYRINGS_DIR}/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian ${VERSION_CODENAME} main
SRC
	apt-get update -qq || return 1
	apt-get install -y -qq tailscale || return 1
	mkdir -p /var/lib/tailscale /etc/sysctl.d || return 1
	cat >/etc/sysctl.d/99-blue-zone-tailscale.conf <<EOF
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
	# Load only this drop-in; avoid sysctl --system which reloads every file.
	sysctl -p /etc/sysctl.d/99-blue-zone-tailscale.conf >/dev/null || return 1
	systemctl enable --now tailscaled || return 1

	return 0
}

install_tailscale_apt() {
	pct exec "${VMID}" -- env \
		APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${APT_SOURCES_DIR}" \
		OS_RELEASE_FILE="${OS_RELEASE_FILE}" \
		bash -c "$(declare -f install_tailscale_apt_guest); install_tailscale_apt_guest"

	return $?
}

# Bring Tailscale up with auth key, optional exit-node args, and TS_EXTRA_ARGS.
#
# Reads environment:
# - TS_AUTHKEY
# - SERVICES, LAN_CIDR
# - TS_EXTRA_ARGS as a single string that is word-split into a safe argv array
#   on the remote side via bash -c and quoted expansion of each element
#
# Returns:
# - 0 when tailscale up and status succeed
# - 1 on failure
bring_up_tailscale() {
	local quoted_extras=""
	local arg
	local extras="${TS_EXTRA_ARGS:-}"

	if _tailscale_has_service "${SERVICES}" "exit"; then
		extras="--advertise-exit-node --advertise-routes=${LAN_CIDR} --advertise-tags=tag:exit ${extras}"
	fi
	# Intentionally word-split operator-supplied args, then requote each with %q.
	# shellcheck disable=SC2086
	for arg in ${extras}; do
		printf -v quoted_extras '%s %q' "${quoted_extras}" "${arg}"
	done

	pct exec "${VMID}" -- env TS_AUTHKEY="${TS_AUTHKEY}" bash -c "
set -euo pipefail
# quoted_extras is produced by printf %q for each operator arg.
tailscale up --auth-key=\"\${TS_AUTHKEY}\" --accept-routes=false ${quoted_extras}
tailscale status >/dev/null
"

	return $?
}

# Publish Frigate through Tailscale Serve inside the CT when configured.
#
# Reads environment:
# - SERVICES, FRIGATE_TARGET, VMID
#
# Returns:
# - 0 when frigate is not a service, or Serve is configured
# - 1 on failure
configure_frigate_serve() {
	if ! _tailscale_has_service "${SERVICES}" "frigate"; then
		return 0
	fi
	pct exec "${VMID}" -- tailscale serve reset || return 1
	pct exec "${VMID}" -- tailscale serve --bg "https+insecure://${FRIGATE_TARGET}" || return 1

	return 0
}

tailscale_bootstrap() {
	install_tailscale_apt || return 1
	bring_up_tailscale || return 1
	configure_frigate_serve || return 1

	return 0
}

tailscale_health() {
	if ! pct exec "${VMID}" -- systemctl is-active --quiet tailscaled; then
		echo "tailscale_health:: existing CT is unhealthy; rebuild it with --force" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- tailscale status >/dev/null; then
		echo "tailscale_health:: existing CT is unhealthy; rebuild it with --force" >&2
		return 1
	fi
	if _tailscale_has_service "${SERVICES}" "frigate"; then
		if ! pct exec "${VMID}" -- tailscale serve status >/dev/null; then
			echo "tailscale_health:: Serve is unhealthy; rebuild it with --force" >&2
			return 1
		fi
	fi

	return 0
}
