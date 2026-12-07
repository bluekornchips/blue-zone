#!/usr/bin/env bash
#
# Mullvad LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Hook set: mullvad_resource_defaults, mullvad_parse_config,
# mullvad_provision_env, mullvad_set_mount_target, mullvad_prepare_state,
# mullvad_preflight, mullvad_attach_devices, mullvad_bootstrap, mullvad_health.
# scripts/guests/lxc.sh loads the Tailscale dependency before this module.
#

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -eo pipefail
	umask 077
fi

MULLVAD_WG_CONFIG_BASE64="${MULLVAD_WG_CONFIG_BASE64:-}"
MULLVAD_WG_INTERFACE="${MULLVAD_WG_INTERFACE:-${DEFAULT_MULLVAD_WG_INTERFACE}}"
MULLVAD_WG_CONFIG="${MULLVAD_WG_CONFIG:-${DEFAULT_MULLVAD_WG_CONFIG}}"

# Require a named environment variable to contain a value.
#
# Arguments:
# - $1, variable name
#
# Returns:
# - 0 when the variable has a value
# - 1 when the name or value is empty
_mullvad_require_value() {
	local name="${1:-}"

	if [[ -z "${name}" || -z "${!name:-}" ]]; then
		echo "_mullvad_require_value:: ${name:-variable name} is required" >&2
		return 1
	fi

	return 0
}

# Require a named environment variable to be a positive integer.
#
# Arguments:
# - $1, variable name
#
# Returns:
# - 0 when the variable is a positive integer
# - 1 when the name or value is invalid
_mullvad_require_positive_integer() {
	local name="${1:-}"

	_mullvad_require_value "${name}" || return 1
	if [[ ! "${!name}" =~ ^[1-9][0-9]*$ ]]; then
		echo "_mullvad_require_positive_integer:: ${name} must be a positive integer" >&2
		return 1
	fi

	return 0
}

# Set workstation parse defaults for memory, cores, and rootfs.
#
# Reads environment:
# - DEFAULT_MULLVAD_MEMORY_MB, DEFAULT_MULLVAD_CORES
# - DEFAULT_MULLVAD_ROOTFS_GB
#
# Side Effects:
# - Sets the LXC resource default variables
#
# Returns:
# - 0 on success
# - 1 when a Mullvad default is empty
mullvad_resource_defaults() {
	_mullvad_require_positive_integer DEFAULT_MULLVAD_MEMORY_MB || return 1
	_mullvad_require_positive_integer DEFAULT_MULLVAD_CORES || return 1
	_mullvad_require_positive_integer DEFAULT_MULLVAD_ROOTFS_GB || return 1
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_MULLVAD_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_MULLVAD_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_MULLVAD_ROOTFS_GB}"

	return 0
}

# Make the dedicated profile advertise an exit node and its LAN route.
#
# Arguments:
# - $1, path to config.json
#
# Reads environment:
# - GUEST_CONFIG_STATIC_IP
#
# Side Effects:
# - Sets GUEST_CONFIG_SERVICES and GUEST_CONFIG_LAN_CIDR
#
# Returns:
# - 0 on success
# - 1 when config.json or the static IP is invalid
mullvad_parse_config() {
	local config="${1:-}"

	if [[ -z "${config}" || ! -f "${config}" ]]; then
		echo "mullvad_parse_config:: config.json is required" >&2
		return 1
	fi
	_mullvad_require_value GUEST_CONFIG_STATIC_IP || return 1
	GUEST_CONFIG_SERVICES="exit"
	GUEST_CONFIG_LAN_CIDR="$(ipv4_network_cidr "${GUEST_CONFIG_STATIC_IP}")" || return 1

	return 0
}

