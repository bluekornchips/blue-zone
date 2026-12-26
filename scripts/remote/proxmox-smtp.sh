#!/usr/bin/env bash
#
# Apply Proxmox built-in SMTP notification endpoints and matchers.
# Runs on the node via run-script. Sources SECRETS_FILE then deletes it.
#

# Checks that a named variable is set and not empty.
#
# Inputs:
# - $1: variable name
#
# Side Effects:
# - Writes a missing variable message to stderr
#
# Returns:
# - 0 when the variable is set
# - 1 otherwise
require_var() {
	local name="$1"

	if [[ -z "${!name:-}" ]]; then
		echo "proxmox-smtp:: ${name} is required" >&2
		return 1
	fi

	return 0
}

# Load SECRETS_FILE into the environment and remove the file.
#
# Reads environment:
# - SECRETS_FILE
#
# Side Effects:
# - Exports variables from SECRETS_FILE and removes SECRETS_FILE
#
# Returns:
# - 0 when SECRETS_FILE is loaded and removed
# - 1 otherwise
load_secrets() {
	if [[ -z "${SECRETS_FILE:-}" || ! -f "${SECRETS_FILE}" ]]; then
		echo "proxmox-smtp:: SECRETS_FILE is required" >&2
		return 1
	fi

	trap 'rm -f "${SECRETS_FILE}"' EXIT
	set -a
	# shellcheck disable=SC1090
	source "${SECRETS_FILE}" || {
		set +a
		echo "proxmox-smtp:: failed to load ${SECRETS_FILE}" >&2
		return 1
	}
	set +a
	rm -f "${SECRETS_FILE}"
	trap - EXIT

	return 0
}

# Checks that every SMTP secret variable is set.
#
# Returns:
# - 0 when every variable is set
# - 1 when a variable is missing
validate_secrets() {
	require_var SMTP_NAME || return 1
	require_var SMTP_SERVER || return 1
	require_var SMTP_PORT || return 1
	require_var SMTP_MODE || return 1
	require_var SMTP_FROM || return 1
	require_var SMTP_MAILTO || return 1
	require_var SMTP_PASSWORD || return 1
	require_var MATCHER_NAME || return 1

	if ! command -v jq >/dev/null 2>&1; then
		echo "proxmox-smtp:: jq is required" >&2
		return 1
	fi
	if ! command -v pvesh >/dev/null 2>&1; then
		echo "proxmox-smtp:: pvesh is required" >&2
		return 1
	fi

	return 0
}

# Create or update the SMTP endpoint and matcher with pvesh, then disable the stock default matcher.
#
# Side Effects:
# - Writes Proxmox notification endpoints and matchers through pvesh
#
# Returns:
# - 0 when every pvesh call succeeds
# - 1 when a pvesh call fails
apply_notifications() {
	# pvesh takes --password as an argument, so the value is visible in the process list during each call.
	local smtp_args=(
		--server "${SMTP_SERVER}"
		--port "${SMTP_PORT}"
		--mode "${SMTP_MODE}"
		--from-address "${SMTP_FROM}"
		--mailto "${SMTP_MAILTO}"
		--password "${SMTP_PASSWORD}"
	)

	if [[ -n "${SMTP_USERNAME:-}" ]]; then
		smtp_args+=(--username "${SMTP_USERNAME}")
	fi

	echo "proxmox-smtp:: ensure SMTP endpoint ${SMTP_NAME}"
	if pvesh get "/cluster/notifications/endpoints/smtp/${SMTP_NAME}" >/dev/null 2>&1; then
		pvesh set "/cluster/notifications/endpoints/smtp/${SMTP_NAME}" "${smtp_args[@]}" || return 1
	else
		pvesh create /cluster/notifications/endpoints/smtp \
			--name "${SMTP_NAME}" \
			"${smtp_args[@]}" || return 1
	fi

	local severity_args=()
	if [[ -n "${MATCH_SEVERITY:-}" && "${MATCH_SEVERITY}" != "[]" ]]; then
		local severity
		while IFS= read -r severity; do
			[[ -n "${severity}" ]] || continue
			severity_args+=(--match-severity "${severity}")
		done < <(printf '%s' "${MATCH_SEVERITY}" | jq -r '.[]')
	fi

	local field_args=()
	if [[ -n "${MATCH_FIELD:-}" && "${MATCH_FIELD}" != "[]" ]]; then
		local field
		while IFS= read -r field; do
			[[ -n "${field}" ]] || continue
			field_args+=(--match-field "${field}")
		done < <(printf '%s' "${MATCH_FIELD}" | jq -r '.[]')
	fi

	local matcher_args=(
		--target "${SMTP_NAME}"
		"${severity_args[@]}"
		"${field_args[@]}"
	)

	echo "proxmox-smtp:: ensure matcher ${MATCHER_NAME}"
	if pvesh get "/cluster/notifications/matchers/${MATCHER_NAME}" >/dev/null 2>&1; then
		pvesh set "/cluster/notifications/matchers/${MATCHER_NAME}" "${matcher_args[@]}" || return 1
	else
		pvesh create /cluster/notifications/matchers \
			--name "${MATCHER_NAME}" \
			"${matcher_args[@]}" || return 1
	fi

	if pvesh get /cluster/notifications/matchers/default-matcher >/dev/null 2>&1; then
		echo "proxmox-smtp:: disable stock default-matcher"
		pvesh set /cluster/notifications/matchers/default-matcher --disable 1 || return 1
	fi

	return 0
}

main() {
	if [[ "${EUID}" -ne 0 ]]; then
		echo "proxmox-smtp:: must run as root" >&2
		return 1
	fi

	load_secrets || return 1
	validate_secrets || return 1
	apply_notifications || return 1
	echo "proxmox-smtp:: ready"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
