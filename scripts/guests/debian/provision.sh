#!/usr/bin/env bash
#
# Thin entry for Debian guest provision on a Proxmox node.
# Remote runs receive prior modules via cat bundle from the workstation.
#

VMID="${1:-}"
NAME="${2:-}"
PUBKEY_BASE64="${3:-}"
TEMPLATE_ID="${4:-}"
STORAGE="${5:-}"
KVM="${KVM:-${DEFAULT_KVM}}"
MEMORY_MB="${MEMORY_MB:-}"
CORES="${CORES:-}"
DATA_DISK="${DATA_DISK:-}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
CIUSER="${CIUSER:-}"

IMAGE_RELEASE="${IMAGE_RELEASE:-${DEFAULT_IMAGE_RELEASE}}"
IMAGE_DIR="${IMAGE_DIR:-${DEFAULT_IMAGE_DIR}}"
SNIPPETS_DIR="${SNIPPETS_DIR:-${DEFAULT_SNIPPETS_DIR}}"
SNIPPET_STORAGE="${SNIPPET_STORAGE:-${DEFAULT_SNIPPET_STORAGE}}"
TEMPLATE_NAME="${TEMPLATE_NAME:-${DEFAULT_TEMPLATE_NAME}}"
DISK_GB="${DISK_GB:-${DEFAULT_DISK_GB}}"
TEMPLATE_MEMORY_MB="${TEMPLATE_MEMORY_MB:-${DEFAULT_TEMPLATE_MEMORY_MB}}"
TEMPLATE_CORES="${TEMPLATE_CORES:-${DEFAULT_TEMPLATE_CORES}}"
WAIT_IP_SECONDS="${WAIT_IP_SECONDS:-${DEFAULT_WAIT_IP_SECONDS}}"
WAIT_IP_SLEEP="${WAIT_IP_SLEEP:-${DEFAULT_WAIT_IP_SLEEP}}"

IMAGE_NAME="debian-12-genericcloud-amd64-${IMAGE_RELEASE}.qcow2"
IMAGE_URL="${IMAGE_URL:-${DEFAULT_IMAGE_URL}}"
SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE:-${IMAGE_DIR}/${IMAGE_NAME}}"
IMAGE_FILE="${IMAGE_FILE:-${IMAGE_DIR}/blue-zone-${IMAGE_NAME}}"
IMAGE_MARKER="${IMAGE_FILE}.agent-baked"
SNIPPET_NAME="blue-zone-vendor-${VMID}.yaml"

TEMPLATE_EXISTS="false"
GUEST_EXISTS="false"
TEMPLATE_CONFIG=""
GUEST_CONFIG=""
VM_CONFIG_RESULT=""
DATA_DISK_RESOLVED=""
DATA_DISK_UUID=""
EXPECTED_SSH_KEY=""
PUBKEY_FILE=""
SOURCE_PARTIAL=""

main() {
	validate_inputs || return 1
	require_preflight_commands || return 1
	prepare_public_key || return 1
	preflight_all || return 1
	ensure_template || return 1
	ensure_guest || return 1
	wait_ip

	return $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	trap cleanup_on_exit EXIT
	main "$@"
fi