# Append Tailscale values and the encoded Mullvad config for remote provision.
#
# Reads environment:
# - GUEST_VMID
#
# Side Effects:
# - Appends values to GUEST_PROVISION_ENV
# - Sets MULLVAD_WG_CONFIG_BASE64
#
# Returns:
# - 0 on success
# - 1 when required input or the Mullvad config is missing
mullvad_provision_env() {
	local guest_config

	_mullvad_require_value GUEST_VMID || return 1
	tailscale_provision_env || return 1
	guest_config="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")/mullvad/mullvad.conf"
	if [[ ! -f "${guest_config}" ]]; then
		echo "mullvad_provision_env:: missing ${guest_config}" >&2
		return 1
	fi
	MULLVAD_WG_CONFIG_BASE64="$(base64_encode_file "${guest_config}")" || return 1
	GUEST_PROVISION_ENV+=("MULLVAD_WG_CONFIG_BASE64=${MULLVAD_WG_CONFIG_BASE64}")

	return 0
}

# Set the persistent state mount used by Tailscale.
#
# Side Effects:
# - Sets MOUNT_TARGET
#
# Returns:
# - 0 on success
# - 1 when the Tailscale hook fails
mullvad_set_mount_target() {
	tailscale_set_mount_target || return 1

	return 0
}

# Prepare the persistent state directory for an unprivileged CT.
#
# Reads environment:
# - LXC_STATE_PATH
#
# Side Effects:
# - Changes ownership and mode on LXC_STATE_PATH
#
# Returns:
# - 0 on success
# - 1 when required input is missing or preparation fails
mullvad_prepare_state() {
	_mullvad_require_value LXC_STATE_PATH || return 1
	tailscale_prepare_state || return 1

	return 0
}

