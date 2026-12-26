#!/usr/bin/env bash
#
# Preflight for Debian guest provision. Reads guest and template state; may
# remove a stale vendor snippet for an absent VMID.
#

# Globals such as VMID and GUEST_CONFIG come from the bundled provision entry.
VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
STORAGE="${STORAGE-}"
PUBKEY_BASE64="${PUBKEY_BASE64-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
KVM="${KVM-}"
CPU_TYPE="${CPU_TYPE-}"
DATA_DISK="${DATA_DISK-}"
DATA_DISK_ALLOW_FILE="${DATA_DISK_ALLOW_FILE-}"
DATA_DISK_RESOLVED="${DATA_DISK_RESOLVED-}"
DATA_DISK_UUID="${DATA_DISK_UUID-}"
PCI_DEVICE="${PCI_DEVICE-}"
STATIC_IP="${STATIC_IP-}"
GATEWAY="${GATEWAY-}"
GUEST_EXISTS="${GUEST_EXISTS-}"
GUEST_CONFIG="${GUEST_CONFIG-}"
TEMPLATE_EXISTS="${TEMPLATE_EXISTS-}"
TEMPLATE_CONFIG="${TEMPLATE_CONFIG-}"
TEMPLATE_NAME="${TEMPLATE_NAME-}"
IMAGE_FILE="${IMAGE_FILE-}"
IMAGE_MARKER="${IMAGE_MARKER-}"
SNIPPETS_DIR="${SNIPPETS_DIR-}"
SNIPPET_NAME="${SNIPPET_NAME-}"
SNIPPET_STORAGE="${SNIPPET_STORAGE-}"
VM_CONFIG_RESULT="${VM_CONFIG_RESULT-}"

