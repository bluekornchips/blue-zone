#!/usr/bin/env bash
#
# Run health hooks for configured running LXC and OPNsense guests.
#

source "${BASH_SOURCE%/*}/lib/proxmox/common.sh"

# Health-check every guest config under the blue-zone home.
#
# Side Effects:
# - Loads each guest config and may SSH to that guest's PVE_HOST
#
# Returns:
# - 0 when no configs exist, or every applicable check passes or skips
# - 1 when a present config fails to load or a running guest fails health
run_health() {
	local home
	home="$(blue_zone_home)" || return 1
	local hosts=()
	local pve_host
	while IFS= read -r pve_host; do
		[[ -n "${pve_host}" ]] || continue
		hosts+=("${pve_host}")
	done < <(list_host_aliases) || return 1

	if [[ "${#hosts[@]}" -eq 0 ]]; then
		echo "run_health:: no host trees under ${home}/hosts; skip"
		return 0
	fi

	local found=0
	for pve_host in "${hosts[@]}"; do
		local vmids=()
		local vmid
		while IFS= read -r vmid; do
			[[ -n "${vmid}" ]] || continue
			vmids+=("${vmid}")
		done < <(list_guest_config_vmids "${pve_host}") || return 1

		for vmid in "${vmids[@]}"; do
			found=1
			load_guest_config "${pve_host}" "${vmid}" || return 1
			case "${GUEST_TYPE}" in
			lxc)
				guest_lxc_health || return 1
				;;
			opnsense)
				guest_opnsense_health || return 1
				;;
			*)
				echo "run_health:: ${pve_host} VMID ${vmid} type ${GUEST_TYPE}; skip"
				;;
			esac
		done
	done

	if [[ "${found}" -eq 0 ]]; then
		echo "run_health:: no guest configs under ${home}/hosts; skip"
		return 0
	fi

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	echo "health.sh:: library, source it, do not execute it directly" >&2
	exit 1
fi
