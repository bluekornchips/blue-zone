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
