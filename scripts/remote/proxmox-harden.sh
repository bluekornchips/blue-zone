#!/usr/bin/env bash
#
# Proxmox node hardening, recoverability, and virt readiness.
# Safe baseline only: no firewall auto-lock, no 2FA, no network rewrite.
#

APT_OPTS=(-o "DPkg::Lock::Timeout=180")
SSH_DROPIN="${SSH_DROPIN:-/etc/ssh/sshd_config.d/99-blue-zone-pve.conf}"
SYSCTL_DROPIN="${SYSCTL_DROPIN:-/etc/sysctl.d/99-blue-zone-pve.conf}"
PVE_ETC_DIR="${PVE_ETC_DIR:-/etc/pve}"
KVM_DEVICE="${KVM_DEVICE:-/dev/kvm}"
CPUINFO_FILE="${CPUINFO_FILE:-/proc/cpuinfo}"
PVE_BACKUP_DIR="${PVE_BACKUP_DIR:-/var/lib/blue-zone/pve-config-backup}"
PVE_BACKUP_KEEP="${PVE_BACKUP_KEEP:-14}"
BACKUP_SCRIPT="${BACKUP_SCRIPT:-/usr/local/sbin/blue-zone-pve-config-backup}"
BACKUP_SERVICE="${BACKUP_SERVICE:-/etc/systemd/system/blue-zone-pve-config-backup.service}"
BACKUP_TIMER="${BACKUP_TIMER:-/etc/systemd/system/blue-zone-pve-config-backup.timer}"

install_packages() {
	echo "proxmox-harden:: install chrony smartmontools qemu-guest-agent"
	apt-get "${APT_OPTS[@]}" update || return 1
	apt-get "${APT_OPTS[@]}" install -y chrony smartmontools qemu-guest-agent || return 1

	return 0
}

# Prefer chrony for hypervisor clock discipline; stop timesyncd when present.
ensure_time_sync() {
	if systemctl list-unit-files systemd-timesyncd.service >/dev/null 2>&1; then
		systemctl disable --now systemd-timesyncd 2>/dev/null || true
	fi

	if systemctl list-unit-files chrony.service >/dev/null 2>&1; then
		systemctl enable --now chrony || return 1
	elif systemctl list-unit-files chronyd.service >/dev/null 2>&1; then
		systemctl enable --now chronyd || return 1
	else
		echo "proxmox-harden:: chrony unit missing after install" >&2
		return 1
	fi

	echo "proxmox-harden:: time sync enabled"
	return 0
}

# Key-only SSH for the node. Root stays allowed by key for Proxmox admin.
ensure_ssh_hardening() {
	install -m 0755 -d "$(dirname "${SSH_DROPIN}")" || return 1
	cat >"${SSH_DROPIN}" <<'EOF'
# Managed by blue-zone proxmox harden. Key-only access.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
X11Forwarding no
EOF
	chmod 0644 "${SSH_DROPIN}" || return 1

	if command -v sshd >/dev/null 2>&1; then
		sshd -t || {
			echo "proxmox-harden:: sshd config test failed" >&2
			return 1
		}
	fi
	if systemctl is-active --quiet ssh 2>/dev/null; then
		systemctl reload ssh || return 1
	elif systemctl is-active --quiet sshd 2>/dev/null; then
		systemctl reload sshd || return 1
	fi

	echo "proxmox-harden:: SSH key-only drop-in at ${SSH_DROPIN}"
	return 0
}

# Conservative sysctl baseline for a hypervisor node.
ensure_sysctl() {
	install -m 0755 -d "$(dirname "${SYSCTL_DROPIN}")" || return 1
	cat >"${SYSCTL_DROPIN}" <<'EOF'
# Managed by blue-zone proxmox harden.
kernel.kptr_restrict = 1
kernel.dmesg_restrict = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
EOF
	chmod 0644 "${SYSCTL_DROPIN}" || return 1
	sysctl -p "${SYSCTL_DROPIN}" >/dev/null || return 1

	echo "proxmox-harden:: sysctl drop-in at ${SYSCTL_DROPIN}"
	return 0
}

# Disk health monitoring; mail left to Proxmox notifications elsewhere.
ensure_smartd() {
	if ! command -v smartd >/dev/null 2>&1; then
		echo "proxmox-harden:: smartd missing after install" >&2
		return 1
	fi

	local smartd_conf="${SMARTD_CONF:-/etc/smartd.conf}"
	if [[ ! -f "${smartd_conf}" ]] || ! grep -q '^DEVICESCAN' "${smartd_conf}"; then
		cat >"${smartd_conf}" <<'EOF'
# Managed by blue-zone proxmox harden.
DEVICESCAN -a -o on -S on -n standby,q -s (S/../.././02|L/../../6/03)
EOF
	fi

	systemctl enable --now smartd || return 1
	echo "proxmox-harden:: smartd enabled"
	return 0
}

