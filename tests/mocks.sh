#!/usr/bin/env bash
#
# Shared PATH stubs for tests. Require _setup_fake_root first.
#

_install_ssh() {
	_write_fake_bin ssh <<'EOF'
# Delegate -G host resolution to the real ssh binary; it already implements
# OpenSSH Host matching. The fake ssh above is first on PATH, so find a real
# one by absolute path instead of calling bare "ssh".
real_ssh=""
for candidate in /usr/bin/ssh /bin/ssh /usr/local/bin/ssh; do
	if [[ -x "${candidate}" ]]; then
		real_ssh="${candidate}"
		break
	fi
done

alias=""
config=""
previous=""
for argument in "$@"; do
	case "${previous}" in
	-G) alias="${argument}" ;;
	-F) config="${argument}" ;;
	esac
	previous="${argument}"
done

if [[ -n "${alias}" ]]; then
	args=(-G "${alias}")
	[[ -n "${config}" ]] && args=(-F "${config}" "${args[@]}")
	if [[ -n "${real_ssh}" ]] && "${real_ssh}" "${args[@]}" 2>/dev/null; then
		exit 0
	fi
	printf 'hostname %s\n' "${alias}"
	exit 0
fi

printf 'ssh mock'
printf ' <%s>' "$@"
printf '\n'
EOF
}

_install_rsync() {
	_write_fake_bin rsync <<'EOF'
printf 'rsync mock'
printf ' <%s>' "$@"
printf '\n'
EOF
}

_install_ssh_keygen() {
	_write_fake_bin ssh-keygen <<'EOF'
case "${1:-}" in
-F) exit 1 ;;
-R) exit 0 ;;
esac
printf 'ssh-keygen mock'
printf ' <%s>' "$@"
printf '\n'
prev=""
for a in "$@"; do
	if [[ "${prev}" == "-f" ]]; then
		mkdir -p "$(dirname "${a}")"
		: >"${a}"
		printf 'ssh-mldsa44-ed25519 AAAA mock\n' >"${a}.pub"
	fi
	prev="${a}"
done
EOF
}

write_mock_ssh_keys() {
	mkdir -p "${SSH_KEYS_DIR}"
	printf 'mock-private-key\n' >"${SSH_KEYS_DIR}/blue-zone_mldsa44_ed25519"
	chmod 0600 "${SSH_KEYS_DIR}/blue-zone_mldsa44_ed25519"
	printf 'ssh-mldsa44-ed25519 AAAAC3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAAIG1vY2stZ3Vlc3Qta2V5IG1vY2s=\n' \
		>"${SSH_KEYS_DIR}/blue-zone_mldsa44_ed25519.pub"
}

# File-backed qm stub. Needs CONF_DIR.
# Knobs: QM_QUERY_ERROR_ID QM_FAIL_TAGS QM_FAIL_START QM_FAIL_CLONE QM_STATE QM_GUEST_EMPTY
# QM_FAIL_CLONE=early fails clone before the config exists; partial fails after it is written.
_install_qm() {
	_write_fake_bin qm <<'EOF'
cmd="${1:-}"
id="${2:-}"
cfg="${CONF_DIR}/${id}.config"
case "${cmd}" in
config)
	[[ "${QM_QUERY_ERROR_ID:-}" == "${id}" ]] && { echo "query transport failed" >&2; exit 1; }
	[[ -f "${cfg}" ]] || { echo "Configuration file does not exist" >&2; exit 1; }
	cat "${cfg}"
	;;
create) printf 'name: blue-zone-debian-12-cloud\n' >"${cfg}" ;;
clone)
	[[ "${QM_FAIL_CLONE:-}" == "early" ]] && exit 1
	printf 'name: test-guest\n' >"${CONF_DIR}/${3}.config"
	if [[ "${QM_FAIL_CLONE:-}" == "partial" ]]; then
		exit 1
	fi
	;;
set)
	touch "${cfg}"
	case "${3:-}" in
	--tags)
		[[ "${QM_FAIL_TAGS:-}" == "1" ]] && exit 1
		printf 'tags: %s\n' "${4}" >>"${cfg}"
		;;
	--scsi2) printf 'scsi2: %s\n' "${4}" >>"${cfg}" ;;
	--delete)
		[[ "${4:-}" == "scsi2" ]] || exit 0
		grep -v '^scsi2:' "${cfg}" >"${cfg}.tmp" && mv "${cfg}.tmp" "${cfg}"
		;;
	esac
	;;
template) printf 'template: 1\n' >>"${cfg}" ;;
status) [[ -f "${cfg}" ]] || exit 1; printf 'status: %s\n' "${QM_STATE:-stopped}" ;;
start) [[ "${QM_FAIL_START:-}" == "1" ]] && exit 1; true ;;
guest)
	[[ "${QM_GUEST_EMPTY:-}" == "1" ]] && { printf '[]\n'; exit 0; }
	printf '%s\n' '[{"name":"eth0","ip-addresses":[{"ip-address":"203.0.113.50","ip-address-type":"ipv4"}]}]'
	;;
destroy) rm -f "${cfg}" ;;
stop | resize) ;;
*) exit 1 ;;
esac
EOF
}

_install_provision_bins() {
	_write_fake_bin wget <<'EOF'
prev=""
for a in "$@"; do
	[[ "${prev}" == "-O" ]] && : >"${a}"
	prev="${a}"
done
EOF
	_write_fake_bin virt-customize <<'EOF'
exit 0
EOF
	_write_fake_bin findmnt <<'EOF'
exit 1
EOF
	_write_fake_bin blkid <<'EOF'
printf '11111111-2222-3333-4444-555555555555\n'
EOF
}
