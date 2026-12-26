#!/usr/bin/env bash
#
# Tailscale LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Hook set: tailscale_resource_defaults, tailscale_parse_config,
# tailscale_set_mount_target, tailscale_prepare_state, tailscale_provision_env,
# tailscale_preflight, tailscale_attach_devices, tailscale_bootstrap,
# tailscale_health.
#

TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_EXTRA_ARGS="${TS_EXTRA_ARGS:-}"
SERVICES="${SERVICES:-}"
LAN_CIDR="${LAN_CIDR:-}"
FRIGATE_TARGET="${FRIGATE_TARGET:-}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-${DEFAULT_OS_RELEASE_FILE}}"

# Set workstation parse defaults for memory, cores, and rootfs.
#
# Side Effects:
# - Sets GUEST_CONFIG_MEMORY_DEFAULT, GUEST_CONFIG_CORES_DEFAULT, and GUEST_CONFIG_LXC_ROOTFS_GB
#
# Returns:
# - 0 always
tailscale_resource_defaults() {
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_TAILSCALE_LXC_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_TAILSCALE_LXC_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_TAILSCALE_LXC_ROOTFS_GB}"

	return 0
}

# Parse the tailscale profile's services object into GUEST_CONFIG_SERVICES,
# GUEST_CONFIG_LAN_CIDR, and GUEST_CONFIG_FRIGATE_VMID.
#
# services is an object, not an array: `exit` is a boolean gate defaulting to
# false. `frigate` names its target as an integer VMID.
#
# Inputs:
# - $1: path to config.json
#
# Reads environment:
# - GUEST_CONFIG_STATIC_IP
#
# Side Effects:
# - Sets GUEST_CONFIG_SERVICES, GUEST_CONFIG_LAN_CIDR, GUEST_CONFIG_FRIGATE_VMID
#
# Returns:
# - 0 when services is well-formed
# - 1 when services has the wrong shape, an unsupported key, or a bad value
tailscale_parse_config() {
	local config="$1"
	local services_type
	services_type="$(jq -er '(.services // {}) | type' "${config}")" || return 1
	if [[ "${services_type}" != "object" ]]; then
		echo "load_guest_config:: services must be an object" >&2
		return 1
	fi

	local unknown_keys
	unknown_keys="$(jq -er \
		'(.services // {}) | (keys - ["exit", "frigate"]) | join(",")' \
		"${config}")" || return 1
	if [[ -n "${unknown_keys}" ]]; then
		echo "load_guest_config:: unsupported service key '${unknown_keys}'" >&2
		return 1
	fi

	local exit_enabled
	exit_enabled="$(jq -er '
		(.services.exit // false)
		| if type == "boolean" then tostring
		  else error("services.exit must be true or false")
		  end
	' "${config}")" || return 1

	local frigate_present
	frigate_present="$(jq -er '(.services // {}) | has("frigate") | tostring' "${config}")" || return 1

	local entries=()
	if [[ "${exit_enabled}" == "true" ]]; then
		entries+=("exit")
		GUEST_CONFIG_LAN_CIDR="$(ipv4_network_cidr "${GUEST_CONFIG_STATIC_IP}")" || return 1
	fi
	if [[ "${frigate_present}" == "true" ]]; then
		GUEST_CONFIG_FRIGATE_VMID="$(jq -er '
			.services.frigate
			| if type == "number" and floor == . then (floor | tostring)
			  else error("services.frigate must be an integer VMID")
			  end
		' "${config}")" || return 1
		validate_vmid "${GUEST_CONFIG_FRIGATE_VMID}" || return 1
		entries+=("frigate:${GUEST_CONFIG_FRIGATE_VMID}")
	fi
	GUEST_CONFIG_SERVICES="$(
		IFS=,
		echo "${entries[*]:-}"
	)"

	return 0
}

