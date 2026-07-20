#!/usr/bin/env bash
#
# Read-only preflight for Debian guest provision.
#

# Globals such as VMID and GUEST_CONFIG come from the bundled provision entry.
VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
STORAGE="${STORAGE-}"
CIUSER="${CIUSER-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
KVM="${KVM-}"
PUBKEY_BASE64="${PUBKEY_BASE64-}"
DATA_DISK="${DATA_DISK-}"
DATA_DISK_ALLOW_FILE="${DATA_DISK_ALLOW_FILE-}"
DATA_DISK_RESOLVED="${DATA_DISK_RESOLVED-}"
DATA_DISK_UUID="${DATA_DISK_UUID-}"
STATIC_IP="${STATIC_IP-}"
GATEWAY="${GATEWAY-}"
EXPECTED_SSH_KEY="${EXPECTED_SSH_KEY-}"
PUBKEY_FILE="${PUBKEY_FILE-}"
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

validate_inputs() {
	if [[ ! "${VMID}" =~ ^[1-9][0-9]*$ || ! "${TEMPLATE_ID}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_inputs:: VMID and template ID must be base-10 integers" >&2
		return 1
	fi
	if [[ "${VMID}" == "${TEMPLATE_ID}" ]]; then
		echo "validate_inputs:: guest and template IDs must differ" >&2
		return 1
	fi
	if [[ ! "${NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,252}$ ]]; then
		echo "validate_inputs:: invalid guest name" >&2
		return 1
	fi
	if [[ ! "${STORAGE}" =~ ^[A-Za-z][A-Za-z0-9._-]{0,63}$ ]]; then
		echo "validate_inputs:: invalid storage name" >&2
		return 1
	fi
	if [[ ! "${CIUSER}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
		echo "validate_inputs:: invalid cloud-init user" >&2
		return 1
	fi
	if [[ ! "${MEMORY_MB}" =~ ^[1-9][0-9]*$ || ! "${CORES}" =~ ^[1-9][0-9]*$ ]]; then
		echo "validate_inputs:: memory and cores must be positive integers" >&2
		return 1
	fi
	if [[ "${KVM}" != "0" && "${KVM}" != "1" ]]; then
		echo "validate_inputs:: KVM must be 0 or 1" >&2
		return 1
	fi
	if [[ -z "${PUBKEY_BASE64}" ]]; then
		echo "validate_inputs:: public key payload is required" >&2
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

require_preflight_commands() {
	local required=(base64 blkid diff grep jq mktemp qm readlink)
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

prepare_public_key() {
	PUBKEY_FILE="$(mktemp "${TMPDIR:-/tmp}/blue-zone-key.XXXXXX")" || return 1
	if ! printf '%s' "${PUBKEY_BASE64}" | base64 -d >"${PUBKEY_FILE}"; then
		echo "prepare_public_key:: invalid public key payload" >&2
		return 1
	fi
	chmod 0600 "${PUBKEY_FILE}" || return 1
	EXPECTED_SSH_KEY="$(tr -d '\r\n' <"${PUBKEY_FILE}")" || return 1
	if [[ ! "${EXPECTED_SSH_KEY}" =~ ^ssh-[A-Za-z0-9-]+\  ]]; then
		echo "prepare_public_key:: decoded payload is not an SSH public key" >&2
		return 1
	fi

	return 0
}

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

preflight_template() {
	if [[ "${TEMPLATE_EXISTS}" != "true" ]]; then
		return 0
	fi
	if [[ "$(config_value "${TEMPLATE_CONFIG}" template)" != "1" ]]; then
		echo "preflight_template:: refusing non-template VMID ${TEMPLATE_ID}" >&2
		return 1
	fi
	if ! config_has_managed_tag "${TEMPLATE_CONFIG}"; then
		echo "preflight_template:: refusing unmanaged template VMID ${TEMPLATE_ID}" >&2
		return 1
	fi
	if [[ "$(config_value "${TEMPLATE_CONFIG}" name)" != "${TEMPLATE_NAME}" ]]; then
		echo "preflight_template:: refusing template with unexpected name" >&2
		return 1
	fi

	return 0
}

desired_ipconfig() {
	if [[ -n "${STATIC_IP}" ]]; then
		printf 'ip=%s,gw=%s' "${STATIC_IP}" "${GATEWAY}"
	else
		printf 'ip=dhcp'
	fi

	return 0
}

render_vendor_snippet() {
	cat <<EOF
#cloud-config
packages:
  - qemu-guest-agent
  - sudo
write_files:
  - path: /etc/ssh/sshd_config.d/99-blue-zone.conf
    content: |
      PermitRootLogin no
      PasswordAuthentication no
  - path: /etc/sudoers.d/99-blue-zone
    permissions: "0440"
    content: |
      ${CIUSER} ALL=(ALL) NOPASSWD:ALL
EOF
	if [[ -n "${DATA_DISK_UUID}" ]]; then
		cat <<EOF
mounts:
  - [ "UUID=${DATA_DISK_UUID}", /opt/blue-zone/data, auto, "defaults", "0", "2" ]
EOF
	fi
	cat <<EOF
runcmd:
  - passwd -l root
  - systemctl enable --now qemu-guest-agent
  - systemctl restart ssh
EOF
	if [[ -n "${DATA_DISK_UUID}" ]]; then
		cat <<EOF
  - chown ${CIUSER}:${CIUSER} /opt/blue-zone/data
  - ln -sfn /opt/blue-zone/data /home/${CIUSER}/blue-zone
EOF
	fi

	return 0
}

guest_ssh_key_matches() {
	local current="$1"
	local decoded
	decoded="$(printf '%b' "${current//%/\\x}")"
	decoded="${decoded%$'\n'}"
	decoded="${decoded%$'\r'}"

	[[ "${decoded}" == "${EXPECTED_SSH_KEY}" ]]

	return $?
}

guest_config_matches() {
	local desired_ip
	desired_ip="$(desired_ipconfig)" || return 1
	local desired_vendor="vendor=${SNIPPET_STORAGE}:snippets/${SNIPPET_NAME}"

	[[ "$(config_value "${GUEST_CONFIG}" memory)" == "${MEMORY_MB}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cores)" == "${CORES}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" kvm)" == "${KVM}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" ciuser)" == "${CIUSER}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" ipconfig0)" == "${desired_ip}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" cicustom)" == "${desired_vendor}" ]] || return 1
	[[ "$(config_value "${GUEST_CONFIG}" onboot)" == "1" ]] || return 1

	local agent
	agent="$(config_value "${GUEST_CONFIG}" agent)" || return 1
	case "${agent}" in
	1 | enabled=1 | enabled=1,*)
		;;
	*)
		return 1
		;;
	esac
	local sshkeys
	sshkeys="$(config_value "${GUEST_CONFIG}" sshkeys)" || return 1
	[[ -n "${sshkeys}" ]] || return 1
	guest_ssh_key_matches "${sshkeys}" || return 1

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

	[[ -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]] || return 1
	render_vendor_snippet |
		diff -u - "${SNIPPETS_DIR}/${SNIPPET_NAME}" >/dev/null 2>&1 || return 1

	return 0
}

preflight_guest() {
	if [[ "${GUEST_EXISTS}" != "true" ]]; then
		if [[ -e "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
			echo "preflight_guest:: removing stale snippet for absent VMID ${VMID}"
			rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" || return 1
		fi
		return 0
	fi
	if [[ "$(config_value "${GUEST_CONFIG}" template)" == "1" ]]; then
		echo "preflight_guest:: refusing template at guest VMID ${VMID}" >&2
		return 1
	fi
	if ! config_has_managed_tag "${GUEST_CONFIG}"; then
		echo "preflight_guest:: refusing unmanaged guest VMID ${VMID}" >&2
		return 1
	fi
	if [[ "$(config_value "${GUEST_CONFIG}" name)" != "${NAME}" ]]; then
		echo "preflight_guest:: refusing guest with unexpected name" >&2
		return 1
	fi
	if ! guest_config_matches; then
		echo "preflight_guest:: managed guest configuration drift detected" >&2
		return 1
	fi

	return 0
}

preflight_images() {
	if [[ "${TEMPLATE_EXISTS}" == "true" ]]; then
		return 0
	fi
	local required=(cp mv virt-customize wget)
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

# Query guest and template, then run every read-only gate before mutation.
preflight_all() {
	require_preflight_commands || return 1
	preflight_data_disk || return 1

	if read_vm_config "${VMID}"; then
		GUEST_EXISTS="true"
		GUEST_CONFIG="${VM_CONFIG_RESULT}"
	else
		local guest_status=$?
		[[ "${guest_status}" -eq 1 ]] || return 1
	fi
	if read_vm_config "${TEMPLATE_ID}"; then
		TEMPLATE_EXISTS="true"
		TEMPLATE_CONFIG="${VM_CONFIG_RESULT}"
	else
		local template_status=$?
		[[ "${template_status}" -eq 1 ]] || return 1
	fi

	preflight_guest || return 1
	preflight_template || return 1
	preflight_images || return 1

	return 0
}
