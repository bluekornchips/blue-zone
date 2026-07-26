#!/usr/bin/env bats

load ../../helpers.sh

setup_file() {
	_setup_file

	return 0
}

setup() {
	source "${REPO_ROOT}/scripts/lib/validate.sh"

	return 0
}

@test "validate_vmid:: accepts range and rejects leading zeros" {
	run validate_vmid 100
	[[ "${status}" -eq 0 ]]

	run validate_vmid 0100
	[[ "${status}" -eq 1 ]]
}

@test "validate_positive_int:: uses base 10 and rejects leading zeros" {
	run validate_positive_int memory 4096 512 8192
	[[ "${status}" -eq 0 ]]

	run validate_positive_int memory 0512 512 8192
	[[ "${status}" -eq 1 ]]
}

@test "validate_ipv4:: validates every octet" {
	run validate_ipv4 203.0.113.25
	[[ "${status}" -eq 0 ]]

	run validate_ipv4 203.0.113.256
	[[ "${status}" -eq 1 ]]

	run validate_ipv4 203.00.113.25
	[[ "${status}" -eq 1 ]]
}

@test "validate_cidr:: validates address and prefix" {
	run validate_cidr 203.0.113.25/24
	[[ "${status}" -eq 0 ]]

	run validate_cidr 203.0.113.25/33
	[[ "${status}" -eq 1 ]]

	run validate_cidr 203.0.113.25/024
	[[ "${status}" -eq 1 ]]
}

@test "validate_storage_name:: applies a strict character allowlist" {
	run validate_storage_name local-lvm
	[[ "${status}" -eq 0 ]]

	run validate_storage_name "../storage"
	[[ "${status}" -eq 1 ]]

	run validate_storage_name "storage,name"
	[[ "${status}" -eq 1 ]]
}

@test "validate_data_disk_path:: rejects traversal, commas, and controls" {
	run validate_data_disk_path /dev/disk/by-id/mock-disk
	[[ "${status}" -eq 0 ]]

	run validate_data_disk_path /dev/disk/../sdb
	[[ "${status}" -eq 1 ]]

	run validate_data_disk_path "/dev/sdb,backup=1"
	[[ "${status}" -eq 1 ]]

	run validate_data_disk_path $'/dev/sdb\nnext'
	[[ "${status}" -eq 1 ]]
}

@test "validate_absolute_path:: rejects relative and parent paths" {
	run validate_absolute_path example /opt/blue-zone
	[[ "${status}" -eq 0 ]]

	run validate_absolute_path example opt/blue-zone
	[[ "${status}" -eq 1 ]]

	run validate_absolute_path example /opt/../etc
	[[ "${status}" -eq 1 ]]
}

@test "validate_lxc_profile:: accepts lmstudio and tailscale only" {
	run validate_lxc_profile "lmstudio"
	[[ "${status}" -eq 0 ]]

	run validate_lxc_profile "tailscale"
	[[ "${status}" -eq 0 ]]

	run validate_lxc_profile "frigate"
	[[ "${status}" -eq 1 ]]
}

@test "validate_lxc_state_path:: requires guest-scoped absolute path" {
	run validate_lxc_state_path 102 "/var/lib/blue-zone/guests/102/lmstudio"
	[[ "${status}" -eq 0 ]]

	run validate_lxc_state_path 102 "/var/lib/blue-zone/guests/101/lmstudio"
	[[ "${status}" -eq 1 ]]

	run validate_lxc_state_path 102 "/var/lib/blue-zone/guests/102/../101/lmstudio"
	[[ "${status}" -eq 1 ]]
}

@test "validate_ostemplate:: accepts storage:vztmpl path" {
	run validate_ostemplate "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
	[[ "${status}" -eq 0 ]]

	run validate_ostemplate "local:vztmpl/../etc/passwd"
	[[ "${status}" -eq 1 ]]

	run validate_ostemplate ""
	[[ "${status}" -eq 1 ]]
}

@test "validate_startup_order:: accepts order forms" {
	run validate_startup_order "order=1"
	[[ "${status}" -eq 0 ]]

	run validate_startup_order "order=1,up=30"
	[[ "${status}" -eq 0 ]]

	run validate_startup_order "bad"
	[[ "${status}" -eq 1 ]]
}

@test "csv_contains:: matches whole entries only" {
	run csv_contains "exit,frigate" "exit"
	[[ "${status}" -eq 0 ]]

	run csv_contains "exit,frigate" "frigate"
	[[ "${status}" -eq 0 ]]

	run csv_contains "exit,frigate" "exi"
	[[ "${status}" -eq 1 ]]

	run csv_contains "" "exit"
	[[ "${status}" -eq 1 ]]
}

@test "validate_tailscale_services:: accepts exit and frigate without duplicates" {
	run validate_tailscale_services "exit"
	[[ "${status}" -eq 0 ]]

	run validate_tailscale_services "frigate"
	[[ "${status}" -eq 0 ]]

	run validate_tailscale_services "exit,frigate"
	[[ "${status}" -eq 0 ]]
}

@test "validate_tailscale_services:: rejects empty unknown and duplicates" {
	run validate_tailscale_services ""
	[[ "${status}" -eq 1 ]]

	run validate_tailscale_services "serve"
	[[ "${status}" -eq 1 ]]

	run validate_tailscale_services "exit,exit"
	[[ "${status}" -eq 1 ]]
}

@test "ipv4_network_cidr:: derives network from host CIDR" {
	run ipv4_network_cidr "203.0.113.51/24"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "203.0.113.0/24" ]]

	run ipv4_network_cidr "10.0.0.7/8"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "10.0.0.0/8" ]]

	run ipv4_network_cidr "not-a-cidr"
	[[ "${status}" -eq 1 ]]
}