# Return 0 when the comma-separated services list contains the named service.
# Matches a bare name or a name with a colon suffix, such as frigate:100.
# Stays local to this module because the remote provision bundle ships without
# scripts/lib/validate.sh.
#
# Inputs:
# - $1: comma-separated services string
# - $2: service name to match
#
# Returns:
# - 0 when the service is present
# - 1 otherwise
_tailscale_has_service() {
	local services="$1"
	local want="$2"
	local entries=()

	IFS=, read -ra entries <<<"${services}"
	local entry
	for entry in "${entries[@]}"; do
		if [[ "${entry}" == "${want}" || "${entry}" == "${want}:"* ]]; then
			return 0
		fi
	done

	return 1
}

# Sets the guest mount target for the Tailscale state directory.
#
# Side Effects:
# - Sets MOUNT_TARGET
#
# Returns:
# - 0 always
tailscale_set_mount_target() {
	MOUNT_TARGET="/var/lib/tailscale"

	return 0
}

# Sets the owner and mode of the Tailscale state path for the unprivileged CT.
#
# Side Effects:
# - Changes the owner and mode of LXC_STATE_PATH
#
# Returns:
# - 0 when both changes succeed
# - 1 otherwise
tailscale_prepare_state() {
	chown --no-dereference 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0750 "${LXC_STATE_PATH}" || return 1

	return 0
}

# Append tailscale KEY=VAL entries on the workstation: TS_AUTHKEY goes to
# GUEST_PROVISION_SECRETS, the rest to GUEST_PROVISION_ENV.
#
# When services includes frigate:VMID, Serve targets that guest's LAN IP from
# hosts/<PVE_HOST>/guests/<VMID>/config.json on the same host and default
# Frigate port.
#
# Reads environment:
# - SERVICES, FRIGATE_VMID, TS_AUTHKEY, TS_EXTRA_ARGS, LAN_CIDR
#
# Side Effects:
# - Appends to GUEST_PROVISION_SECRETS and GUEST_PROVISION_ENV
#
# Returns:
# - 0 on success
# - 1 when the Frigate guest LAN IP cannot be resolved
tailscale_provision_env() {
	local frigate_target=""

	if _tailscale_has_service "${SERVICES}" "frigate"; then
		local frigate_ip
		frigate_ip="$(guest_lan_ip "${PVE_HOST}" "${FRIGATE_VMID}")" || return 1
		frigate_target="${frigate_ip}:${DEFAULT_FRIGATE_PORT}"
	fi

	GUEST_PROVISION_SECRETS+=("TS_AUTHKEY=${TS_AUTHKEY:-}")
	GUEST_PROVISION_ENV+=(
		"TS_EXTRA_ARGS=${TS_EXTRA_ARGS:-}"
		"SERVICES=${SERVICES:-}"
		"LAN_CIDR=${LAN_CIDR:-}"
		"FRIGATE_TARGET=${frigate_target}"
	)

	return 0
}

# Checks the host TUN device and the Tailscale settings required by the selected services.
#
# Returns:
# - 0 when every required setting is present
# - 1 otherwise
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

# Maps the TUN device into the CT.
#
# Side Effects:
# - Sets the dev0 entry of the CT with pct set
#
# Returns:
# - 0 when the device is mapped
# - 1 when pct set fails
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
	local list_temp
	list_temp="$(mktemp "${APT_SOURCES_DIR}/tailscale.list.XXXXXX")" || return 1
	# printf avoids heredoc breakage when this function is sent through declare -f.
	if ! printf 'deb [signed-by=%s/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian %s main\n' \
		"${APT_KEYRINGS_DIR}" "${VERSION_CODENAME}" >"${list_temp}"; then
		rm -f "${list_temp}"
		return 1
	fi

	mv -f "${list_temp}" "${APT_SOURCES_DIR}/tailscale.list" || {
		rm -f "${list_temp}"
		return 1
	}

	apt-get update -qq || return 1
	apt-get install -y -qq tailscale || return 1
	mkdir -p /var/lib/tailscale /etc/sysctl.d || return 1
	local sysctl_temp
	sysctl_temp="$(mktemp /etc/sysctl.d/99-blue-zone-tailscale.conf.XXXXXX)" || return 1
	if ! printf '%s\n' \
		'net.ipv4.ip_forward=1' \
		'net.ipv6.conf.all.forwarding=1' \
		>"${sysctl_temp}"; then
		rm -f "${sysctl_temp}"
		return 1
	fi

	mv -f "${sysctl_temp}" /etc/sysctl.d/99-blue-zone-tailscale.conf || {
		rm -f "${sysctl_temp}"
		return 1
	}

	# Load only this drop-in; avoid sysctl --system which reloads every file.
	sysctl -p /etc/sysctl.d/99-blue-zone-tailscale.conf >/dev/null || return 1
	systemctl enable --now tailscaled || return 1

	return 0
}