# Validate the host, Tailscale inputs, and encoded Mullvad config.
#
# Reads environment:
# - MULLVAD_WG_CONFIG_BASE64 and Tailscale profile inputs
#
# Returns:
# - 0 when provision may continue
# - 1 when required input is invalid
mullvad_preflight() {
	tailscale_preflight || return 1
	if [[ -z "${MULLVAD_WG_CONFIG_BASE64}" ]]; then
		echo "mullvad_preflight:: Mullvad WireGuard config is required" >&2
		return 1
	fi
	if ! command -v base64 >/dev/null 2>&1; then
		echo "mullvad_preflight:: base64 is required" >&2
		return 1
	fi
	if ! printf '%s' "${MULLVAD_WG_CONFIG_BASE64}" | base64 -d >/dev/null 2>&1; then
		echo "mullvad_preflight:: Mullvad WireGuard config is invalid base64" >&2
		return 1
	fi
	if [[ ! "${MULLVAD_WG_INTERFACE}" =~ ^[a-zA-Z0-9_=+.-]{1,15}$ ]]; then
		echo "mullvad_preflight:: invalid MULLVAD_WG_INTERFACE" >&2
		return 1
	fi
	if [[ "${MULLVAD_WG_CONFIG}" != /* ]]; then
		echo "mullvad_preflight:: MULLVAD_WG_CONFIG must be absolute" >&2
		return 1
	fi

	return 0
}

# Attach the TUN device required by both VPNs.
#
# Reads environment:
# - VMID
#
# Side Effects:
# - Updates the CT device configuration
#
# Returns:
# - 0 on success
# - 1 when VMID is missing or the Tailscale hook fails
mullvad_attach_devices() {
	_mullvad_require_value VMID || return 1
	tailscale_attach_devices || return 1

	return 0
}

# Install the supplied WireGuard config verbatim inside the guest.
#
# Reads environment:
# - MULLVAD_WG_CONFIG_BASE64, MULLVAD_WG_INTERFACE, MULLVAD_WG_CONFIG
#
# Side Effects:
# - Installs packages
# - Overwrites MULLVAD_WG_CONFIG
# - Enables the WireGuard service
#
# Returns:
# - 0 on success
# - 1 when validation, installation, or service startup fails
install_mullvad_guest() {
	local required_command

	_mullvad_require_value MULLVAD_WG_CONFIG_BASE64 || return 1
	_mullvad_require_value MULLVAD_WG_INTERFACE || return 1
	_mullvad_require_value MULLVAD_WG_CONFIG || return 1
	if [[ ! "${MULLVAD_WG_INTERFACE}" =~ ^[a-zA-Z0-9_=+.-]{1,15}$ ]]; then
		echo "install_mullvad_guest:: invalid MULLVAD_WG_INTERFACE" >&2
		return 1
	fi
	if [[ "${MULLVAD_WG_CONFIG}" != /* ]]; then
		echo "install_mullvad_guest:: MULLVAD_WG_CONFIG must be absolute" >&2
		return 1
	fi
	for required_command in apt-get base64 chmod mkdir systemctl; do
		if ! command -v "${required_command}" >/dev/null 2>&1; then
			echo "install_mullvad_guest:: missing ${required_command}" >&2
			return 1
		fi
	done

	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq || return 1
	apt-get install -y -qq wireguard-tools resolvconf || return 1
	mkdir -p "${MULLVAD_WG_CONFIG%/*}" || return 1
	printf '%s' "${MULLVAD_WG_CONFIG_BASE64}" |
		base64 -d >"${MULLVAD_WG_CONFIG}" || return 1
	chmod 0600 "${MULLVAD_WG_CONFIG}" || return 1
	systemctl enable --now "wg-quick@${MULLVAD_WG_INTERFACE}.service" || return 1

	return 0
}

# Run the Mullvad installer inside the CT.
#
# Reads environment:
# - VMID, MULLVAD_WG_CONFIG_BASE64
# - MULLVAD_WG_INTERFACE, MULLVAD_WG_CONFIG
#
# Side Effects:
# - Executes install_mullvad_guest inside VMID
#
# Returns:
# - 0 on success
# - 1 when required input is missing or guest installation fails
configure_mullvad() {
	_mullvad_require_value VMID || return 1
	_mullvad_require_value MULLVAD_WG_CONFIG_BASE64 || return 1
	_mullvad_require_value MULLVAD_WG_INTERFACE || return 1
	_mullvad_require_value MULLVAD_WG_CONFIG || return 1
	pct exec "${VMID}" -- env \
		MULLVAD_WG_CONFIG_BASE64="${MULLVAD_WG_CONFIG_BASE64}" \
		MULLVAD_WG_INTERFACE="${MULLVAD_WG_INTERFACE}" \
		MULLVAD_WG_CONFIG="${MULLVAD_WG_CONFIG}" \
		bash -c "$(declare -f _mullvad_require_value install_mullvad_guest); install_mullvad_guest" ||
		return 1

	return 0
}

# Install Tailscale, connect Mullvad, then advertise the exit node.
#
# Reads environment:
# - Tailscale and Mullvad profile inputs
#
# Side Effects:
# - Installs and starts both VPNs inside the CT
#
# Returns:
# - 0 on success
# - 1 when any bootstrap step fails
mullvad_bootstrap() {
	install_tailscale_apt || return 1
	configure_mullvad || return 1
	bring_up_tailscale || return 1

	return 0
}

# Check Tailscale, the WireGuard service, and its latest handshake.
#
# Reads environment:
# - VMID, MULLVAD_WG_INTERFACE
#
# Returns:
# - 0 when both VPNs are healthy
# - 1 when required input is missing or a health probe fails
mullvad_health() {
	_mullvad_require_value VMID || return 1
	_mullvad_require_value MULLVAD_WG_INTERFACE || return 1
	tailscale_health || return 1
	pct exec "${VMID}" -- systemctl is-active --quiet \
		"wg-quick@${MULLVAD_WG_INTERFACE}.service" || return 1
	grep -Eq '[[:space:]][1-9][0-9]*$' < <(
		pct exec "${VMID}" -- wg show "${MULLVAD_WG_INTERFACE}" latest-handshakes
	) || return 1

	return 0
}
