#!/usr/bin/env bash
#
# Central table of hardcoded defaults
#

# scripts/vm/debian/provision.sh
DEFAULT_IMAGE_RELEASE=20250316-2053
DEFAULT_IMAGE_NAME="debian-12-genericcloud-amd64-${DEFAULT_IMAGE_RELEASE}.qcow2"
DEFAULT_IMAGE_URL="https://cdimage.debian.org/images/cloud/bookworm/${DEFAULT_IMAGE_RELEASE}/${DEFAULT_IMAGE_NAME}"
DEFAULT_IMAGE_DIR=/var/lib/vz/template/iso
DEFAULT_SNIPPETS_DIR=/var/lib/vz/snippets
DEFAULT_SNIPPET_STORAGE=local
DEFAULT_TEMPLATE_NAME=blue-zone-debian-12-cloud
DEFAULT_DISK_GB=20
DEFAULT_WAIT_IP_SECONDS=600
DEFAULT_WAIT_IP_SLEEP=5

# scripts/vm/debian/provision.sh, scripts/vm.sh
DEFAULT_KVM=0

# scripts/vm.sh
DEFAULT_WAIT_SSH_SECONDS=600
DEFAULT_WAIT_SSH_SLEEP=10

# scripts/remote/docker.sh
DEFAULT_APT_KEYRINGS_DIR=/etc/apt/keyrings
DEFAULT_APT_SOURCES_DIR=/etc/apt/sources.list.d
DEFAULT_OS_RELEASE_FILE=/etc/os-release
DEFAULT_APT_LOCK_WAIT_SECONDS=180

# scripts/lib/config.sh
DEFAULT_STORAGE=local-lvm
DEFAULT_TEMPLATE=9000
DEFAULT_MEMORY_MB=4096
DEFAULT_CORES=2

# scripts/lib/services.sh
DEFAULT_SERVICE_STAGING_DIR=/opt/blue-zone/service
