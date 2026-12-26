#!/usr/bin/env bats

setup_file() {
	load ../helpers.sh
	_setup_file guest.sh

	return 0
}

setup() {
	load ../helpers.sh
	load ../mocks.sh
	_setup
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	_install_ssh
	_install_ssh_keygen
	DRY_RUN="false"
	GUEST_TYPE="debian"
	PVE_HOST="test-pve"
	GUEST_VMID="100"
	GUEST_NAME="test-guest"
	GUEST_USER="root"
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
	_run_entry guest test-pve 100 "$@"

	return 0
}

@test "guest_provision_env:: includes required Debian environment" {
	KVM=0
	STATIC_IP="203.0.113.13/24"
	GATEWAY="203.0.113.1"
	export KVM STATIC_IP GATEWAY

	guest_provision_env
	local joined
	joined="$(printf '%s\n' "${GUEST_PROVISION_ENV[@]}")"
	[[ "${joined}" == *"PUBKEY_BASE64="* ]]
	[[ "${joined}" == *"DATA_DISK="* ]]
	[[ "${joined}" == *"KVM=0"* ]]
	[[ "${joined}" == *"STATIC_IP=203.0.113.13/24"* ]]
}

@test "guest_provision_env:: LXC has root key" {
	GUEST_TYPE="lxc"
	LXC_PROFILE="tailscale"
	LXC_BRIDGE="vmbr0"
	LXC_OSTEMPLATE="local:vztmpl/debian.tar.zst"
	LXC_STATE_PATH="/var/lib/blue-zone/guests/100/tailscale"
	LXC_ROOTFS_GB="4"

	guest_provision_env
	local joined
	joined="$(printf '%s\n' "${GUEST_PROVISION_ENV[@]}")"
	[[ "${joined}" == *"PUBKEY_BASE64="* ]]
	[[ "${joined}" != *"DATA_DISK="* ]]
	[[ "${joined}" != *"KVM="* ]]
}

@test "guest_lxc_provision_files:: bundles only the selected profile module" {
	GUEST_TYPE="lxc"
	LXC_PROFILE="mullvad"
	guest_provision_files
	local joined
	joined="$(printf '%s\n' "${GUEST_PROVISION_FILES[@]}")"
	[[ "${joined}" == *"/scripts/guests/lxc/tailscale.sh"* ]]
	[[ "${joined}" == *"/scripts/guests/lxc/mullvad.sh"* ]]
	[[ "${joined}" != *"/scripts/guests/lxc/lmstudio.sh"* ]]
	[[ "${joined}" == *"/scripts/guests/lxc/provision.sh"* ]]
}

@test "guest_lxc_provision_files:: keeps Tailscale profile standalone" {
	GUEST_TYPE="lxc"
	LXC_PROFILE="tailscale"
	GUEST_PROVISION_FILES=()
	guest_provision_files
	local joined
	joined="$(printf '%s\n' "${GUEST_PROVISION_FILES[@]}")"
	[[ "${joined}" == *"/scripts/guests/lxc/tailscale.sh"* ]]
	[[ "${joined}" != *"/scripts/guests/lxc/mullvad.sh"* ]]
}

@test "guest_lxc_provision_files:: bundles webhost without tailscale" {
	GUEST_TYPE="lxc"
	LXC_PROFILE="webhost"
	GUEST_PROVISION_FILES=()
	guest_provision_files
	local joined
	joined="$(printf '%s\n' "${GUEST_PROVISION_FILES[@]}")"
	[[ "${joined}" == *"/scripts/guests/lxc/webhost.sh"* ]]
	[[ "${joined}" != *"/scripts/guests/lxc/tailscale.sh"* ]]
	[[ "${joined}" != *"/scripts/guests/lxc/mullvad.sh"* ]]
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

@test "guest_lxc_post_provision:: waits for SSH and prints the connect hint" {
	_install_ssh
	_install_ssh_keygen

	run guest_lxc_post_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"wait_guest_ssh"* ]]
	[[ "${output}" == *"managed LXC guest is ready as SSH alias test-guest"* ]]
	[[ "${output}" != *"cloud-init"* ]]
	[[ "${output}" == *"connect with ssh -F ${BLUE_ZONE_HOME}/ssh/config -i "* ]]
	[[ "${output}" == *"root@test-guest"* ]]
}

