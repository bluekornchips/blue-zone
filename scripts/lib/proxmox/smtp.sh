#!/usr/bin/env bash
#
# Proxmox built-in SMTP notification endpoints and matchers.
# Owns SMTP_* from ~/.config/blue-zone/hosts/<pve_alias>/proxmox/secrets.env and notifications.json.
#

# Write SMTP endpoint and matcher settings to a 0600 KEY=VAL temp file.
#
# Inputs:
# - $1: absolute path to notifications.json
#
# Reads environment:
# - SMTP_PASSWORD
# - SMTP_USERNAME
#
# Outputs:
# - Local temp file path on stdout
#
# Side Effects:
# - Creates the temp file, which the caller removes
#
# Returns:
# - 0 when the file is written
# - 1 on missing fields or write failure
proxmox_smtp_stage_secrets() {
	local notifications_path="$1"

	local smtp_name
	smtp_name="$(jq -er '.smtp.name | select(type == "string")' "${notifications_path}")" || return 1
	local smtp_server
	smtp_server="$(jq -er '.smtp.server | select(type == "string")' "${notifications_path}")" || return 1
	local smtp_port
	smtp_port="$(jq -er '.smtp.port | select(type == "number")' "${notifications_path}")" || return 1
	local smtp_mode
	smtp_mode="$(jq -er '.smtp.mode | select(type == "string")' "${notifications_path}")" || return 1
	local from_address
	from_address="$(jq -er '.smtp.from_address | select(type == "string")' "${notifications_path}")" || return 1
	local mailto
	mailto="$(jq -er '.smtp.mailto | select(type == "string")' "${notifications_path}")" || return 1
	local matcher_name
	matcher_name="$(jq -er '.matcher.name | select(type == "string")' "${notifications_path}")" || return 1
	local match_severity
	match_severity="$(jq -c '.matcher.match_severity // ["error","warning"]' "${notifications_path}")" || return 1
	local match_field
	match_field="$(jq -c '.matcher.match_field // []' "${notifications_path}")" || return 1

	local smtp_name_q
	smtp_name_q="$(printf '%q' "${smtp_name}")" || return 1
	local smtp_server_q
	smtp_server_q="$(printf '%q' "${smtp_server}")" || return 1
	local smtp_port_q
	smtp_port_q="$(printf '%q' "${smtp_port}")" || return 1
	local smtp_mode_q
	smtp_mode_q="$(printf '%q' "${smtp_mode}")" || return 1
	local smtp_from_q
	smtp_from_q="$(printf '%q' "${from_address}")" || return 1
	local smtp_mailto_q
	smtp_mailto_q="$(printf '%q' "${mailto}")" || return 1
	local smtp_username_q
	smtp_username_q="$(printf '%q' "${SMTP_USERNAME:-}")" || return 1
	local smtp_password_q
	smtp_password_q="$(printf '%q' "${SMTP_PASSWORD}")" || return 1
	local matcher_name_q
	matcher_name_q="$(printf '%q' "${matcher_name}")" || return 1
	local match_severity_q
	match_severity_q="$(printf '%q' "${match_severity}")" || return 1
	local match_field_q
	match_field_q="$(printf '%q' "${match_field}")" || return 1

	local local_secrets
	local_secrets="$(mktemp "${TMPDIR:-/tmp}/blue-zone-pve-smtp.XXXXXX")" || return 1
	chmod 0600 "${local_secrets}" || {
		rm -f "${local_secrets}"
		return 1
	}

	if ! cat >"${local_secrets}" <<EOF
SMTP_NAME=${smtp_name_q}
SMTP_SERVER=${smtp_server_q}
SMTP_PORT=${smtp_port_q}
SMTP_MODE=${smtp_mode_q}
SMTP_FROM=${smtp_from_q}
SMTP_MAILTO=${smtp_mailto_q}
SMTP_USERNAME=${smtp_username_q}
SMTP_PASSWORD=${smtp_password_q}
MATCHER_NAME=${matcher_name_q}
MATCH_SEVERITY=${match_severity_q}
MATCH_FIELD=${match_field_q}
EOF
	then
		rm -f "${local_secrets}"
		return 1
	fi

	printf '%s\n' "${local_secrets}"

	return 0
}

# Apply SMTP endpoint and matcher config on PVE_HOST via pvesh.
#
# Inputs:
# - $1: absolute path to notifications.json
#
# Reads environment:
# - PVE_HOST
# - SMTP_PASSWORD
# - SMTP_USERNAME
#
# Side Effects:
# - Stages SMTP settings in a 0600 temp file, uploads it to PVE_HOST, and removes the local copy
# - Runs proxmox-smtp.sh on PVE_HOST, which removes the uploaded file
#
# Returns:
# - 0 on success
# - 1 on validation or remote failure
proxmox_smtp_apply() {
	local notifications_path="$1"

	if [[ -z "${SMTP_PASSWORD:-}" || "${SMTP_PASSWORD}" == "CHANGEME" ]]; then
		echo "proxmox_smtp_apply:: set a real SMTP_PASSWORD in proxmox/secrets.env" >&2
		return 1
	fi

	local local_secrets
	local_secrets="$(proxmox_smtp_stage_secrets "${notifications_path}")" || return 1

	local remote_secrets
	remote_secrets="$(pve_upload_secrets "${local_secrets}")" || {
		rm -f "${local_secrets}"
		return 1
	}

	rm -f "${local_secrets}"

	echo "proxmox_smtp_apply:: apply SMTP endpoint and matcher on ${PVE_HOST}"
	if ! pve_run_remote_script \
		"${REPO_ROOT}/scripts/remote/proxmox-smtp.sh" \
		"${remote_secrets}"; then
		echo "proxmox_smtp_apply:: remote apply failed" >&2
		pve_remove_remote_secrets "${remote_secrets}"
		return 1
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "smtp.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
