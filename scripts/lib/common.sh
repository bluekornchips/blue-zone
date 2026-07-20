#!/usr/bin/env bash
#
# Shared entrypoint that sources config and transport helpers and defines
# small CLI helpers used across scripts.
#

source "${BASH_SOURCE%/*}/config.sh"
source "${BASH_SOURCE%/*}/transport.sh"

require_commands() {
	local missing=()
	local cmd
	for cmd in "$@"; do
		if ! command -v "${cmd}" >/dev/null 2>&1; then
			missing+=("${cmd}")
		fi
	done

	if [[ "${#missing[@]}" -gt 0 ]]; then
		echo "require_commands:: missing dependencies: ${missing[*]}" >&2
		return 1
	fi

	return 0
}

dry_run_note() {
	local prefix="$1"
	local message="$2"

	if [[ "${DRY_RUN:-false}" != "true" ]]; then
		return 1
	fi
	echo "${prefix}:: dry-run; ${message}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "common.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
