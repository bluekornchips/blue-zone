#!/usr/bin/env bash
#
# Provision one managed Debian guest on a Proxmox node.
#

VMID="${1:-}"
NAME="${2:-}"
PUBKEY_BASE64="${3:-}"
TEMPLATE_ID="${4:-}"
STORAGE="${5:-}"
KVM="${KVM:-${DEFAULT_KVM}}"
MEMORY_MB="${MEMORY_MB:-}"
CORES="${CORES:-}"
DATA_DISK="${DATA_DISK:-}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
CIUSER="${CIUSER:-}"

IMAGE_RELEASE="${IMAGE_RELEASE:-${DEFAULT_IMAGE_RELEASE}}"
IMAGE_DIR="${IMAGE_DIR:-${DEFAULT_IMAGE_DIR}}"
SNIPPETS_DIR="${SNIPPETS_DIR:-${DEFAULT_SNIPPETS_DIR}}"
SNIPPET_STORAGE="${SNIPPET_STORAGE:-${DEFAULT_SNIPPET_STORAGE}}"
TEMPLATE_NAME="${TEMPLATE_NAME:-${DEFAULT_TEMPLATE_NAME}}"
DISK_GB="${DISK_GB:-${DEFAULT_DISK_GB}}"
WAIT_IP_SECONDS="${WAIT_IP_SECONDS:-${DEFAULT_WAIT_IP_SECONDS}}"
WAIT_IP_SLEEP="${WAIT_IP_SLEEP:-${DEFAULT_WAIT_IP_SLEEP}}"

IMAGE_NAME="debian-12-genericcloud-amd64-${IMAGE_RELEASE}.qcow2"
IMAGE_URL="${IMAGE_URL:-${DEFAULT_IMAGE_URL}}"
SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE:-${IMAGE_DIR}/${IMAGE_NAME}}"
IMAGE_FILE="${IMAGE_FILE:-${IMAGE_DIR}/blue-zone-${IMAGE_NAME}}"
IMAGE_MARKER="${IMAGE_FILE}.agent-baked"
SNIPPET_NAME="blue-zone-vendor-${VMID}.yaml"

TEMPLATE_EXISTS="false"
GUEST_EXISTS="false"
TEMPLATE_CONFIG=""
GUEST_CONFIG=""
VM_CONFIG_RESULT=""
DATA_DISK_RESOLVED=""
DATA_DISK_UUID=""
EXPECTED_SSH_KEY=""
PUBKEY_FILE=""
SOURCE_PARTIAL=""
CREATED_GUEST="false"
CREATED_TEMPLATE="false"
CREATED_SNIPPET="false"
CREATED_SOURCE_IMAGE="false"
CREATED_BAKED_IMAGE="false"
CREATED_IMAGE_MARKER="false"

config_value() {
	local config="$1"
	local key="$2"
	local current_key
	local line

	while IFS= read -r line; do
		[[ "${line}" == *": "* ]] || continue
		current_key="${line%%: *}"
		if [[ "${current_key}" == "${key}" ]]; then
			printf '%s\n' "${line#*: }"
			return 0
		fi
	done <<<"${config}"

	return 0
}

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

config_has_managed_tag() {
	local config="$1"
	local tags
	tags="$(config_value "${config}" tags)" || return 1
	local normalized=";${tags//,/;};"

	[[ "${normalized}" == *";blue-zone;"* ]]

	return $?
}

read_vm_config() {
	local vmid="$1"
	local output
	local status=0

	output="$(qm config "${vmid}" 2>&1)" || status=$?
	if [[ "${status}" -eq 0 ]]; then
		VM_CONFIG_RESULT="${output}"
		return 0
	fi
	case "${output}" in
	*"does not exist"* | *"unable to find configuration file"*)
		VM_CONFIG_RESULT=""
		return 1
		;;
	*)
		echo "read_vm_config:: failed to query VMID ${vmid}" >&2
		return 2
		;;
	esac
}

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
write_files:
  - path: /etc/ssh/sshd_config.d/99-blue-zone.conf
    content: |
      PermitRootLogin no
