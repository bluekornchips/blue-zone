#!/usr/bin/env bash
#
# Download, bake, and create the managed Debian cloud template.
#

# Globals such as TEMPLATE_ID and IMAGE_FILE come from the bundled provision entry.
TEMPLATE_ID="${TEMPLATE_ID-}"
TEMPLATE_EXISTS="${TEMPLATE_EXISTS-}"
TEMPLATE_NAME="${TEMPLATE_NAME-}"
TEMPLATE_MEMORY_MB="${TEMPLATE_MEMORY_MB-}"
TEMPLATE_CORES="${TEMPLATE_CORES-}"
IMAGE_DIR="${IMAGE_DIR-}"
IMAGE_FILE="${IMAGE_FILE-}"
IMAGE_MARKER="${IMAGE_MARKER-}"
IMAGE_URL="${IMAGE_URL-}"
SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE-}"
SOURCE_PARTIAL="${SOURCE_PARTIAL-}"
STORAGE="${STORAGE-}"
DISK_GB="${DISK_GB-}"
KVM="${KVM-}"

ensure_baked_image() {
	mkdir -p "${IMAGE_DIR}" || return 1
	if [[ ! -f "${SOURCE_IMAGE_FILE}" ]]; then
		SOURCE_PARTIAL="${SOURCE_IMAGE_FILE}.partial.$$"
		echo "ensure_baked_image:: download Debian cloud image"
		wget -O "${SOURCE_PARTIAL}" "${IMAGE_URL}" || return 1
		journal_record source_image
		mv "${SOURCE_PARTIAL}" "${SOURCE_IMAGE_FILE}" || return 1
		SOURCE_PARTIAL=""
	fi
	if [[ -f "${IMAGE_FILE}" && -f "${IMAGE_MARKER}" ]]; then
		return 0
	fi

	journal_record baked_image
	cp "${SOURCE_IMAGE_FILE}" "${IMAGE_FILE}" || return 1
	virt-customize -a "${IMAGE_FILE}" \
		--install qemu-guest-agent \
		--run-command 'systemctl enable qemu-guest-agent' || return 1
	journal_record image_marker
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
		--memory "${TEMPLATE_MEMORY_MB}" \
		--cores "${TEMPLATE_CORES}" \
		--net0 virtio,bridge=vmbr0 \
		--scsihw virtio-scsi-single \
		--agent enabled=1 \
		--onboot 1 \
		--serial0 socket \
		--vga serial0 \
		--kvm "${KVM}" || return 1
	journal_record template
	qm set "${TEMPLATE_ID}" --tags blue-zone || return 1
	qm set "${TEMPLATE_ID}" --scsi0 "${STORAGE}:0,import-from=${IMAGE_FILE}" || return 1
	qm set "${TEMPLATE_ID}" --boot order=scsi0 || return 1
	qm set "${TEMPLATE_ID}" --ide2 "${STORAGE}:cloudinit" || return 1
	qm resize "${TEMPLATE_ID}" scsi0 "+${DISK_GB}G" || return 1
	qm template "${TEMPLATE_ID}" || return 1

	return 0
}
