#!/usr/bin/env bash
#
# Report Shodan's cached view of a public IP.
#

source "${BASH_SOURCE%/*}/../lib/config.sh"

SHODAN_API_URL="https://api.shodan.io"
PUBLIC_IP_URL="https://api.ipify.org"
WATCHED_PORTS=(22 80 443 33549)
SCAN_POLL_SECONDS=10
SCAN_MAX_POLLS=60

# Print the usage text for shodan-audit.sh.
#
# Outputs:
# - usage text on stdout
#
# Returns:
# - 0 always
usage() {
	cat <<EOF
Usage: $(basename "$0") [OPTIONS] [IP_ADDRESS]

Query Shodan's REST API for an IP and flag common management ports.
When IP_ADDRESS is omitted, the current public IPv4 address is detected.

Options:
  --scan       Request an active Shodan scan, then wait for completion
  -y, --yes    Skip the scan-credit confirmation
  -h, --help   Show this help

Environment:
  SHODAN_API_KEY  Shodan API key. When unset, the key is read from the
                  shodan/secrets.env file under the blue-zone home, which
                  must be mode 0600.

Examples:
  SHODAN_API_KEY='your-key' $(basename "$0")
  SHODAN_API_KEY='your-key' $(basename "$0") 203.0.113.10
  SHODAN_API_KEY='your-key' $(basename "$0") --scan 203.0.113.10

Without --scan, Shodan data is cached and may be hours or days old.
An active scan consumes one Shodan scan credit for one IP.
EOF

	return 0
}

# Checks that curl and jq are installed.
#
# Side Effects:
# - Writes a missing dependency message to stderr
#
# Returns:
# - 0 when both commands exist
# - 1 when a command is missing
check_dependencies() {
	local command_name
	for command_name in curl jq; do
		if ! command -v "${command_name}" >/dev/null 2>&1; then
			echo "check_dependencies:: ${command_name} is required" >&2
			return 1
		fi
	done

	return 0
}

# Load SHODAN_API_KEY from the blue-zone home when the environment lacks it.
#
# Reads environment:
# - SHODAN_API_KEY, BLUE_ZONE_HOME
#
# Side Effects:
# - Exports keys from the shodan/secrets.env file under the blue-zone home when SHODAN_API_KEY is unset
#
# Returns:
# - 0 when SHODAN_API_KEY is set to a real value
# - 1 when the key is missing, CHANGEME, or the secrets file is unsafe
validate_config() {
	if [[ -z "${SHODAN_API_KEY:-}" ]]; then
		local home
		home="$(blue_zone_home)" || return 1
		load_secrets_env "${home}/shodan/secrets.env" || return 1
	fi

	if [[ -z "${SHODAN_API_KEY:-}" || "${SHODAN_API_KEY}" == "CHANGEME" ]]; then
		echo "validate_config:: SHODAN_API_KEY is required and must not be CHANGEME" >&2
		return 1
	fi

	return 0
}

# Write SHODAN_API_KEY to a 0600 curl config so the key never appears on argv.
#
# Reads environment:
# - SHODAN_API_KEY
#
# Side Effects:
# - Sets SHODAN_KEY_CONFIG to a new temp file that the EXIT trap removes
#
# Returns:
# - 0 when the config is written
# - 1 when the temp file cannot be written
write_key_config() {
	SHODAN_KEY_CONFIG="$(mktemp "${TMPDIR:-/tmp}/blue-zone-shodan.XXXXXX")" || return 1
	chmod 0600 "${SHODAN_KEY_CONFIG}" || return 1
	printf 'data-urlencode = "key=%s"\n' "${SHODAN_API_KEY}" >"${SHODAN_KEY_CONFIG}" || return 1

	return 0
}

# Prints the public IPv4 address returned by PUBLIC_IP_URL.
#
# Outputs:
# - Public IPv4 address on stdout
#
# Returns:
# - 0 when the address is fetched
# - Nonzero when curl fails
detect_public_ip() {
	curl --fail --silent --show-error --ipv4 \
		--connect-timeout 5 \
		--max-time 10 \
		"${PUBLIC_IP_URL}"

	return $?
}

