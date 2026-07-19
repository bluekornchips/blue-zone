#!/usr/bin/env bash
#
# Decode a base64-encoded script and execute it with the given arguments.
# Embedded inline over SSH as a single command.
#

set -euo pipefail
umask 077

script_base64="$1"
shift

temp="$(mktemp "${TMPDIR:-/tmp}/blue-zone-remote.XXXXXX")"
trap 'rm -f "${temp}"' EXIT
printf '%s' "${script_base64}" | base64 -d >"${temp}"
bash "${temp}" "$@"
