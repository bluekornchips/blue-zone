#!/usr/bin/env bash
#
# Input validation helpers.
#

VMID_MIN=100
VMID_MAX=999999999

is_decimal_integer() {
	local value="$1"

	[[ "${value}" =~ ^(0|[1-9][0-9]*)$ ]]

	return $?
}

validate_vmid() {
	local vmid="$1"

	if [[ ! "${vmid}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_vmid:: invalid VMID '${vmid}'" >&2
		return 1
	fi
	if [[ "${#vmid}" -gt "${#VMID_MAX}" ]]; then
		echo "validate_vmid:: VMID ${vmid} out of range ${VMID_MIN}-${VMID_MAX}" >&2
		return 1
	fi
	local decimal=$((10#${vmid}))
	if ((decimal < VMID_MIN || decimal > VMID_MAX)); then
		echo "validate_vmid:: VMID ${vmid} out of range ${VMID_MIN}-${VMID_MAX}" >&2
		return 1
	fi

	return 0
}

validate_ssh_alias() {
	local alias="$1"

	if [[ ! "${alias}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,252}$ ]]; then
		echo "validate_ssh_alias:: invalid SSH alias '${alias}'" >&2
		return 1
	fi

	return 0
}

validate_provisioner_type() {
	local type="$1"

	if [[ ! "${type}" =~ ^[a-z][a-z0-9_-]*$ ]]; then
		echo "validate_provisioner_type:: invalid type '${type}'" >&2
		return 1
	fi

	return 0
}

validate_storage_name() {
	local storage="$1"

	if [[ ! "${storage}" =~ ^[A-Za-z][A-Za-z0-9._-]{0,63}$ ]]; then
		echo "validate_storage_name:: invalid storage name '${storage}'" >&2
		return 1
	fi

	return 0
}

validate_ipv4() {
	local ip="$1"

	if [[ ! "${ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
		echo "validate_ipv4:: invalid address '${ip}'" >&2
		return 1
	fi

	local first
	local second
	local third
	local fourth
	IFS=. read -r first second third fourth <<<"${ip}"
	local octet
	for octet in "${first}" "${second}" "${third}" "${fourth}"; do
		if ! is_decimal_integer "${octet}"; then
			echo "validate_ipv4:: invalid address '${ip}'" >&2
			return 1
		fi
		local decimal=$((10#${octet}))
		if ((decimal > 255)); then
			echo "validate_ipv4:: invalid address '${ip}'" >&2
			return 1
		fi
	done

	return 0
}

validate_cidr() {
	local cidr="$1"
	local ip="${cidr%%/*}"
	local prefix="${cidr##*/}"

	if [[ "${ip}" == "${cidr}" || -z "${prefix}" || "${ip}" == *"/"* ]]; then
		echo "validate_cidr:: expected CIDR, got '${cidr}'" >&2
		return 1
	fi
	validate_ipv4 "${ip}" || return 1
	if ! is_decimal_integer "${prefix}"; then
		echo "validate_cidr:: invalid prefix in '${cidr}'" >&2
		return 1
	fi
	if [[ "${#prefix}" -gt 2 ]]; then
		echo "validate_cidr:: invalid prefix in '${cidr}'" >&2
		return 1
	fi
	local decimal=$((10#${prefix}))
	if ((decimal > 32)); then
		echo "validate_cidr:: invalid prefix in '${cidr}'" >&2
		return 1
	fi

	return 0
}

validate_positive_int() {
	local label="$1"
	local value="$2"
	local min="$3"
	local max="$4"

	if ! is_decimal_integer "${value}"; then
		echo "validate_positive_int:: ${label} must be a base-10 integer without leading zeros" >&2
		return 1
	fi
	if [[ "${#value}" -gt "${#max}" ]]; then
		echo "validate_positive_int:: ${label} ${value} out of range ${min}-${max}" >&2
		return 1
	fi
	local decimal=$((10#${value}))
	if ((decimal < min || decimal > max)); then
		echo "validate_positive_int:: ${label} ${value} out of range ${min}-${max}" >&2
		return 1
	fi

	return 0
}

validate_absolute_path() {
	local label="$1"
	local path="$2"

	if [[ -z "${path}" || "${path}" != /* ]]; then
		echo "validate_absolute_path:: ${label} must be an absolute path" >&2
		return 1
	fi
	if [[ "${path}" =~ [[:cntrl:]] ]]; then
		echo "validate_absolute_path:: ${label} contains a control character" >&2
		return 1
	fi
	if [[ "/${path#/}/" == *"/../"* ]]; then
		echo "validate_absolute_path:: ${label} contains a parent path component" >&2
		return 1
	fi

	return 0
}

validate_data_disk_path() {
	local path="$1"

	if [[ -z "${path}" ]]; then
		return 0
	fi
	validate_absolute_path "data_disk" "${path}" || return 1
	if [[ "${path}" == *","* ]]; then
		echo "validate_data_disk_path:: data_disk must not contain a comma" >&2
		return 1
	fi
	if [[ ! "${path}" =~ ^/dev/[A-Za-z0-9._/+:-]+$ ]]; then
		echo "validate_data_disk_path:: data_disk must name a device under /dev" >&2
		return 1
	fi

	return 0
}

validate_backup_path() {
	local label="$1"
	local path="$2"

	validate_absolute_path "${label}" "${path}" || return 1
	if [[ ! "${path}" =~ ^/[A-Za-z0-9._/+@=-]+$ ]]; then
		echo "validate_backup_path:: ${label} contains unsafe characters" >&2
		return 1
	fi

	return 0
}

validate_bridge_name() {
	local bridge="$1"

	if [[ ! "${bridge}" =~ ^[A-Za-z][A-Za-z0-9._-]{0,15}$ ]]; then
		echo "validate_bridge_name:: invalid bridge '${bridge}'" >&2
		return 1
	fi

	return 0
}

validate_lxc_profile() {
	local profile="$1"

	case "${profile}" in
	lmstudio | tailscale)
		return 0
		;;
	*)
		echo "validate_lxc_profile:: unsupported profile '${profile}'" >&2
		return 1
		;;
	esac
}

# Persistent LXC bind path must live under the guest-scoped state root.
validate_lxc_state_path() {
	local vmid="$1"
	local path="$2"
	local root="${DEFAULT_LXC_STATE_ROOT:-/var/lib/blue-zone/guests}"
	local prefix="${root}/${vmid}"

	validate_absolute_path "lxc state path" "${path}" || return 1
	case "${path}/" in
	"${prefix}/"*)
		;;
	*)
		echo "validate_lxc_state_path:: path must be under ${prefix}" >&2
		return 1
		;;
	esac
	if [[ "${path}" == *".."* ]]; then
		echo "validate_lxc_state_path:: parent path segments are not allowed" >&2
		return 1
	fi

	return 0
}

validate_ostemplate() {
	local template="$1"

	if [[ ! "${template}" =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]{0,255}$ ]]; then
		echo "validate_ostemplate:: invalid ostemplate '${template}'" >&2
		return 1
	fi
	if [[ "${template}" == *".."* ]]; then
		echo "validate_ostemplate:: parent path segments are not allowed" >&2
		return 1
	fi

	return 0
}

validate_startup_order() {
	local startup="$1"

	if [[ -z "${startup}" ]]; then
		return 0
	fi
	if [[ ! "${startup}" =~ ^order=[1-9][0-9]{0,2}(,up=[0-9]+)?(,down=[0-9]+)?$ ]]; then
		echo "validate_startup_order:: invalid startup '${startup}'" >&2
		return 1
	fi

	return 0
}

# Return 0 when a comma-separated list contains an exact entry.
#
# Inputs:
# - $1: comma-separated list such as exit,frigate
# - $2: entry to look for
csv_contains() {
	local list="$1"
	local want="$2"

	[[ ",${list}," == *",${want},"* ]]

	return $?
}

# Validate a comma-separated Tailscale services list for the LXC profile.
#
# Inputs:
# - $1: comma-separated services such as exit,frigate
#
# Returns:
# - 0 when every entry is exit or frigate with no duplicates and at least one entry
# - 1 when empty, unknown, or duplicated
validate_tailscale_services() {
	local services="$1"

	if [[ ! "${services}" =~ ^(exit|frigate)(,(exit|frigate))*$ ]]; then
		echo "validate_tailscale_services:: unsupported service in '${services}'" >&2
		return 1
	fi

	local entries
	IFS=, read -ra entries <<<"${services}"
	local seen=""
	local entry
	for entry in "${entries[@]}"; do
		if csv_contains "${seen}" "${entry}"; then
			echo "validate_tailscale_services:: duplicate service '${entry}'" >&2
			return 1
		fi
		seen="${seen:+${seen},}${entry}"
	done

	return 0
}

# Convert a host IPv4 CIDR to its network CIDR.
#
# Inputs:
# - $1: host CIDR such as 203.0.113.51/24
#
# Outputs:
# - network CIDR such as 203.0.113.0/24 on stdout
#
# Returns:
# - 0 on success
# - 1 when the CIDR is invalid
ipv4_network_cidr() {
	local cidr="$1"

	validate_cidr "${cidr}" || return 1

	local ip="${cidr%%/*}"
	local prefix="${cidr##*/}"
	local o1 o2 o3 o4
	IFS=. read -r o1 o2 o3 o4 <<<"${ip}"

	# Pack the four octets into one integer, zero out the host bits below the
	# prefix, then unpack back into octets for printing.
	local ip_int=$(((10#${o1} << 24) + (10#${o2} << 16) + (10#${o3} << 8) + 10#${o4}))
	local mask=0
	((prefix > 0)) && mask=$((0xFFFFFFFF << (32 - 10#${prefix})))
	local net=$((ip_int & mask))

	printf '%d.%d.%d.%d/%d' \
		$(((net >> 24) & 255)) $(((net >> 16) & 255)) \
		$(((net >> 8) & 255)) $((net & 255)) "$((10#${prefix}))"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "validate.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
