#!/usr/bin/env bash
#
# Clone, configure, and wait for the managed Debian guest.
#

# Globals such as VMID and NAME come from the bundled provision entry.
VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
GUEST_EXISTS="${GUEST_EXISTS-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
KVM="${KVM-}"
CPU_TYPE="${CPU_TYPE-}"
PUBKEY_BASE64="${PUBKEY_BASE64-}"
STATIC_IP="${STATIC_IP-}"
GATEWAY="${GATEWAY-}"
DATA_DISK="${DATA_DISK-}"
PCI_DEVICE="${PCI_DEVICE-}"
SNIPPETS_DIR="${SNIPPETS_DIR-}"
SNIPPET_NAME="${SNIPPET_NAME-}"
SNIPPET_STORAGE="${SNIPPET_STORAGE-}"
WAIT_IP_SECONDS="${WAIT_IP_SECONDS-}"
WAIT_IP_SLEEP="${WAIT_IP_SLEEP-}"

# Writes the cloud-init vendor snippet for the guest and records it in the cleanup journal.
#
# Side Effects:
# - Creates SNIPPETS_DIR and writes the vendor snippet
# - Adds a snippet entry to the cleanup journal
#
# Returns:
# - 0 when the snippet is written
# - 1 otherwise
ensure_agent_vendor() {
	mkdir -p "${SNIPPETS_DIR}" || return 1
	journal_record snippet
	render_vendor_snippet >"${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1

	return 0
}

# Starts a managed VM, or clones the template into a new guest.
#
# Outputs:
# - CREATED_GUEST=true on stdout after a clone
#
# Side Effects:
# - Clones the template with qm clone when the guest is absent
#
# Returns:
# - 0 when the guest is running or cloned
# - 1 otherwise
ensure_guest() {
	if [[ "${GUEST_EXISTS}" == "true" ]]; then
		proxmox_ensure_running qm "${VMID}" || return 1
		echo "ensure_guest:: managed configuration matches"
		return 0
	fi

	echo "ensure_guest:: clone managed guest ${VMID}"
	# Journal before clone so a clone that dies midway is rolled back.
	journal_record guest
	qm clone "${TEMPLATE_ID}" "${VMID}" --name "${NAME}" || return 1
	printf 'CREATED_GUEST=true\n'
	qm_apply_base_settings "${VMID}" || return 1
	qm set "${VMID}" --ciuser "${DEFAULT_GUEST_USER}" || return 1
	local sshkeys_file
	sshkeys_file="$(mktemp "${TMPDIR:-/tmp}/blue-zone-sshkeys.XXXXXX")" || return 1
	local pubkey
	pubkey="$(printf '%s' "${PUBKEY_BASE64}" | base64 -d)" || {
		rm -f "${sshkeys_file}"
		return 1
	}
	printf '%s\n' "${pubkey}" >"${sshkeys_file}" || {
		rm -f "${sshkeys_file}"
		return 1
	}
	qm set "${VMID}" --sshkeys "${sshkeys_file}" || {
		rm -f "${sshkeys_file}"
		return 1
	}
	rm -f "${sshkeys_file}"
	if [[ -n "${STATIC_IP}" ]]; then
		qm set "${VMID}" --ipconfig0 "ip=${STATIC_IP},gw=${GATEWAY}" || return 1
	else
		qm set "${VMID}" --ipconfig0 ip=dhcp || return 1
	fi
	ensure_agent_vendor || return 1
	qm set "${VMID}" --cicustom "vendor=${SNIPPET_STORAGE}:snippets/${SNIPPET_NAME}" || return 1
	if [[ -n "${DATA_DISK}" ]]; then
		qm set "${VMID}" --scsi2 "${DATA_DISK},backup=0" || return 1
	fi
	if [[ -n "${PCI_DEVICE}" ]]; then
		qm set "${VMID}" --machine q35 || return 1
		qm set "${VMID}" --hostpci0 "${PCI_DEVICE},pcie=1" || return 1
	fi
	qm start "${VMID}" || return 1

	return 0
}

# First usable guest IPv4 from qm guest network-get-interfaces JSON.
#
# Inputs:
# - stdin: JSON array from qm guest cmd network-get-interfaces
#
# Outputs:
# - First non-loopback, non-link-local IPv4 address on stdout
#
# Returns:
# - 0 when parsed
# - Nonzero when jq fails
guest_ipv4_from_interfaces() {
	jq -r '
		.[]
		| (.["ip-addresses"] // [])
		| .[]
		| select(."ip-address-type" == "ipv4")
		| ."ip-address" // empty
		| select(length > 0)
		| select(startswith("127.") | not)
		| select(startswith("0.") | not)
		| select(startswith("169.254.") | not)
	' | head -n 1

	return $?
}

# Waits for the guest agent to report an IPv4 address.
#
# Outputs:
# - GUEST_IP=<address> on stdout when an address is found
#
# Returns:
# - 0 when an address is found
# - 1 when the wait times out
wait_ip() {
	local deadline=$((SECONDS + WAIT_IP_SECONDS))
	local attempt=0

	while ((SECONDS < deadline)); do
		attempt=$((attempt + 1))
		local output
		output="$(qm guest cmd "${VMID}" network-get-interfaces 2>/dev/null)" || output=""
		if [[ -n "${output}" ]]; then
			local guest_ip
			guest_ip="$(printf '%s\n' "${output}" | guest_ipv4_from_interfaces)" || guest_ip=""
			if [[ -n "${guest_ip}" ]]; then
				printf 'GUEST_IP=%s\n' "${guest_ip}"
				return 0
			fi
		fi
		sleep "${WAIT_IP_SLEEP}"
	done

	echo "wait_ip:: timed out after ${attempt} attempts" >&2

	return 1
}