@test "guest_ssh_hint:: names the derived config and the shared lab key" {
	local key_path
	key_path="$(ssh_key_path)"

	run guest_ssh_hint
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "run_guest:: connect with ssh -F ${BLUE_ZONE_HOME}/ssh/config -i ${key_path} root@test-guest" ]]
}

@test "guest_wait_ssh_ready:: waits, then prints the hint" {
	_install_ssh
	_install_ssh_keygen
	local key_path
	key_path="$(ssh_key_path)"

	run guest_wait_ssh_ready test-guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"wait_guest_ssh"* ]]
	[[ "${output}" == *"ready after"* ]]
	[[ "${output}" == *"connect with ssh -F ${BLUE_ZONE_HOME}/ssh/config -i ${key_path} root@test-guest"* ]]
}

@test "guest_upload_provision_secrets:: stages each secret as a literal KEY=VAL line" {
	GUEST_PROVISION_SECRETS=("TS_AUTHKEY=tskey-secret" "SYNCTHING_GUI_PASSWORD=two words")
	pve_upload_secrets() {
		cp "$1" "${BATS_TEST_TMPDIR}/staged.env"
		printf '/tmp/blue-zone-pve-secrets.TEST'

		return 0
	}

	run guest_upload_provision_secrets
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "/tmp/blue-zone-pve-secrets.TEST" ]]
	grep -Fxq 'TS_AUTHKEY=tskey-secret' "${BATS_TEST_TMPDIR}/staged.env"
	grep -Fxq 'SYNCTHING_GUI_PASSWORD=two words' "${BATS_TEST_TMPDIR}/staged.env"
}

@test "guest_lxc_power:: maps actions to pct verbs over PVE SSH" {
	pve_ssh() {
		printf '%s\n' "$1" >>"${BATS_TEST_TMPDIR}/pve-cmds"

		return 0
	}
	pve_run_remote_files() {
		return 0
	}

	guest_lxc_power start
	guest_lxc_power stop
	guest_lxc_power restart
	[[ "$(cat "${BATS_TEST_TMPDIR}/pve-cmds")" == "$(printf 'pct start 100\npct stop 100\npct reboot 100')" ]]
}

@test "guest_lxc_power:: refuses power when ownership check fails" {
	pve_ssh() {
		printf '%s\n' "$1" >>"${BATS_TEST_TMPDIR}/pve-cmds"

		return 0
	}
	pve_run_remote_files() {
		return 1
	}

	run guest_lxc_power stop
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"ownership check failed"* ]]
	[[ ! -f "${BATS_TEST_TMPDIR}/pve-cmds" ]]
}

@test "guest_lxc_power:: rejects an unsupported action" {
	run guest_lxc_power resume
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsupported action 'resume'"* ]]
}

@test "guest_lxc_power:: dry-run leaves the node alone" {
	DRY_RUN="true"
	export DRY_RUN
	pve_ssh() {
		: >"${BATS_TEST_TMPDIR}/pve-cmds"

		return 0
	}

	run guest_lxc_power stop
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"dry-run; would run pct stop"* ]]
	[[ ! -f "${BATS_TEST_TMPDIR}/pve-cmds" ]]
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
	_install_ssh

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"provision finished for SSH alias test-guest"* ]]
	[[ "${output}" == *"wait_guest_ssh"* ]]
	[[ "${output}" == *"wait_cloud_init"* ]]
	[[ "${output}" == *"managed guest is ready as SSH alias test-guest"* ]]
}

@test "blue-zone guest:: destroy accepts only the configured VMID" {
	_run_guest destroy 202 --dry-run
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown argument"* ]]
}

