#!/usr/bin/env bash
#
# Shared entrypoint that sources config and transport helpers and defines
# small CLI helpers used across scripts.
#

source "${BASH_SOURCE%/*}/config.sh"
source "${BASH_SOURCE%/*}/transport.sh"

# Checks that each named command exists on PATH.
#
# Inputs:
# - $@: command names
#
# Side Effects:
# - Writes missing dependency names to stderr
#
# Returns:
# - 0 when every command exists
# - 1 when a command is missing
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

# Prints a dry-run note for one action when DRY_RUN is set.
#
# Inputs:
# - $1: function name prefix for the note
# - $2: description of the action
#
# Outputs:
# - Dry-run note on stdout when DRY_RUN is set
#
# Returns:
# - 0 when the note is printed
# - 1 when DRY_RUN is not set
dry_run_note() {
	local prefix="$1"
	local message="$2"

	if [[ "${DRY_RUN:-false}" != "true" ]]; then
		return 1
	fi
	echo "${prefix}:: dry-run; ${message}"

	return 0
}

# Print the SHA-256 digest of a file with sha256sum or shasum -a 256.
#
# Inputs:
# - $1: file path
#
# Outputs:
# - lowercase hex digest on stdout
#
# Returns:
# - 0 when the digest is printed
# - 1 when neither tool exists or hashing fails
sha256_file() {
	local file="$1"
	local digest
	if command -v sha256sum >/dev/null 2>&1; then
		digest="$(sha256sum "${file}")" || return 1
	elif command -v shasum >/dev/null 2>&1; then
		digest="$(shasum -a 256 "${file}")" || return 1
	else
		echo "sha256_file:: sha256sum or shasum is required" >&2
		return 1
	fi

	printf '%s\n' "${digest%% *}"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "common.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
