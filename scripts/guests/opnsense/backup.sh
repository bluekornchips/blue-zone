#!/usr/bin/env bash
#
# OPNsense backup provider: API download, validate, age encrypt, retain.
#

# Dry-run note for the opnsense backup provider.
backup_provider_opnsense_dry_run() {
	echo "run_backup:: dry-run; would download and age-encrypt OPNsense config.xml"

	return 0
}

# Download OPNsense config.xml via API, validate, encrypt, and stage it.
#
# Inputs:
# - $1: absolute staging root for this backup run
#
# Reads environment:
# - GUEST_VMID, BACKUPS_DIR, DEFAULT_OPNSENSE_BACKUP_RETENTION
# - OPNsense secrets from guests/<vmid>/opnsense/secrets.env
#
# Side Effects:
# - Writes encrypted config and meta.json under staging/opnsense/
# - Copies config.xml.age into the guest tree for rebuild restores
# - Records retention in meta.json for operator policy
#
# Returns:
# - 0 on success
# - 1 on missing secrets, tool failure, or API/encrypt failure
backup_provider_opnsense() {
	local staging_root="$1"
	local guest_root
	guest_root="$(guest_dir "${GUEST_VMID}")" || return 1
	local secrets="${guest_root}/opnsense/secrets.env"
	local target
	target="$(backup_config_path)" || return 1
	local retention
	retention="$(jq -er --argjson d "${DEFAULT_OPNSENSE_BACKUP_RETENTION}" \
		'(.retention // $d) | select(type == "number" and floor == .)' "${target}")" || return 1
	local include_rrd
	include_rrd="$(jq -er '(.include_rrd // false) | select(type == "boolean")' "${target}")" || return 1

	load_secrets_env "${secrets}" || return 1
	if [[ -z "${OPNSENSE_URL:-}" || -z "${OPNSENSE_API_KEY:-}" || -z "${OPNSENSE_API_SECRET:-}" ]]; then
		echo "backup_provider_opnsense:: OPNSENSE_URL, OPNSENSE_API_KEY, and OPNSENSE_API_SECRET are required" >&2
		return 1
	fi
	if [[ -z "${AGE_RECIPIENT:-}" ]]; then
		echo "backup_provider_opnsense:: AGE_RECIPIENT is required in opnsense/secrets.env" >&2
		return 1
	fi
	if ! command -v curl >/dev/null 2>&1; then
		echo "backup_provider_opnsense:: curl is required" >&2
		return 1
	fi
	if ! command -v age >/dev/null 2>&1; then
		echo "backup_provider_opnsense:: age is required" >&2
		return 1
	fi

	local dest_dir="${staging_root}/opnsense"
	mkdir -p "${dest_dir}" || return 1
	local plain="${dest_dir}/config.xml"
	local encrypted="${dest_dir}/config.xml.age"
	chmod 0700 "${dest_dir}" || return 1

	echo "backup_provider_opnsense:: download config from ${OPNSENSE_URL}"
	if ! curl -fsS -u "${OPNSENSE_API_KEY}:${OPNSENSE_API_SECRET}" \
		-o "${plain}" \
		"${OPNSENSE_URL%/}/api/core/backup/download/this"; then
		echo "backup_provider_opnsense:: API download failed" >&2
		return 1
	fi
	chmod 0600 "${plain}" || return 1
	if ! grep -Eq '<opnsense>|<OPNsense>' "${plain}"; then
		echo "backup_provider_opnsense:: downloaded file is not OPNsense XML" >&2
		return 1
	fi
	if [[ "${include_rrd}" != "true" ]] && grep -Eq '<rrddata>|<RRD>' "${plain}"; then
		echo "backup_provider_opnsense:: warning: RRD data present; prefer excluding it in OPNsense" >&2
	fi

	local checksum
	checksum="$(sha256sum "${plain}" | awk '{print $1}')" || return 1
	if ! age -r "${AGE_RECIPIENT}" -o "${encrypted}" "${plain}"; then
		echo "backup_provider_opnsense:: age encrypt failed" >&2
		return 1
	fi
	chmod 0600 "${encrypted}" || return 1
	rm -f "${plain}"

	# Keep a copy under the guest tree for rebuild restores.
	mkdir -p "${guest_root}/opnsense" || return 1
	cp "${encrypted}" "${guest_root}/opnsense/config.xml.age" || return 1
	chmod 0600 "${guest_root}/opnsense/config.xml.age" || return 1

	jq -n \
		--arg checksum "${checksum}" \
		--argjson retention "${retention}" \
		--argjson include_rrd "${include_rrd}" \
		--argjson suitable_for_full_restore true \
		'{
			checksum_sha256: $checksum,
			retention: $retention,
			include_rrd: $include_rrd,
			suitable_for_full_restore: $suitable_for_full_restore
		}' >"${dest_dir}/meta.json" || return 1

	return 0
}