@test "blue-zone guest:: destroy dry-run shows safety checks" {
	_run_guest destroy --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"verify marker, name, and non-template"* ]]
}

@test "blue-zone guest:: force dry-run destroys then provisions" {
	_run_guest --force --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"destroy_guest:: dry-run"* ]]
	[[ "${output}" == *"ignore name"* ]]
	[[ "${output}" == *"run_guest:: dry-run"* ]]
}

@test "blue-zone guest:: start rejects a type without a power hook" {
	_run_guest start
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"start is supported for lxc guests only"* ]]
}

@test "blue-zone guest:: start cannot combine with --force" {
	_run_guest start --force
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cannot combine 'start' and '--force'"* ]]
}

@test "blue-zone guest:: start dry-run reports the pct verb for LXC" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale"
}
EOF

	_run_guest start --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"would run pct start for configured VMID 100"* ]]
}

@test "guest_opnsense_force_preflight:: requires an encrypted config backup" {
	GUEST_TYPE="opnsense"
	GUEST_VMID="200"
	export GUEST_TYPE GUEST_VMID

	run guest_force_preflight
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"config.xml.age"* ]]

	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/200/opnsense"
	: >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/200/opnsense/config.xml.age"

	run guest_force_preflight
	[[ "${status}" -eq 0 ]]
}

@test "run_guest:: dry-run reports LXC profile and bind state" {
	DRY_RUN="true"
	GUEST_TYPE="lxc"
	LXC_PROFILE="lmstudio"
	LXC_BRIDGE="vmbr0"
	LXC_STATE_PATH="/var/lib/blue-zone/guests/102/lmstudio"
	LXC_OSTEMPLATE="local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
	LXC_ROOTFS_GB="8"
	export DRY_RUN GUEST_TYPE LXC_PROFILE LXC_BRIDGE LXC_STATE_PATH
	export LXC_OSTEMPLATE LXC_ROOTFS_GB

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"profile lmstudio"* ]]
	[[ "${output}" == *"persistent state /var/lib/blue-zone/guests/102/lmstudio"* ]]
}

@test "run_guest:: dry-run reports syncthing profile and bind state" {
	DRY_RUN="true"
	GUEST_TYPE="lxc"
	LXC_PROFILE="syncthing"
	LXC_BRIDGE="vmbr0"
	LXC_STATE_PATH="/var/lib/blue-zone/guests/103/syncthing"
	LXC_OSTEMPLATE="local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
	LXC_ROOTFS_GB="4"
	export DRY_RUN GUEST_TYPE LXC_PROFILE LXC_BRIDGE LXC_STATE_PATH
	export LXC_OSTEMPLATE LXC_ROOTFS_GB

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"profile syncthing"* ]]
	[[ "${output}" == *"persistent state /var/lib/blue-zone/guests/103/syncthing"* ]]
}

@test "run_guest:: dry-run reports webhost profile and bind state" {
	DRY_RUN="true"
	GUEST_TYPE="lxc"
	LXC_PROFILE="webhost"
	LXC_BRIDGE="vmbr0"
	LXC_STATE_PATH="/var/lib/blue-zone/guests/105/webhost"
	LXC_OSTEMPLATE="local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
	LXC_ROOTFS_GB="16"
	export DRY_RUN GUEST_TYPE LXC_PROFILE LXC_BRIDGE LXC_STATE_PATH
	export LXC_OSTEMPLATE LXC_ROOTFS_GB

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"profile webhost"* ]]
	[[ "${output}" == *"persistent state /var/lib/blue-zone/guests/105/webhost"* ]]
}

@test "run_guest:: dry-run reports OPNsense config restore" {
	DRY_RUN="true"
	GUEST_TYPE="opnsense"
	export DRY_RUN GUEST_TYPE

	run run_guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"type opnsense"* ]]
	[[ "${output}" == *"would restore encrypted OPNsense config"* ]]
}
