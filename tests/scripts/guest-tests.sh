#!/usr/bin/env bats

load ../helpers.sh
load ../mocks.sh

setup_file() {
	_setup_file "guest.sh"

	return 0
}

setup() {
	_setup
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	_install_ssh_keygen
	DRY_RUN="false"
	GUEST_TYPE="debian"
	PVE_HOST="test-pve"
	GUEST_VMID="100"
	GUEST_NAME="test-guest"
	GUEST_USER="test-user"
	GUEST_STORAGE="local-lvm"
	GUEST_TEMPLATE="9000"
	MEMORY_MB="2048"
	CORES="1"
	DATA_DISK=""
	WAIT_SSH_SECONDS=2
	WAIT_SSH_SLEEP=0
	export DRY_RUN GUEST_TYPE PVE_HOST GUEST_VMID GUEST_NAME GUEST_USER
	export GUEST_STORAGE GUEST_TEMPLATE MEMORY_MB CORES DATA_DISK
	export WAIT_SSH_SECONDS WAIT_SSH_SLEEP

	return 0
}

_run_guest() {
	_run_entry guest 100 "$@"

	return 0
}

@test "remote_provision_cmd:: passes required environment without local sudo" {
	KVM=0
	STATIC_IP="203.0.113.13/24"
	GATEWAY="203.0.113.1"
	export KVM STATIC_IP GATEWAY

	run remote_provision_cmd c2NyaXB0 100 test-guest AAAA 9000 local-lvm
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"base64 -d"* ]]
	[[ "${output}" == *"CIUSER=test-user"* ]]
	[[ "${output}" == *"STATIC_IP=203.0.113.13/24"* ]]
	[[ "${output}" != *"sudo"* ]]
}

@test "wait_guest_ssh:: succeeds after a working probe" {
	_install_ssh

	run wait_guest_ssh test-guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"ready after"* ]]
}

@test "wait_guest_ssh:: times out when probes never succeed" {
	WAIT_SSH_SECONDS=0
	WAIT_SSH_SLEEP=0
	export WAIT_SSH_SECONDS WAIT_SSH_SLEEP
	source /dev/stdin <<'EOF'
ssh() {
	return 1
}
EOF
	export -f ssh

	run wait_guest_ssh test-guest
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"timed out"* ]]
}

@test "wait_cloud_init:: succeeds once cloud-init reports done" {
	_install_ssh

	run wait_cloud_init test-guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"cloud-init status --wait"* ]]
}

@test "wait_cloud_init:: fails closed when cloud-init reports an error" {
	source /dev/stdin <<'EOF'
ssh() {
	return 1
}
EOF
	export -f ssh

	run wait_cloud_init test-guest
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cloud-init reported an error"* ]]
}

@test "reset_guest_known_hosts:: clears alias and HostName when absent" {
	_install_ssh_keygen

	run reset_guest_known_hosts test-guest
	[[ "${status}" -eq 0 ]]
}

@test "run_guest:: provisions over PVE SSH and waits for guest SSH" {
	write_mock_ssh_keys
	_install_ssh

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"provision finished for SSH alias test-guest"* ]]
	[[ "${output}" == *"wait_guest_ssh"* ]]
	[[ "${output}" == *"wait_cloud_init"* ]]
	[[ "${output}" == *"managed guest is ready as SSH alias test-guest"* ]]
}

@test "blue-zone guest:: destroy accepts only the configured VMID" {
	_run_guest --destroy 202 --dry-run
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown argument"* ]]
}

@test "blue-zone guest:: destroy dry-run shows safety checks" {
	_run_guest --destroy --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"verify marker, name, and non-template"* ]]
}

@test "blue-zone guest:: force dry-run destroys then provisions" {
	_run_guest --force --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"destroy_guest:: dry-run"* ]]
	[[ "${output}" == *"run_guest:: dry-run"* ]]
}