# Query a Shodan GET endpoint with the key from SHODAN_KEY_CONFIG.
#
# Inputs:
# - $1: endpoint path, for example /api-info
#
# Reads environment:
# - SHODAN_KEY_CONFIG
#
# Outputs:
# - response body on stdout
#
# Returns:
# - curl status
shodan_get() {
	local endpoint="$1"
	curl --silent --show-error \
		--connect-timeout 5 \
		--max-time 30 \
		--get \
		-K "${SHODAN_KEY_CONFIG}" \
		"${SHODAN_API_URL}${endpoint}"

	return $?
}

# Send a Shodan POST request with the key from SHODAN_KEY_CONFIG.
#
# Inputs:
# - $1: endpoint path
# - remaining args: extra curl arguments, such as --data-urlencode for the body
#
# Reads environment:
# - SHODAN_KEY_CONFIG
#
# Outputs:
# - response body on stdout
#
# Returns:
# - curl status
shodan_post() {
	local endpoint="$1"
	shift
	curl --silent --show-error \
		--connect-timeout 5 \
		--max-time 30 \
		--request POST \
		-K "${SHODAN_KEY_CONFIG}" \
		"$@" \
		"${SHODAN_API_URL}${endpoint}"

	return $?
}

# Checks that the Shodan API accepts the configured key.
#
# Returns:
# - 0 when the API info response has no error
# - 1 when the API returns an error
check_api_access() {
	local response
	response="$(shodan_get "/api-info")" || return 1

	if jq -e '.error' >/dev/null 2>&1 <<<"${response}"; then
		echo "check_api_access:: $(jq -r '.error' <<<"${response}")" >&2
		return 1
	fi

	jq -r '"API plan: \(.plan // "unknown") | query credits: \(.query_credits // "unknown") | scan credits: \(.scan_credits // "unknown")"' \
		<<<"${response}"

	return 0
}

# Asks the operator to confirm an active Shodan scan of one address.
#
# Inputs:
# - $1: IP address to scan
#
# Side Effects:
# - Prints the scan request and reads the operator answer
#
# Returns:
# - 0 when the operator confirms
# - 1 when the operator cancels
confirm_scan() {
	local ip_address="$1"
	cat <<EOF
Request an active Shodan scan of ${ip_address}.
This consumes one scan credit.
EOF

	local response=""
	read -r -p "Continue? [y/N] " response
	if [[ "${response}" != [yY] && "${response}" != [yY][eE][sS] ]]; then
		echo "confirm_scan:: scan cancelled"
		return 1
	fi

	return 0
}

# Requests an active Shodan scan of one address.
#
# Inputs:
# - $1: IP address to scan
#
# Outputs:
# - Scan ID on stdout
#
# Returns:
# - 0 when Shodan returns a scan ID
# - 1 when the request fails or no scan ID is returned
request_scan() {
	local ip_address="$1"
	local response
	response="$(shodan_post "/shodan/scan" --data-urlencode "ips=${ip_address}")" || return 1

	if jq -e '.error' >/dev/null 2>&1 <<<"${response}"; then
		echo "request_scan:: $(jq -r '.error' <<<"${response}")" >&2
		return 1
	fi

	local scan_id
	scan_id="$(jq -r '.id // empty' <<<"${response}")"
	if [[ -z "${scan_id}" ]]; then
		echo "request_scan:: Shodan returned no scan ID" >&2
		return 1
	fi

	echo "Scan requested: ${scan_id}" >&2
	echo "Scan credits left: $(jq -r '.credits_left // "unknown"' <<<"${response}")" >&2
	printf '%s\n' "${scan_id}"

	return 0
}

# Polls a Shodan scan until it is done or the poll limit is reached.
#
# Inputs:
# - $1: scan ID
#
# Outputs:
# - Scan status lines on stdout
#
# Returns:
# - 0 when the scan is done
# - 1 when the API fails, the status is unexpected, or polling runs out
wait_for_scan() {
	local scan_id="$1"
	local poll_count=0

	while ((poll_count < SCAN_MAX_POLLS)); do
		local response
		response="$(shodan_get "/shodan/scan/${scan_id}")" || return 1

		if jq -e '.error' >/dev/null 2>&1 <<<"${response}"; then
			echo "wait_for_scan:: $(jq -r '.error' <<<"${response}")" >&2
			return 1
		fi

		local status
		status="$(jq -r '.status // "UNKNOWN"' <<<"${response}")"
		echo "Scan status: ${status}"

		case "${status}" in
		DONE)
			return 0
			;;
		SUBMITTING | QUEUE | PROCESSING) ;;
		*)
			echo "wait_for_scan:: unexpected scan status: ${status}" >&2
			return 1
			;;
		esac

		poll_count=$((poll_count + 1))
		sleep "${SCAN_POLL_SECONDS}"
	done

	echo "wait_for_scan:: scan did not finish within $((SCAN_POLL_SECONDS * SCAN_MAX_POLLS)) seconds" >&2

	return 1
}

