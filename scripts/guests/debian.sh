#!/usr/bin/env bash
#
# Workstation-side Debian QM guest hooks for guest.sh.
#

# Parse and validate Debian-only guest config.
#
# Inputs:
# - $1: path to config.json
#
# Side Effects:
# - Sets GUEST_CONFIG_TEMPLATE, GUEST_CONFIG_DATA_DISK, GUEST_CONFIG_MEMORY_DEFAULT,
#   GUEST_CONFIG_CORES_DEFAULT, and GUEST_CONFIG_PCI_DEVICE
#
# Returns:
# - 0 when the Debian config is valid
# - 1 otherwise
guest_debian_parse_config() {
	local config="$1"

	guest_qm_parse_config "${config}" || return 1
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_CORES}"
	GUEST_CONFIG_PCI_DEVICE="$(jq -er '(.pci_device // "") | select(type == "string")' "${config}")" || return 1
	validate_pci_device "${GUEST_CONFIG_PCI_DEVICE}" || return 1

	return 0
}

# Prints the dry-run note for the data disk when one is set.
#
# Outputs:
# - Dry-run note on stdout when DATA_DISK is set
#
# Returns:
# - 0 always
guest_debian_dry_run_notes() {
	if [[ -n "${DATA_DISK}" ]]; then
		echo "run_guest:: dry-run; would attach ${DATA_DISK} without formatting it"
	fi

	return 0
}

# Append Debian-only KEY=VAL entries to GUEST_PROVISION_ENV.
#
# Reads environment:
# - DATA_DISK, KVM, CPU_TYPE, PCI_DEVICE
#
# Side Effects:
# - Appends Debian entries to GUEST_PROVISION_ENV
#
# Returns:
# - 0 when the public key is encoded and entries are added
# - 1 otherwise
guest_debian_provision_env() {
	local pubkey_b64
	pubkey_b64="$(guest_ssh_pubkey_base64)" || return 1
	GUEST_PROVISION_ENV+=(
		"PUBKEY_BASE64=${pubkey_b64}"
		"DATA_DISK=${DATA_DISK:-}"
		"KVM=${KVM:-${DEFAULT_KVM}}"
		"CPU_TYPE=${CPU_TYPE:-${DEFAULT_CPU_TYPE}}"
		"PCI_DEVICE=${PCI_DEVICE:-}"
	)

	return 0
}

# Append Debian remote provision modules to GUEST_PROVISION_FILES.
#
# Reads environment:
# - REPO_ROOT
#
# Side Effects:
# - Appends Debian remote provision files to GUEST_PROVISION_FILES
#
# Returns:
# - 0 always
guest_debian_provision_files() {
	GUEST_PROVISION_FILES+=(
		"${REPO_ROOT}/scripts/guests/debian/provision-cleanup.sh"
		"${REPO_ROOT}/scripts/guests/debian/provision-preflight.sh"
		"${REPO_ROOT}/scripts/guests/debian/provision-image-template.sh"
		"${REPO_ROOT}/scripts/guests/debian/provision-guest.sh"
		"${REPO_ROOT}/scripts/guests/debian/provision.sh"
	)

	return 0
}

# Set GUEST_REMOTE_ARGS for the Debian provision entrypoint.
#
# Reads environment:
# - GUEST_VMID, GUEST_NAME, GUEST_TEMPLATE, GUEST_STORAGE
#
# Side Effects:
# - Sets GUEST_REMOTE_ARGS
#
# Returns:
# - 0 always
guest_debian_remote_args() {
	GUEST_REMOTE_ARGS=(
		"${GUEST_VMID}"
		"${GUEST_NAME}"
		"${GUEST_TEMPLATE}"
		"${GUEST_STORAGE}"
	)

	return 0
}

# Waits for SSH and cloud-init on the Debian guest and prints its ready message.
#
# Returns:
# - 0 when the guest is ready
# - 1 otherwise
guest_debian_post_provision() {
	echo "run_guest:: provision finished for SSH alias ${GUEST_NAME}"
	guest_wait_ssh_ready "${GUEST_NAME}" || return 1
	wait_cloud_init "${GUEST_NAME}" || return 1
	echo "run_guest:: managed guest is ready as SSH alias ${GUEST_NAME}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "debian.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