# Daily tarball of /etc/pve for recoverability of pmxcfs cluster config.
ensure_pve_config_backup() {
	if [[ ! -d "${PVE_ETC_DIR}" ]]; then
		echo "proxmox-harden:: ${PVE_ETC_DIR} missing; skip config backup timer" >&2
		return 1
	fi

	install -m 0755 -d "${PVE_BACKUP_DIR}" || return 1
	install -m 0755 -d "$(dirname "${BACKUP_SCRIPT}")" || return 1

	cat >"${BACKUP_SCRIPT}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
umask 077

backup_dir="${PVE_BACKUP_DIR:-/var/lib/blue-zone/pve-config-backup}"
keep="${PVE_BACKUP_KEEP:-14}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
staging="${backup_dir}/.partial-${stamp}"
archive="${backup_dir}/pve-config-${stamp}.tar.gz"

mkdir -p "${backup_dir}" "${staging}"
tar -C / -czf "${staging}/pve-config.tar.gz" etc/pve
mv "${staging}/pve-config.tar.gz" "${archive}"
rmdir "${staging}" 2>/dev/null || rm -rf "${staging}"

# Keep the newest N archives.
mapfile -t archives < <(ls -1t "${backup_dir}"/pve-config-*.tar.gz 2>/dev/null || true)
if ((${#archives[@]} > keep)); then
	printf '%s\n' "${archives[@]:keep}" | xargs -r rm -f
fi
EOF
	chmod 0755 "${BACKUP_SCRIPT}" || return 1

	cat >"${BACKUP_SERVICE}" <<EOF
[Unit]
Description=blue-zone Proxmox /etc/pve config backup
After=local-fs.target

[Service]
Type=oneshot
Environment=PVE_BACKUP_DIR=${PVE_BACKUP_DIR}
Environment=PVE_BACKUP_KEEP=${PVE_BACKUP_KEEP}
ExecStart=${BACKUP_SCRIPT}
EOF

	cat >"${BACKUP_TIMER}" <<'EOF'
[Unit]
Description=Daily blue-zone Proxmox /etc/pve config backup

[Timer]
OnCalendar=daily
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
EOF

	systemctl daemon-reload || return 1
	systemctl enable --now blue-zone-pve-config-backup.timer || return 1
	# Seed one backup now so recoverability is not delayed a day.
	systemctl start blue-zone-pve-config-backup.service || return 1

	echo "proxmox-harden:: /etc/pve backup timer enabled under ${PVE_BACKUP_DIR}"
	return 0
}

# Host-side guest-agent package when the node itself is a VM, plus KVM checks.
ensure_virt_ready() {
	if [[ -e "${KVM_DEVICE}" ]]; then
		echo "proxmox-harden:: ${KVM_DEVICE} present"
	else
		echo "proxmox-harden:: ${KVM_DEVICE} missing; hardware virt may be off" >&2
		return 1
	fi

	if [[ ! -r "${CPUINFO_FILE}" ]]; then
		echo "proxmox-harden:: cannot read ${CPUINFO_FILE}" >&2
		return 1
	fi
	if ! grep -Eq 'vmx|svm' "${CPUINFO_FILE}"; then
		echo "proxmox-harden:: CPU lacks vmx/svm flags" >&2
		return 1
	fi

	# Nested PVE or cloud image: guest agent helps freeze/thaw and IP report.
	if command -v systemd-detect-virt >/dev/null 2>&1 &&
		systemd-detect-virt --quiet 2>/dev/null; then
		echo "proxmox-harden:: node is virtualized; enable qemu-guest-agent"
		systemctl enable --now qemu-guest-agent || return 1
	else
		echo "proxmox-harden:: bare metal; qemu-guest-agent installed for tooling"
	fi

	if ! command -v qm >/dev/null 2>&1; then
		echo "proxmox-harden:: qm missing; is this a Proxmox node?" >&2
		return 1
	fi

	return 0
}

main() {
	if [[ "${EUID}" -ne 0 ]]; then
		echo "proxmox-harden:: must run as root" >&2
		return 1
	fi

	install_packages || return 1
	ensure_time_sync || return 1
	ensure_ssh_hardening || return 1
	ensure_sysctl || return 1
	ensure_smartd || return 1
	ensure_pve_config_backup || return 1
	ensure_virt_ready || return 1
	echo "proxmox-harden:: ready"

	return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	set -euo pipefail
	umask 077
	main "$@"
	exit $?
fi
