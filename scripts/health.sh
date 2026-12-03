#!/usr/bin/env bash
#
# Run LXC profile health hooks for configured running guests.
#

source "${BASH_SOURCE%/*}/lib/proxmox/common.sh"

# Health-check every guest config under the blue-zone home.
#
# Side Effects:
# - Loads each guest config and may SSH to that guest's PVE_HOST
#
# Returns:
# - 0 when no configs exist, or every applicable check passes or skips
# - 1 when a present config fails to load or a running LXC guest fails health
run_health() {
	local home
	home="$(blue_zone_home)" || return 1
	local vmids=()
	local vmid
	while IFS= read -r vmid; do
		[[ -n "${vmid}" ]] || continue
		vmids+=("${vmid}")
	done < <(list_guest_config_vmids) || return 1

	if [[ "${#vmids[@]}" -eq 0 ]]; then
		echo "run_health:: no guest configs under ${home}/guests; skip"
		return 0
	fi

	for vmid in "${vmids[@]}"; do
		load_guest_config "${vmid}" || return 1
		if [[ "${GUEST_TYPE}" != "lxc" ]]; then
			echo "run_health:: VMID ${vmid} type ${GUEST_TYPE}; skip"
			continue
		fi
		guest_lxc_health || return 1
	done

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "health.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