EOF
	if [[ -n "${DATA_DISK_UUID}" ]]; then
		cat <<EOF
mounts:
  - [ "UUID=${DATA_DISK_UUID}", /opt/blue-zone/data, auto, "defaults", "0", "2" ]
EOF
	fi
	cat <<EOF
runcmd:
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

ensure_baked_image() {
	mkdir -p "${IMAGE_DIR}" || return 1
	if [[ ! -f "${SOURCE_IMAGE_FILE}" ]]; then
		SOURCE_PARTIAL="${SOURCE_IMAGE_FILE}.partial.$$"
		echo "ensure_baked_image:: download Debian cloud image"
		wget -O "${SOURCE_PARTIAL}" "${IMAGE_URL}" || return 1
		CREATED_SOURCE_IMAGE="true"
		mv "${SOURCE_PARTIAL}" "${SOURCE_IMAGE_FILE}" || return 1
		SOURCE_PARTIAL=""
	fi
	if [[ -f "${IMAGE_FILE}" && -f "${IMAGE_MARKER}" ]]; then
		return 0
	fi

	CREATED_BAKED_IMAGE="true"
	cp "${SOURCE_IMAGE_FILE}" "${IMAGE_FILE}" || return 1
	virt-customize -a "${IMAGE_FILE}" \
		--install qemu-guest-agent \
		--run-command 'systemctl enable qemu-guest-agent' || return 1
	CREATED_IMAGE_MARKER="true"
	touch "${IMAGE_MARKER}" || return 1

	return 0
}

ensure_template() {
	if [[ "${TEMPLATE_EXISTS}" == "true" ]]; then
		echo "ensure_template:: managed template ${TEMPLATE_ID} exists"
		return 0
	fi

	ensure_baked_image || return 1
	echo "ensure_template:: create managed template ${TEMPLATE_ID}"
	qm create "${TEMPLATE_ID}" \
		--name "${TEMPLATE_NAME}" \
		--memory 2048 \
		--cores 2 \
		--net0 virtio,bridge=vmbr0 \
		--scsihw virtio-scsi-single \
		--agent enabled=1 \
		--serial0 socket \
		--vga serial0 \
		--kvm "${KVM}" || return 1
	CREATED_TEMPLATE="true"
	qm set "${TEMPLATE_ID}" --tags blue-zone || return 1
	qm set "${TEMPLATE_ID}" --scsi0 "${STORAGE}:0,import-from=${IMAGE_FILE}" || return 1
	qm set "${TEMPLATE_ID}" --boot order=scsi0 || return 1
	qm set "${TEMPLATE_ID}" --ide2 "${STORAGE}:cloudinit" || return 1
	qm resize "${TEMPLATE_ID}" scsi0 "+${DISK_GB}G" || return 1
	qm template "${TEMPLATE_ID}" || return 1

	return 0
}

