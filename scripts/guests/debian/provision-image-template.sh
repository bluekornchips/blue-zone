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
IMAGE_SHA512="${IMAGE_SHA512-}"
SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE-}"
SOURCE_PARTIAL="${SOURCE_PARTIAL-}"
STORAGE="${STORAGE-}"
DISK_GB="${DISK_GB-}"
KVM="${KVM-}"
CPU_TYPE="${CPU_TYPE-}"

# Check the downloaded image against the pinned SHA-512 before it is published.
#
# Inputs:
# - $1: path to the downloaded partial image
#
# Reads environment:
# - IMAGE_SHA512
#
# Returns:
# - 0 when the digest matches
# - 1 when the digest does not match
verify_image_digest() {
	local partial="$1"

	if ! printf '%s  %s\n' "${IMAGE_SHA512}" "${partial}" | sha512sum -c - >/dev/null; then
		echo "verify_image_digest:: downloaded image does not match IMAGE_SHA512" >&2
		return 1
	fi

	return 0
}

# Downloads and verifies the Debian cloud image when it is missing, then bakes the template image.
#
# Side Effects:
# - Downloads the source image into IMAGE_DIR when it is missing
# - Copies the source image and customizes it with virt-customize
# - Writes IMAGE_MARKER after the baked image is ready
#
# Returns:
# - 0 when the baked image is ready
# - 1 otherwise
ensure_baked_image() {
	mkdir -p "${IMAGE_DIR}" || return 1
	if [[ ! -f "${SOURCE_IMAGE_FILE}" ]]; then
		SOURCE_PARTIAL="${SOURCE_IMAGE_FILE}.partial.$$"
		echo "ensure_baked_image:: download Debian cloud image"
		wget -O "${SOURCE_PARTIAL}" "${IMAGE_URL}" || return 1
		verify_image_digest "${SOURCE_PARTIAL}" || return 1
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

# Creates the managed Debian template when it does not exist.
#
# Side Effects:
# - Creates and tags the template VM with qm
#
# Returns:
# - 0 when the template exists or is created
# - 1 otherwise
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
		--cpu "${CPU_TYPE:-host}" \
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
