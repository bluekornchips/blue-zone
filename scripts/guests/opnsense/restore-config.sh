#!/usr/bin/env bash
#
# Decrypt and restore an age-encrypted OPNsense config.xml via qm guest agent.
#

# Decrypt the guest opnsense/config.xml.age file and restore it on the guest.
#
# Reads environment:
# - GUEST_VMID, PVE_HOST, REPO_ROOT
# - AGE_IDENTITY, optional; defaults to keys/age.txt under the blue-zone home
#
# Side Effects:
# - Creates a mode-0600 plaintext temp on the workstation, removed on return, EXIT, INT, or TERM
# - Uploads XML and runs scripts/remote/opnsense-restore.sh, then removes the remote temp
#
# Returns:
# - 0 on successful restore
# - 1 on missing or unsafe inputs, decrypt, upload, or remote failure
restore_opnsense_config() {
	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")" || return 1
	local encrypted="${guest_root}/opnsense/config.xml.age"
	local secrets="${guest_root}/opnsense/secrets.env"
	local home
	home="$(blue_zone_home)" || return 1
	local plaintext=""
	local remote_temp=""

	load_secrets_env "${secrets}" || return 1
	local identity="${AGE_IDENTITY:-${home}/keys/age.txt}"
	if [[ ! -f "${encrypted}" ]]; then
		echo "restore_opnsense_config:: missing ${encrypted}" >&2
		return 1
	fi

	if [[ ! -f "${identity}" ]]; then
		echo "restore_opnsense_config:: age identity missing at ${identity}" >&2
		return 1
	fi

	if [[ -z "$(find "${identity}" -maxdepth 0 -perm 600)" ]]; then
		echo "restore_opnsense_config:: age identity at ${identity} must be mode 0600" >&2
		return 1
	fi

	if ! command -v age >/dev/null 2>&1; then
		echo "restore_opnsense_config:: age is required" >&2
		return 1
	fi

	plaintext="$(mktemp "${TMPDIR:-/tmp}/blue-zone-opnsense.XXXXXX")" || return 1
	trap 'rm -f "${plaintext}"; trap - EXIT INT TERM RETURN' RETURN
	trap 'rm -f "${plaintext}"; exit 130' INT TERM
	trap 'rm -f "${plaintext}"' EXIT

	if ! age -d -i "${identity}" -o "${plaintext}" "${encrypted}"; then
		echo "restore_opnsense_config:: age decrypt failed" >&2
		return 1
	fi

	if ! grep -Eq '<opnsense>|<OPNsense>' "${plaintext}"; then
		echo "restore_opnsense_config:: decrypted file is not OPNsense XML" >&2
		return 1
	fi

	remote_temp="$(pve_ssh 'mktemp /tmp/blue-zone-opnsense.XXXXXX')" || return 1

	remote_temp="$(printf '%s' "${remote_temp}" | tr -d '\r\n')"
	if [[ -z "${remote_temp}" || "${remote_temp}" != /* ]]; then
		echo "restore_opnsense_config:: unsafe remote temp path" >&2
		return 1
	fi

	if ! pve_write_file "${remote_temp}" "${plaintext}"; then
		echo "restore_opnsense_config:: failed to upload config" >&2
		pve_remove_remote_secrets "${remote_temp}"
		return 1
	fi

	rm -f "${plaintext}"

	echo "restore_opnsense_config:: restore config on ${PVE_HOST}"
	if ! pve_run_remote_files \
		--env "CONFIG_FILE=${remote_temp}" \
		"${REPO_ROOT}/scripts/remote/opnsense-restore.sh" \
		-- \
		"${GUEST_VMID}"; then
		echo "restore_opnsense_config:: remote restore failed" >&2
		pve_remove_remote_secrets "${remote_temp}"
		return 1
	fi

	pve_remove_remote_secrets "${remote_temp}"
	echo "restore_opnsense_config:: complete"

	return 0
}