# Prints the Shodan host report for one address.
#
# Inputs:
# - $1: IP address
# - $2: true when a scan just completed, otherwise false
#
# Outputs:
# - Host report on stdout
#
# Returns:
# - 0 when the report is printed
# - 1 when the API returns an error
report_host() {
	local ip_address="$1"
	local completed_scan="${2:-false}"
	local response
	response="$(shodan_get "/shodan/host/${ip_address}")" || return 1

	if jq -e '.error' >/dev/null 2>&1 <<<"${response}"; then
		local error_message
		error_message="$(jq -r '.error' <<<"${response}")"
		if [[ "${completed_scan}" == "true" && "${error_message}" == "No information available for that IP." ]]; then
			cat <<EOF
IP: ${ip_address}
Observed services: none reported after the completed scan

No supported public service responded, or Shodan has not indexed the result yet.
Run this script without --scan later to check the cached record again.
EOF
			return 0
		fi

		echo "report_host:: ${error_message}" >&2
		return 1
	fi

	jq -r '
		"IP: \(.ip_str)",
		"Last Shodan update: \(.last_update // "unknown")",
		"ISP: \(.isp // "unknown")",
		"Organization: \(.org // "unknown")",
		"Observed ports: \((.ports // []) | sort | map(tostring) | join(", "))",
		"",
		"Observed services:",
		(
			(.data // [])
			| sort_by(.port)
			| if length == 0 then
				"  none"
			  else
				.[] | "  \(.transport // "tcp")/\(.port)  \(.product // ._shodan.module // "unknown")  \(.timestamp // "unknown")"
			  end
		)
	' <<<"${response}"

	echo
	echo "Watched ports:"
	local port
	for port in "${WATCHED_PORTS[@]}"; do
		if jq -e --argjson port "${port}" '(.ports // []) | index($port) != null' >/dev/null <<<"${response}"; then
			echo "  FOUND ${port}"
		else
			echo "  not observed ${port}"
		fi
	done

	return 0
}

main() {
	local scan_requested=false
	local assume_yes=false
	local ip_address=""

	while [[ "$#" -gt 0 ]]; do
		case "$1" in
		--scan)
			scan_requested=true
			;;
		-y | --yes)
			assume_yes=true
			;;
		-h | --help)
			usage
			return 0
			;;
		-*)
			echo "main:: unknown option: $1" >&2
			usage >&2
			return 1
			;;
		*)
			if [[ -n "${ip_address}" ]]; then
				echo "main:: expected zero or one IP address" >&2
				usage >&2
				return 1
			fi
			ip_address="$1"
			;;
		esac
		shift
	done

	check_dependencies || return 1
	validate_config || return 1
	write_key_config || return 1

	if [[ -z "${ip_address}" ]]; then
		ip_address="$(detect_public_ip)" || {
			echo "main:: could not detect public IPv4 address" >&2
			return 1
		}
	fi

	validate_ipv4 "${ip_address}" || return 1
	check_api_access || return 1

	if [[ "${scan_requested}" == "true" ]]; then
		if [[ "${assume_yes}" != "true" ]]; then
			confirm_scan "${ip_address}" || return 1
		fi

		local scan_id
		scan_id="$(request_scan "${ip_address}")" || return 1
		wait_for_scan "${scan_id}" || return 1
		echo "Scan is done. Shodan indexing may take a short time."
	fi

	report_host "${ip_address}" "${scan_requested}" || return 1

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	trap 'rm -f "${SHODAN_KEY_CONFIG:-}"' EXIT
	main "$@"
	exit $?
fi