# Installs Tailscale inside the CT from the Tailscale apt repository.
#
# Side Effects:
# - Writes the apt keyring, apt source list, and IP forwarding sysctl drop-in inside the CT
# - Installs the tailscale package and enables tailscaled inside the CT
#
# Returns:
# - Status of the pct exec call
install_tailscale_apt() {
	pct exec "${VMID}" -- env \
		APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${APT_SOURCES_DIR}" \
		OS_RELEASE_FILE="${OS_RELEASE_FILE}" \
		bash -c "$(declare -f install_tailscale_apt_guest); install_tailscale_apt_guest"

	return $?
}

# Bring Tailscale up with the auth key from a 0600 file, plus exit-node args
# and TS_EXTRA_ARGS. The key reaches the CT through pct push, never argv.
#
# Side Effects:
# - Writes the key to a local 0600 temp file and removes it before returning
# - Pushes the key to a 0600 file in the CT, which the CT shell removes on exit
#
# Reads environment:
# - VMID, TS_AUTHKEY
# - SERVICES, LAN_CIDR
# - TS_EXTRA_ARGS as a single string that is word-split into a safe argv array
#   on the remote side via bash -c and quoted expansion of each element
#
# Returns:
# - 0 when tailscale up and status succeed
# - 1 on failure
bring_up_tailscale() {
	local quoted_extras=""
	local extras="${TS_EXTRA_ARGS:-}"
	local key_path="/run/blue-zone-tailscale-authkey"

	if _tailscale_has_service "${SERVICES}" "exit"; then
		extras="--advertise-exit-node --advertise-routes=${LAN_CIDR} --advertise-tags=tag:exit ${extras}"
	fi

	local extra_args=()
	read -ra extra_args <<<"${extras}"
	local arg
	for arg in "${extra_args[@]}"; do
		printf -v quoted_extras '%s %q' "${quoted_extras}" "${arg}"
	done

	local key_file
	key_file="$(mktemp "${TMPDIR:-/tmp}/blue-zone-ts-authkey.XXXXXX")" || return 1
	printf '%s\n' "${TS_AUTHKEY}" >"${key_file}" || {
		rm -f "${key_file}"
		return 1
	}

	pct push "${VMID}" "${key_file}" "${key_path}" --perms 0600 || {
		rm -f "${key_file}"
		return 1
	}

	rm -f "${key_file}"

	pct exec "${VMID}" -- bash -c "
set -euo pipefail
trap 'rm -f ${key_path}' EXIT
# quoted_extras is produced by printf %q for each operator arg.
tailscale up --auth-key=file:${key_path} --accept-routes=false ${quoted_extras}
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

# Run each Tailscale bootstrap step that has no completion record.
#
# Returns:
# - 0 on success
# - 1 on failure
tailscale_bootstrap() {
	bootstrap_step tailscale_apt install_tailscale_apt || return 1
	bootstrap_step tailscale_up bring_up_tailscale || return 1
	bootstrap_step tailscale_serve configure_frigate_serve || return 1

	return 0
}

# Checks that an existing Tailscale CT has an active tailscaled and a working tailscale status, plus Serve when frigate is enabled.
#
# Returns:
# - 0 when the CT is healthy
# - 1 when the CT needs a rebuild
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
