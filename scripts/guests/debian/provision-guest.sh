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
CIUSER="${CIUSER-}"
PUBKEY_FILE="${PUBKEY_FILE-}"
STATIC_IP="${STATIC_IP-}"
GATEWAY="${GATEWAY-}"
DATA_DISK="${DATA_DISK-}"
SNIPPETS_DIR="${SNIPPETS_DIR-}"
SNIPPET_NAME="${SNIPPET_NAME-}"
SNIPPET_STORAGE="${SNIPPET_STORAGE-}"
WAIT_IP_SECONDS="${WAIT_IP_SECONDS-}"
WAIT_IP_SLEEP="${WAIT_IP_SLEEP-}"

qm_status_state() {
	local vmid="$1"
	local output
	output="$(qm status "${vmid}")" || return 1
	local label
	local state
	read -r label state _ <<<"${output}" || return 1
	[[ "${label}" == "status:" && -n "${state}" ]] || return 1
	printf '%s\n' "${state}"

	return 0
}

ensure_agent_vendor() {
	mkdir -p "${SNIPPETS_DIR}" || return 1
	journal_record snippet
	render_vendor_snippet >"${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1

	return 0
}

ensure_guest() {
	if [[ "${GUEST_EXISTS}" == "true" ]]; then
		local state
		state="$(qm_status_state "${VMID}")" || return 1
		if [[ "${state}" != "running" ]]; then
			qm start "${VMID}" || return 1
		fi
		echo "ensure_guest:: managed configuration matches"
		return 0
	fi

	echo "ensure_guest:: clone managed guest ${VMID}"
	qm clone "${TEMPLATE_ID}" "${VMID}" --name "${NAME}" || return 1
	journal_record guest
	qm set "${VMID}" --tags blue-zone || return 1
	qm set "${VMID}" --name "${NAME}" || return 1
	qm set "${VMID}" --memory "${MEMORY_MB}" || return 1
	qm set "${VMID}" --cores "${CORES}" || return 1
	qm set "${VMID}" --agent enabled=1 || return 1
	qm set "${VMID}" --onboot 1 || return 1
	qm set "${VMID}" --kvm "${KVM}" || return 1
	qm set "${VMID}" --ciuser "${CIUSER}" || return 1
	qm set "${VMID}" --sshkeys "${PUBKEY_FILE}" || return 1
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
	qm start "${VMID}" || return 1

	return 0
}

# First usable guest IPv4 from qm guest network-get-interfaces JSON.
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
}

wait_ip() {
	local deadline=$((SECONDS + WAIT_IP_SECONDS))
	local attempt=0
	local output
	local guest_ip

	while ((SECONDS < deadline)); do
		attempt=$((attempt + 1))
		output="$(qm guest cmd "${VMID}" network-get-interfaces 2>/dev/null)" || output=""
		if [[ -n "${output}" ]]; then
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
