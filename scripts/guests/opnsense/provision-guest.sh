#!/usr/bin/env bash
#
# Clone and configure a managed OPNsense guest from a golden template.
#

VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
STORAGE="${STORAGE-}"
GUEST_EXISTS="${GUEST_EXISTS-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
KVM="${KVM-}"
GUEST_STARTUP="${GUEST_STARTUP-}"
GUEST_NICS_JSON="${GUEST_NICS_JSON-}"
MACHINE_TYPE="${MACHINE_TYPE-}"
CPU_TYPE="${CPU_TYPE-}"

# Starts a managed OPNsense guest, or clones the template into a new guest.
#
# Side Effects:
# - Clones the template and applies base settings when the guest is absent
# - Records the created guest in the cleanup journal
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

	echo "ensure_guest:: clone managed OPNsense guest ${VMID}"
	qm clone "${TEMPLATE_ID}" "${VMID}" --name "${NAME}" --full 1 --storage "${STORAGE}" || return 1
	journal_record guest
	qm_apply_base_settings "${VMID}" || return 1
	qm set "${VMID}" --startup "${GUEST_STARTUP}" || return 1
	qm set "${VMID}" --machine "${MACHINE_TYPE}" || return 1
	qm set "${VMID}" --balloon 0 || return 1

	local nic_count
	nic_count="$(jq -er 'length' <<<"${GUEST_NICS_JSON}")" || return 1
	local index=0
	while [[ "${index}" -lt "${nic_count}" ]]; do
		local nic
		nic="$(format_opnsense_nic "${GUEST_NICS_JSON}" "${index}")" || return 1
		qm set "${VMID}" --"net${index}" "${nic}" || return 1
		index=$((index + 1))
	done

	qm start "${VMID}" || return 1

	return 0
}