# Checks the Debian provisioning inputs before any change is made.
#
# Returns:
# - 0 when every input is valid
# - 1 otherwise
validate_inputs() {
	validate_common_guest_inputs || return 1
	if [[ ! "${TEMPLATE_ID}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_inputs:: template ID must be a base-10 integer" >&2
		return 1
	fi
	if [[ "${VMID}" == "${TEMPLATE_ID}" ]]; then
		echo "validate_inputs:: guest and template IDs must differ" >&2
		return 1
	fi
	if [[ -z "${PUBKEY_BASE64}" ]]; then
		echo "validate_inputs:: PUBKEY_BASE64 is required" >&2
		return 1
	fi
	if [[ "${KVM}" != "0" && "${KVM}" != "1" ]]; then
		echo "validate_inputs:: KVM must be 0 or 1" >&2
		return 1
	fi
	if [[ -n "${DATA_DISK}" &&
		"${DATA_DISK_ALLOW_FILE:-}" != "1" &&
		! "${DATA_DISK}" =~ ^/dev/[A-Za-z0-9._/+:-]+$ ]]; then
		echo "validate_inputs:: DATA_DISK must name a device under /dev" >&2
		return 1
	fi
	if [[ (-n "${STATIC_IP}" && -z "${GATEWAY}") || (-z "${STATIC_IP}" && -n "${GATEWAY}") ]]; then
		echo "validate_inputs:: STATIC_IP and GATEWAY must be set together" >&2
		return 1
	fi

	return 0
}

# Checks that the commands needed for provisioning are installed. Adds findmnt when DATA_DISK is set.
#
# Returns:
# - 0 when every command is present
# - 1 when a command is missing
require_preflight_commands() {
	local required=(blkid diff grep jq mktemp qm readlink)
	if [[ -n "${DATA_DISK}" ]]; then
		required+=(findmnt)
	fi

	local command
	for command in "${required[@]}"; do
		if ! command -v "${command}" >/dev/null 2>&1; then
			echo "require_preflight_commands:: missing ${command}" >&2
			return 1
		fi
	done

	return 0
}

# Checks that the optional data disk is an unmounted block device with a filesystem UUID.
#
# Side Effects:
# - Sets DATA_DISK_RESOLVED to the resolved device path
#
# Returns:
# - 0 when no data disk is set or the device is valid
# - 1 otherwise
preflight_data_disk() {
	if [[ -z "${DATA_DISK}" ]]; then
		return 0
	fi
	if [[ ! -e "${DATA_DISK}" ]]; then
		echo "preflight_data_disk:: device is missing" >&2
		return 1
	fi
	if [[ ! -b "${DATA_DISK}" && "${DATA_DISK_ALLOW_FILE:-}" != "1" ]]; then
		echo "preflight_data_disk:: path is not a block device" >&2
		return 1
	fi
	if findmnt -n -S "${DATA_DISK}" >/dev/null 2>&1; then
		echo "preflight_data_disk:: device is mounted on the node" >&2
		return 1
	fi
	DATA_DISK_RESOLVED="$(readlink -f "${DATA_DISK}")" || return 1
	DATA_DISK_UUID="$(blkid -s UUID -o value "${DATA_DISK_RESOLVED}")" || DATA_DISK_UUID=""
	if [[ -z "${DATA_DISK_UUID}" ]]; then
		echo "preflight_data_disk:: device has no filesystem UUID" >&2
		return 1
	fi

	return 0
}

# Checks that an existing template is managed by blue-zone.
#
# Returns:
# - 0 when the template is absent or managed
# - 1 otherwise
preflight_template() {
	if [[ "${TEMPLATE_EXISTS}" != "true" ]]; then
		return 0
	fi
	assert_managed_template "${TEMPLATE_CONFIG}" "${TEMPLATE_NAME}" preflight_template || return 1

	return 0
}

# Prints the ipconfig0 value for the guest network.
#
# Outputs:
# - Static address with gateway when STATIC_IP is set, otherwise ip=dhcp
#
# Returns:
# - 0 always
desired_ipconfig() {
	if [[ -n "${STATIC_IP}" ]]; then
		printf 'ip=%s,gw=%s' "${STATIC_IP}" "${GATEWAY}"
	else
		printf 'ip=dhcp'
	fi

	return 0
}

# Prints the cloud-init vendor snippet for the guest, with the decoded public key.
#
# Outputs:
# - Vendor snippet on stdout
#
# Returns:
# - 0 when the snippet is printed
# - 1 when PUBKEY_BASE64 cannot be decoded
render_vendor_snippet() {
	local pubkey
	pubkey="$(printf '%s' "${PUBKEY_BASE64}" | base64 -d)" || return 1

	cat <<EOF
#cloud-config
disable_root: false
ssh_pwauth: false
users:
  - name: root
    ssh_authorized_keys:
      - ${pubkey}
packages:
  - qemu-guest-agent
EOF
	if [[ -n "${PCI_DEVICE}" ]]; then
		cat <<EOF
  - linux-image-amd64
  - firmware-intel-graphics
EOF
	fi
	cat <<EOF
write_files:
  - path: /etc/ssh/sshd_config.d/99-blue-zone.conf
    content: |
      PermitRootLogin prohibit-password
      PasswordAuthentication no
      KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512
EOF
	if [[ -n "${DATA_DISK_UUID}" ]]; then
		cat <<EOF
mounts:
  - [ "UUID=${DATA_DISK_UUID}", /opt/blue-zone/data, auto, "defaults", "0", "2" ]
EOF
	fi
	cat <<EOF
runcmd:
  - systemctl start qemu-guest-agent
  - systemctl restart ssh
EOF
	if [[ -n "${DATA_DISK_UUID}" ]]; then
		cat <<EOF
  - chown root:root /opt/blue-zone/data
  - ln -sfn /opt/blue-zone/data /root/blue-zone
EOF
	fi

	return 0
}

# Checks that the existing guest config matches the desired settings.
#
# Returns:
# - 0 when every desired setting matches
# - 1 when a setting differs or cannot be read
guest_config_matches() {
	local desired_ip
	desired_ip="$(desired_ipconfig)" || return 1
	local desired_vendor="vendor=${SNIPPET_STORAGE}:snippets/${SNIPPET_NAME}"

	[[ "$(config_value "${GUEST_CONFIG}" memory)" == "${MEMORY_MB}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cores)" == "${CORES}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" kvm)" == "${KVM}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cpu)" == "${CPU_TYPE:-host}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" ciuser)" == "${DEFAULT_GUEST_USER}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" ipconfig0)" == "${desired_ip}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cicustom)" == "${desired_vendor}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" onboot)" == "1" ]] || return 1

	config_agent_enabled "${GUEST_CONFIG}" || return 1

	local scsi2
	scsi2="$(config_value "${GUEST_CONFIG}" scsi2)" || return 1
	if [[ -n "${DATA_DISK}" ]]; then
		[[ -n "${scsi2}" ]] || return 1
		local current_device="${scsi2%%,*}"
		local current_resolved
		current_resolved="$(readlink -f "${current_device}")" || return 1
		[[ "${current_resolved}" == "${DATA_DISK_RESOLVED}" ]] || return 1
	elif [[ -n "${scsi2}" ]]; then
		return 1
	fi

	local hostpci0
	hostpci0="$(config_value "${GUEST_CONFIG}" hostpci0)" || return 1
	if [[ -n "${PCI_DEVICE}" ]]; then
		[[ "$(config_value "${GUEST_CONFIG}" machine)" == "q35" ]] || return 1
		[[ "${hostpci0}" == "${PCI_DEVICE},pcie=1" ]] || return 1
	elif [[ -n "${hostpci0}" ]]; then
		return 1
	fi

	[[ -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]] || return 1
	render_vendor_snippet |
		diff -u - "${SNIPPETS_DIR}/${SNIPPET_NAME}" >/dev/null 2>&1 || return 1

	return 0
}

