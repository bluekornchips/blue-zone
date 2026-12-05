#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	HARDEN_SCRIPT="${REPO_ROOT}/scripts/remote/proxmox-harden.sh"
	_setup_fake_root
	mkdir -p \
		"${FAKE_ROOT}/etc/pve" \
		"${FAKE_ROOT}/etc/ssh/sshd_config.d" \
		"${FAKE_ROOT}/etc/sysctl.d" \
		"${FAKE_ROOT}/usr/local/sbin" \
		"${FAKE_ROOT}/etc/systemd/system" \
		"${FAKE_ROOT}/dev" \
		"${FAKE_ROOT}/proc"
	: >"${FAKE_ROOT}/dev/kvm"
	printf 'flags : vmx lm\n' >"${FAKE_ROOT}/proc/cpuinfo"
	_install_harden_commands

	return 0
}

_install_harden_commands() {
	_write_fake_bin apt-get <<'INNER'
exit "${APT_GET_STATUS:-0}"
INNER

	_write_fake_bin install <<'INNER'
exit 0
INNER

	_write_fake_bin systemctl <<'INNER'
case "${1:-}" in
list-unit-files)
	if [[ "${2:-}" == "chrony.service" ]]; then
		exit 0
	fi
	exit 1
	;;
is-active)
	exit 1
	;;
esac
exit 0
INNER

	_write_fake_bin sysctl <<'INNER'
exit 0
INNER

	_write_fake_bin sshd <<'INNER'
exit "${SSHD_STATUS:-0}"
INNER

	_write_fake_bin smartd <<'INNER'
exit 0
INNER

	_write_fake_bin qm <<'INNER'
exit 0
INNER

	return 0
}

_source_harden() {
	# shellcheck disable=SC1090
	source "${HARDEN_SCRIPT}"
	SSH_DROPIN="${FAKE_ROOT}/etc/ssh/sshd_config.d/99-blue-zone-pve.conf"
	SYSCTL_DROPIN="${FAKE_ROOT}/etc/sysctl.d/99-blue-zone-pve.conf"
	SMARTD_CONF="${FAKE_ROOT}/etc/smartd.conf"
	PVE_ETC_DIR="${FAKE_ROOT}/etc/pve"
	KVM_DEVICE="${FAKE_ROOT}/dev/kvm"
	CPUINFO_FILE="${FAKE_ROOT}/proc/cpuinfo"
	PVE_BACKUP_DIR="${FAKE_ROOT}/var/lib/blue-zone/pve-config-backup"
	BACKUP_SCRIPT="${FAKE_ROOT}/usr/local/sbin/blue-zone-pve-config-backup"
	BACKUP_SERVICE="${FAKE_ROOT}/etc/systemd/system/blue-zone-pve-config-backup.service"
	BACKUP_TIMER="${FAKE_ROOT}/etc/systemd/system/blue-zone-pve-config-backup.timer"

	return 0
}

@test "proxmox-harden:: install_packages installs chrony smartmontools guest agent" {
	_source_harden
	install_packages
	grep -Fq 'apt-get' "${FAKE_ROOT}/calls.log"
	grep -Fq '<update>' "${FAKE_ROOT}/calls.log"
	grep -Fq 'chrony' "${FAKE_ROOT}/calls.log"
	grep -Fq 'smartmontools' "${FAKE_ROOT}/calls.log"
	grep -Fq 'qemu-guest-agent' "${FAKE_ROOT}/calls.log"
}

@test "proxmox-harden:: ensure_time_sync enables chrony" {
	_source_harden
	ensure_time_sync
	_assert_fake_call "systemctl <enable> <--now> <chrony>"
}

@test "proxmox-harden:: writes SSH, sysctl, and smartd config" {
	_source_harden
	ensure_ssh_hardening
	ensure_sysctl
	ensure_smartd
	grep -Fq 'PasswordAuthentication no' "${SSH_DROPIN}"
	grep -Fq 'PermitRootLogin prohibit-password' "${SSH_DROPIN}"
	grep -Fq 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512' "${SSH_DROPIN}"
	grep -Fq 'kernel.kptr_restrict = 1' "${SYSCTL_DROPIN}"
	grep -Fq 'DEVICESCAN' "${SMARTD_CONF}"
	_assert_fake_call "systemctl <enable> <--now> <smartmontools>"
}

@test "proxmox-harden:: ensure_ssh_hardening fails when sshd -t fails" {
	SSHD_STATUS=1
	export SSHD_STATUS
	_source_harden

	local status=0
	local output
	output="$(ensure_ssh_hardening 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"sshd config test failed"* ]]
}

@test "proxmox-harden:: ensure_pve_config_backup writes script service and timer" {
	_source_harden
	ensure_pve_config_backup
	[[ -x "${BACKUP_SCRIPT}" ]]
	[[ -f "${BACKUP_SERVICE}" ]]
	[[ -f "${BACKUP_TIMER}" ]]
	grep -Fq 'OnCalendar=daily' "${BACKUP_TIMER}"
	_assert_fake_call "systemctl <enable> <--now> <blue-zone-pve-config-backup.timer>"
	_assert_fake_call "systemctl <start> <blue-zone-pve-config-backup.service>"
}

@test "proxmox-harden:: ensure_pve_config_backup fails without pve etc dir" {
	_source_harden
	PVE_ETC_DIR="${FAKE_ROOT}/missing-pve"

	local status=0
	local output
	output="$(ensure_pve_config_backup 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"* ]]
}

@test "proxmox-harden:: ensure_virt_ready accepts kvm and vmx" {
	_source_harden
	local output
	output="$(ensure_virt_ready)"
	[[ "${output}" == *"${KVM_DEVICE} present"* ]]
	[[ "${output}" == *"bare metal"* ]]
}

@test "proxmox-harden:: ensure_virt_ready fails without kvm" {
	_source_harden
	KVM_DEVICE="${FAKE_ROOT}/dev/missing-kvm"

	local status=0
	local output
	output="$(ensure_virt_ready 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"* ]]
}

@test "proxmox-harden:: ensure_virt_ready fails without vmx or svm" {
	_source_harden
	printf 'flags : lm\n' >"${CPUINFO_FILE}"

	local status=0
	local output
	output="$(ensure_virt_ready 2>&1)" || status=$?
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"vmx/svm"* ]]
}
