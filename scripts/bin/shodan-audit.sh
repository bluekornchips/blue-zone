#!/usr/bin/env bash
#
# Report Shodan's cached view of a public IP.
#

SHODAN_API_URL="https://api.shodan.io"
PUBLIC_IP_URL="https://api.ipify.org"
WATCHED_PORTS=(22 80 443 33549)
SCAN_POLL_SECONDS=10
SCAN_MAX_POLLS=60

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
  SHODAN_API_KEY  Required Shodan API key

Examples:
  SHODAN_API_KEY='your-key' $(basename "$0")
  SHODAN_API_KEY='your-key' $(basename "$0") 142.181.1.94
  SHODAN_API_KEY='your-key' $(basename "$0") --scan 142.181.1.94

Without --scan, Shodan data is cached and may be hours or days old.
An active scan consumes one Shodan scan credit for one IP.
EOF

	return 0
}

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

validate_config() {
	if [[ -z "${SHODAN_API_KEY:-}" ]]; then
		echo "validate_config:: SHODAN_API_KEY is required" >&2
		return 1
	fi

	return 0
}

detect_public_ip() {
	curl --fail --silent --show-error --ipv4 \
		--connect-timeout 5 \
		--max-time 10 \
		"${PUBLIC_IP_URL}"
}

validate_ipv4() {
	local ip_address="$1"
	local octets=()
	IFS='.' read -r -a octets <<<"${ip_address}"

	if [[ "${#octets[@]}" -ne 4 ]]; then
		echo "validate_ipv4:: invalid IPv4 address: ${ip_address}" >&2
		return 1
	fi

	local octet
	for octet in "${octets[@]}"; do
		if [[ ! "${octet}" =~ ^(0|[1-9][0-9]*)$ ]] || ((octet < 0 || octet > 255)); then
			echo "validate_ipv4:: invalid IPv4 address: ${ip_address}" >&2
			return 1
		fi
	done

	return 0
}

shodan_get() {
	local endpoint="$1"
	curl --silent --show-error \
		--connect-timeout 5 \
		--max-time 30 \
		--get \
		--data-urlencode "key=${SHODAN_API_KEY}" \
		"${SHODAN_API_URL}${endpoint}"
}

shodan_post() {
	local endpoint="$1"
	shift
	curl --silent --show-error \
		--connect-timeout 5 \
		--max-time 30 \
		--request POST \
		--data-urlencode "key=${SHODAN_API_KEY}" \
		"$@" \
		"${SHODAN_API_URL}${endpoint}"
}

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

confirm_scan() {
	local ip_address="$1"
	cat <<EOF
Request an active Shodan scan of ${ip_address}.
This consumes one scan credit.
EOF

	local response
	read -r -p "Continue? [y/N] " response
	if [[ "${response}" != [yY] && "${response}" != [yY][eE][sS] ]]; then
		echo "confirm_scan:: scan cancelled"
		return 1
	fi

	return 0
}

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
		SUBMITTING | QUEUE | PROCESSING)
			;;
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
	main "$@"
	exit $?
fi