# Checks the guest state before provisioning and removes a stale snippet for an absent guest.
#
# Side Effects:
# - Removes the vendor snippet when the guest is absent and the snippet exists
#
# Returns:
# - 0 when the guest state is acceptable
# - 1 on configuration drift or failure
preflight_guest() {
	if [[ "${GUEST_EXISTS}" != "true" ]]; then
		if [[ -e "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
			echo "preflight_guest:: removing stale snippet for absent VMID ${VMID}"
			rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1
		fi
		return 0
	fi
	assert_managed_guest "${GUEST_CONFIG}" "${NAME}" name preflight_guest || return 1
	if ! guest_config_matches; then
		echo "preflight_guest:: managed guest configuration drift detected" >&2
		return 1
	fi

	return 0
}

# Checks that the image tools exist and the baked image state is consistent when no template exists.
#
# Returns:
# - 0 when the template exists or the image state is consistent
# - 1 otherwise
preflight_images() {
	if [[ "${TEMPLATE_EXISTS}" == "true" ]]; then
		return 0
	fi
	local required=(cp mv sha512sum virt-customize wget)
	local command
	for command in "${required[@]}"; do
		if ! command -v "${command}" >/dev/null 2>&1; then
			echo "preflight_images:: missing ${command}" >&2
			return 1
		fi
	done
	if [[ -e "${IMAGE_FILE}" && ! -f "${IMAGE_MARKER}" ]] ||
		[[ ! -e "${IMAGE_FILE}" && -f "${IMAGE_MARKER}" ]]; then
		echo "preflight_images:: baked image and marker are inconsistent" >&2
		return 1
	fi

	return 0
}

# Query guest and template, then run every gate before any guest or template change.
#
# Returns:
# - 0 when every preflight gate passes
# - 1 otherwise
preflight_all() {
	require_preflight_commands || return 1
	preflight_data_disk || return 1
	preflight_load_guest qm "${VMID}" || return 1
	preflight_load_template "${TEMPLATE_ID}" || return 1
	preflight_guest || return 1
	preflight_template || return 1
	preflight_images || return 1

	return 0
}
