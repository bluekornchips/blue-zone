#!/usr/bin/env bash
#
# Shared LXC guest defaults.
#

DEFAULT_LXC_OSTEMPLATE=local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst
DEFAULT_LXC_ROOTFS_GB=8
DEFAULT_LXC_MEMORY_MB=1024
DEFAULT_LXC_CORES=1
# Host-side bind root for profile state. destroy never deletes these paths,
# so a recreated guest reuses the state it left behind.
DEFAULT_LXC_STATE_ROOT=/var/lib/blue-zone/guests
export DEFAULT_LXC_OSTEMPLATE DEFAULT_LXC_ROOTFS_GB DEFAULT_LXC_MEMORY_MB \
	DEFAULT_LXC_CORES DEFAULT_LXC_STATE_ROOT
