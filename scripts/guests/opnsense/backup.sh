#!/usr/bin/env bash
#
# OPNsense backup provider: API download, validate, age encrypt, retain.
#

# Dry-run note for the opnsense backup provider.
#
# Outputs:
# - Dry-run note on stdout
#
# Returns:
# - 0 always
backup_provider_opnsense_dry_run() {
	echo "run_backup:: dry-run; would download and age-encrypt OPNsense config.xml"

	return 0
}

# Run the OPNsense backup with plaintext kept in a private temp dir outside the staging tree.
#
# Inputs:
# - $1: absolute staging root for this backup run
#
# Side Effects:
# - Creates a 0700 temp dir under TMPDIR for the plaintext config and curl config
# - Removes that dir on return, EXIT, INT, or TERM
#
# Returns:
# - 0 on success
# - 1 on failure
backup_provider_opnsense() {
	local staging_root="$1"
	local plain_dir
	plain_dir="$(mktemp -d "${TMPDIR:-/tmp}/blue-zone-opnsense.XXXXXX")" || return 1
	# run_backup sets a RETURN trap, so this wrapper uses EXIT, INT, and TERM instead.
	trap 'rm -rf "${plain_dir}"' EXIT
	trap 'rm -rf "${plain_dir}"; exit 130' INT TERM
	local status=0
	backup_opnsense_stage "${staging_root}" "${plain_dir}" || status=$?
	rm -rf "${plain_dir}"
	trap - EXIT INT TERM

	return "${status}"
}

# Download OPNsense config.xml via API, validate, encrypt, and stage it.
#
# Inputs:
# - $1: absolute staging root for this backup run
# - $2: private 0700 dir for plaintext, owned and removed by backup_provider_opnsense
#
# Reads environment:
# - PVE_HOST, GUEST_VMID, DEFAULT_OPNSENSE_BACKUP_RETENTION
# - OPNsense secrets from the guest opnsense/secrets.env file
#
# Side Effects:
# - Writes encrypted config and meta.json under staging/opnsense/
# - Replaces the guest tree copy of config.xml.age for rebuild restores
# - Records retention in meta.json for operator policy
# - Writes API credentials to a 0600 curl config in the plaintext dir and removes it after the download
#
# Returns:
# - 0 on success
# - 1 on missing secrets, tool failure, or API/encrypt failure
backup_opnsense_stage() {
	local staging_root="$1"
	local plain_dir="$2"
	local guest_root
	guest_root="$(guest_dir "${PVE_HOST}" "${GUEST_VMID}")" || return 1
	local secrets="${guest_root}/opnsense/secrets.env"
	local target
	target="$(backup_config_path)" || return 1
	local retention
	retention="$(jq -er --argjson d "${DEFAULT_OPNSENSE_BACKUP_RETENTION}" \
		'(.retention // $d) | select(type == "number" and floor == .)' "${target}")" || return 1
	local include_rrd
	include_rrd="$(jq -r '(.include_rrd // false) | tostring' "${target}")" || return 1
	case "${include_rrd}" in
	true | false) ;;
	*)
		echo "backup_provider_opnsense:: include_rrd must be true or false" >&2
		return 1
		;;
	esac

	load_secrets_env "${secrets}" || return 1
	if [[ -z "${OPNSENSE_URL:-}" || -z "${OPNSENSE_API_KEY:-}" || -z "${OPNSENSE_API_SECRET:-}" ]]; then
		echo "backup_provider_opnsense:: OPNSENSE_URL, OPNSENSE_API_KEY, and OPNSENSE_API_SECRET are required" >&2
		return 1
	fi

	if [[ "${OPNSENSE_API_KEY}" == "CHANGEME" || "${OPNSENSE_API_SECRET}" == "CHANGEME" ]]; then
		echo "backup_provider_opnsense:: replace CHANGEME in opnsense/secrets.env" >&2
		return 1
	fi

	if [[ -z "${AGE_RECIPIENT:-}" ]]; then
		echo "backup_provider_opnsense:: AGE_RECIPIENT is required in opnsense/secrets.env" >&2
		return 1
	fi

	if [[ -n "${OPNSENSE_CACERT:-}" ]]; then
		validate_absolute_path "OPNSENSE_CACERT" "${OPNSENSE_CACERT}" || return 1
		if [[ ! -f "${OPNSENSE_CACERT}" ]]; then
			echo "backup_provider_opnsense:: OPNSENSE_CACERT file is missing" >&2
			return 1
		fi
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
	local plain="${plain_dir}/config.xml"
	local encrypted="${dest_dir}/config.xml.age"
	chmod 0700 "${dest_dir}" || return 1

	echo "backup_provider_opnsense:: download config from ${OPNSENSE_URL}"
	local curl_config
	curl_config="$(mktemp "${plain_dir}/curl.XXXXXX")" || return 1
	{
		printf 'user = "%s:%s"\n' "${OPNSENSE_API_KEY}" "${OPNSENSE_API_SECRET}"
		if [[ -n "${OPNSENSE_CACERT:-}" ]]; then
			printf 'cacert = "%s"\n' "${OPNSENSE_CACERT}"
		fi
	} >"${curl_config}" || {
		rm -f "${curl_config}"
		return 1
	}

	local curl_status=0
	curl -fsS -K "${curl_config}" \
		-o "${plain}" \
		"${OPNSENSE_URL%/}/api/core/backup/download/this" || curl_status=$?
	rm -f "${curl_config}"
	if [[ "${curl_status}" -ne 0 ]]; then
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
	checksum="$(sha256_file "${plain}")" || return 1
	if ! age -r "${AGE_RECIPIENT}" -o "${encrypted}" "${plain}"; then
		echo "backup_provider_opnsense:: age encrypt failed" >&2
		return 1
	fi

	chmod 0600 "${encrypted}" || return 1
	rm -f "${plain}"

	# Keep a copy under the guest tree for rebuild restores. The rename means an
	# interrupted copy never replaces the last complete config.xml.age.
	mkdir -p "${guest_root}/opnsense" || return 1
	local guest_copy
	guest_copy="$(mktemp "${guest_root}/opnsense/config.xml.age.XXXXXX")" || return 1
	if ! cp "${encrypted}" "${guest_copy}"; then
		rm -f "${guest_copy}"
		return 1
	fi
	mv -f "${guest_copy}" "${guest_root}/opnsense/config.xml.age" || {
		rm -f "${guest_copy}"
		return 1
	}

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
