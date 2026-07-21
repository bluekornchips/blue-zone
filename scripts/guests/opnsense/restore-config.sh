#!/usr/bin/env bash
#
# Decrypt and restore an age-encrypted OPNsense config.xml via qm guest agent.
#

# Decrypt guests/<vmid>/opnsense/config.xml.age and restore on the guest.
#
# Reads environment:
# - GUEST_VMID, PVE_HOST, AGE_IDENTITY, REPO_ROOT
#
# Side Effects:
# - Creates mode-0600 plaintext temps on workstation and Proxmox node
# - Uploads XML, runs scripts/remote/opnsense-restore.sh, removes temps
#
# Returns:
# - 0 on successful restore
# - 1 on missing inputs, decrypt, upload, or remote failure
restore_opnsense_config() {
	local guest_root
	guest_root="$(guest_dir "${GUEST_VMID}")" || return 1
	local encrypted="${guest_root}/opnsense/config.xml.age"
	local secrets="${guest_root}/opnsense/secrets.env"
	local identity="${AGE_IDENTITY:-}"
	local plaintext=""
	local remote_temp=""

	load_secrets_env "${secrets}" || return 1
	if [[ -n "${AGE_IDENTITY:-}" ]]; then
		identity="${AGE_IDENTITY}"
	fi
	if [[ ! -f "${encrypted}" ]]; then
		echo "restore_opnsense_config:: missing ${encrypted}" >&2
		return 1
	fi
	if [[ -z "${identity}" || ! -f "${identity}" ]]; then
		echo "restore_opnsense_config:: AGE_IDENTITY file is required" >&2
		return 1
	fi
	if ! command -v age >/dev/null 2>&1; then
		echo "restore_opnsense_config:: age is required" >&2
		return 1
	fi

	plaintext="$(mktemp "${TMPDIR:-/tmp}/blue-zone-opnsense.XXXXXX")" || return 1
	chmod 0600 "${plaintext}" || {
		rm -f "${plaintext}"
		return 1
	}

	if ! age -d -i "${identity}" -o "${plaintext}" "${encrypted}"; then
		echo "restore_opnsense_config:: age decrypt failed" >&2
		rm -f "${plaintext}"
		return 1
	fi
	if ! grep -Eq '<opnsense>|<OPNsense>' "${plaintext}"; then
		echo "restore_opnsense_config:: decrypted file is not OPNsense XML" >&2
		rm -f "${plaintext}"
		return 1
	fi

	remote_temp="$(pve_ssh 'mktemp /tmp/blue-zone-opnsense.XXXXXX')" || {
		rm -f "${plaintext}"
		return 1
	}
	remote_temp="$(printf '%s' "${remote_temp}" | tr -d '\r\n')"
	if [[ -z "${remote_temp}" || "${remote_temp}" != /* ]]; then
		echo "restore_opnsense_config:: unsafe remote temp path" >&2
		rm -f "${plaintext}"
		return 1
	fi

	if ! pve_write_file "${remote_temp}" "${plaintext}"; then
		echo "restore_opnsense_config:: failed to upload config" >&2
		rm -f "${plaintext}"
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
