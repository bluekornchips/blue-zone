#!/usr/bin/env bash
#
# Restore OPNsense config.xml into a running guest.
# Builds a temporary ISO with /conf/config.xml, attaches it, then uses
# qemu-guest-agent to copy the file into place and reboot.
#

VMID="${1:-}"
CONFIG_FILE="${CONFIG_FILE:-${2:-}}"
IMAGE_DIR="${IMAGE_DIR:-/var/lib/vz/template/iso}"
ISO_STORAGE="${ISO_STORAGE:-local}"
WAIT_AGENT_SECONDS="${WAIT_AGENT_SECONDS:-600}"
WAIT_AGENT_SLEEP="${WAIT_AGENT_SLEEP:-5}"
RESTORE_WORK=""
RESTORE_ISO=""

# Removes the restore work directory when it is set.
#
# Side Effects:
# - Deletes RESTORE_WORK when it is set
#
# Returns:
# - 0 always
cleanup_restore_temps() {
	if [[ -n "${RESTORE_WORK}" ]]; then
		rm -rf "${RESTORE_WORK}"
	fi
	if [[ -n "${RESTORE_ISO}" ]]; then
		rm -f "${RESTORE_ISO}"
	fi
	if [[ -n "${VMID}" ]]; then
		qm set "${VMID}" --delete ide3 >/dev/null 2>&1 || true
	fi

	return 0
}

# Waits up to WAIT_AGENT_SECONDS for the guest agent to answer a ping.
#
# Returns:
# - 0 when the agent answers
# - 1 when the wait times out
wait_guest_agent() {
	local deadline=$((SECONDS + WAIT_AGENT_SECONDS))
	while ((SECONDS < deadline)); do
		if qm agent "${VMID}" ping >/dev/null 2>&1; then
			return 0
		fi
		sleep "${WAIT_AGENT_SLEEP}"
	done

	return 1
}

main() {
	if [[ -z "${VMID}" || -z "${CONFIG_FILE}" || ! -f "${CONFIG_FILE}" ]]; then
		echo "main:: VMID and CONFIG_FILE are required" >&2
		return 1
	fi
	if ! grep -Eq '<opnsense>|<OPNsense>' "${CONFIG_FILE}"; then
		echo "main:: CONFIG_FILE is not OPNsense XML" >&2
		return 1
	fi
	if ! command -v genisoimage >/dev/null 2>&1 && ! command -v mkisofs >/dev/null 2>&1; then
		echo "main:: genisoimage or mkisofs is required" >&2
		return 1
	fi

	echo "main:: wait for qemu guest agent"
	if ! wait_guest_agent; then
		echo "wait_guest_agent:: guest agent did not become ready" >&2
		return 1
	fi

	RESTORE_WORK="$(mktemp -d "${TMPDIR:-/tmp}/blue-zone-opnsense-iso.XXXXXX")" || return 1
	local iso_name="blue-zone-opnsense-${VMID}-config.iso"
	RESTORE_ISO="${IMAGE_DIR}/${iso_name}"
	trap cleanup_restore_temps EXIT

	mkdir -p "${RESTORE_WORK}/conf" || return 1
	cp "${CONFIG_FILE}" "${RESTORE_WORK}/conf/config.xml" || return 1
	mkdir -p "${IMAGE_DIR}" || return 1
	if command -v genisoimage >/dev/null 2>&1; then
		genisoimage -quiet -o "${RESTORE_ISO}" -V OPNCONF -r -J "${RESTORE_WORK}" || return 1
	else
		mkisofs -quiet -o "${RESTORE_ISO}" -V OPNCONF -r -J "${RESTORE_WORK}" || return 1
	fi

	echo "main:: attach config ISO"
	qm set "${VMID}" --ide3 "${ISO_STORAGE}:iso/${iso_name},media=cdrom" || return 1

	# FreeBSD guests usually see the second CD as cd1.
	if ! qm guest exec "${VMID}" -- /bin/sh -c \
		'mkdir -p /conf /mnt/opnconf && \
		(mount_cd9660 /dev/cd1 /mnt/opnconf || mount -t cd9660 /dev/cd1 /mnt/opnconf) && \
		cp /mnt/opnconf/conf/config.xml /conf/config.xml.tmp && \
		mv /conf/config.xml.tmp /conf/config.xml && \
		umount /mnt/opnconf'; then
		echo "main:: guest-exec copy failed" >&2
		echo "main:: leave the ISO attached and use the console importer" >&2
		rm -rf "${RESTORE_WORK}"
		RESTORE_WORK=""
		# Keep RESTORE_ISO on disk and ide3 attached for the console importer.
		RESTORE_ISO=""
		trap - EXIT
		return 1
	fi

	qm set "${VMID}" --delete ide3 || true
	rm -f "${RESTORE_ISO}"
	RESTORE_ISO=""
	trap - EXIT
	rm -rf "${RESTORE_WORK}"
	RESTORE_WORK=""

	echo "main:: reboot guest"
	qm reboot "${VMID}" || return 1
	if ! wait_guest_agent; then
		echo "wait_guest_agent:: timed out waiting after reboot" >&2
		return 1
	fi
	echo "main:: guest agent ready"
	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
