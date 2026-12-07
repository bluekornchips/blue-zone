#!/usr/bin/env bash
#
# Restore OPNsense config.xml into a running guest.
# Streams the file through qm guest exec --pass-stdin, then reboots.
#

VMID="${1:-}"
CONFIG_FILE="${CONFIG_FILE:-${2:-}}"
WAIT_AGENT_SECONDS="${WAIT_AGENT_SECONDS:-600}"
WAIT_AGENT_SLEEP="${WAIT_AGENT_SLEEP:-5}"
# qm guest exec --pass-stdin accepts at most 1 MiB.
MAX_CONFIG_BYTES=1048576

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

# Runs a guest command with stdin from CONFIG_FILE and requires exitcode 0.
#
# Inputs:
# - $@: argv after qm guest exec <vmid>
#
# Returns:
# - 0 when the guest process exits 0
# - 1 when qm fails or the guest exitcode is non-zero
guest_exec_ok() {
	local exec_output=""
	local status=0

	exec_output="$(qm guest exec "${VMID}" "$@" <"${CONFIG_FILE}")" || status=$?
	if [[ "${status}" -ne 0 ]]; then
		printf '%s\n' "${exec_output}" >&2
		return 1
	fi
	if ! jq -er '.exited == 1 and .exitcode == 0' <<<"${exec_output}" >/dev/null; then
		printf '%s\n' "${exec_output}" >&2
		return 1
	fi

	return 0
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
	if ! command -v jq >/dev/null 2>&1; then
		echo "main:: jq is required" >&2
		return 1
	fi

	local size
	size="$(wc -c <"${CONFIG_FILE}" | tr -d '[:space:]')" || return 1
	if [[ ! "${size}" =~ ^[0-9]+$ ]] || ((size > MAX_CONFIG_BYTES)); then
		echo "main:: CONFIG_FILE must be at most ${MAX_CONFIG_BYTES} bytes" >&2
		return 1
	fi

	echo "main:: wait for qemu guest agent"
	if ! wait_guest_agent; then
		echo "wait_guest_agent:: guest agent did not become ready" >&2
		return 1
	fi

	echo "main:: install /conf/config.xml via guest agent"
	if ! guest_exec_ok --pass-stdin 1 -- /bin/sh -c \
		'umask 077 && mkdir -p /conf && cat >/conf/config.xml.tmp && mv /conf/config.xml.tmp /conf/config.xml'; then
		echo "main:: guest-exec copy failed" >&2
		return 1
	fi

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