ensure_agent_vendor() {
	mkdir -p "${SNIPPETS_DIR}" || return 1
	CREATED_SNIPPET="true"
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
	CREATED_GUEST="true"
	qm set "${VMID}" --tags blue-zone || return 1
	qm set "${VMID}" --name "${NAME}" || return 1
	qm set "${VMID}" --memory "${MEMORY_MB}" || return 1
	qm set "${VMID}" --cores "${CORES}" || return 1
	qm set "${VMID}" --agent enabled=1 || return 1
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

wait_ip() {
	local deadline=$((SECONDS + WAIT_IP_SECONDS))
	local attempt=0

	while ((SECONDS < deadline)); do
		attempt=$((attempt + 1))
		local output
		output="$(qm guest cmd "${VMID}" network-get-interfaces 2>/dev/null)" || output=""
		if [[ -n "${output}" ]]; then
			local guest_ip
			guest_ip="$(printf '%s\n' "${output}" | jq -r '
				.[]?
				| .["ip-addresses"][]?
				| select(."ip-address-type" == "ipv4")
				| ."ip-address"
				| select(. != null and . != "")
				| select(
					(startswith("127.") or startswith("0.") or startswith("169.254."))
					| not
				)
			' | head -n 1)" || guest_ip=""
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

cleanup_created_resources() {
	if [[ "${CREATED_GUEST}" == "true" ]]; then
		local cleanup_config
		if cleanup_config="$(qm config "${VMID}" 2>/dev/null)"; then
			local can_destroy="true"
			if [[ "$(config_value "${cleanup_config}" name)" != "${NAME}" ]] ||
				[[ "$(config_value "${cleanup_config}" template)" == "1" ]] ||
				! config_has_managed_tag "${cleanup_config}"; then
				can_destroy="false"
				echo "cleanup_created_resources:: created guest ownership check failed" >&2
			fi
			local state
			if [[ "${can_destroy}" == "true" ]]; then
				state="$(qm_status_state "${VMID}" 2>/dev/null)" || state=""
				if [[ -z "${state}" ]]; then
					can_destroy="false"
					echo "cleanup_created_resources:: cannot query created guest state" >&2
				elif [[ "${state}" == "running" ]] && ! qm stop "${VMID}"; then
					can_destroy="false"
					echo "cleanup_created_resources:: failed to stop created guest" >&2
				fi
			fi
			if [[ "${can_destroy}" == "true" ]] &&
				printf '%s\n' "${cleanup_config}" | grep -q '^scsi2:'; then
				if ! qm set "${VMID}" --delete scsi2; then
					can_destroy="false"
					echo "cleanup_created_resources:: failed to detach scsi2" >&2
				fi
			fi
			if [[ "${can_destroy}" == "true" ]] && ! qm destroy "${VMID}" --purge; then
				echo "cleanup_created_resources:: failed to destroy created guest" >&2
			elif [[ "${can_destroy}" != "true" ]]; then
				echo "cleanup_created_resources:: leaving created guest intact" >&2
			fi
		else
			echo "cleanup_created_resources:: cannot inspect created guest; leaving it intact" >&2
		fi
	fi
	if [[ "${CREATED_TEMPLATE}" == "true" ]]; then
		local cleanup_template
		if cleanup_template="$(qm config "${TEMPLATE_ID}" 2>/dev/null)" &&
			[[ "$(config_value "${cleanup_template}" name)" == "${TEMPLATE_NAME}" ]] &&
			config_has_managed_tag "${cleanup_template}"; then
			if ! qm destroy "${TEMPLATE_ID}" --purge; then
				echo "cleanup_created_resources:: failed to destroy created template" >&2
			fi
		else
			echo "cleanup_created_resources:: created template ownership check failed" >&2
		fi
	fi
	if [[ "${CREATED_SNIPPET}" == "true" && -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
		rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}"
	fi
	if [[ "${CREATED_IMAGE_MARKER}" == "true" && -f "${IMAGE_MARKER}" ]]; then
		rm -f "${IMAGE_MARKER}"
	fi
	if [[ "${CREATED_BAKED_IMAGE}" == "true" && -f "${IMAGE_FILE}" ]]; then
		rm -f "${IMAGE_FILE}"
	fi
	if [[ "${CREATED_SOURCE_IMAGE}" == "true" && -f "${SOURCE_IMAGE_FILE}" ]]; then
		rm -f "${SOURCE_IMAGE_FILE}"
	fi
	if [[ -n "${SOURCE_PARTIAL}" && -f "${SOURCE_PARTIAL}" ]]; then
		rm -f "${SOURCE_PARTIAL}"
	fi

	return 0
}

cleanup_on_exit() {
	local status=$?
	trap - EXIT

	if [[ "${status}" -ne 0 ]]; then
		cleanup_created_resources
	fi
	if [[ -n "${PUBKEY_FILE}" && -f "${PUBKEY_FILE}" ]]; then
		rm -f "${PUBKEY_FILE}"
	fi
	exit "${status}"
}

main() {
	validate_inputs || return 1
	require_preflight_commands || return 1
	prepare_public_key || return 1
	preflight_all || return 1
	ensure_template || return 1
	ensure_guest || return 1
	wait_ip

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	trap cleanup_on_exit EXIT
	main "$@"
fi
