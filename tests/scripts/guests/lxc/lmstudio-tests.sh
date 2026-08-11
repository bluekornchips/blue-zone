#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	_setup_fake_root
	source "${REPO_ROOT}/config/defaults.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/lmstudio.sh"
	TMPDIR="${BATS_TEST_TMPDIR}"
	LMSTUDIO_INSTALL_FIXTURE="${BATS_TEST_TMPDIR}/lmstudio-install-fixture.sh"
	LMSTUDIO_EXEC_MARKER="${BATS_TEST_TMPDIR}/lmstudio-installer-executed"
	cat >"${LMSTUDIO_INSTALL_FIXTURE}" <<'SCRIPT'
#!/usr/bin/env bash
: >"${LMSTUDIO_EXEC_MARKER}"
mkdir -p "${HOME}/.lmstudio/bin"
cat >"${HOME}/.lmstudio/bin/lms" <<'LMS'
#!/usr/bin/env bash
exit 0
LMS
chmod 0755 "${HOME}/.lmstudio/bin/lms"
SCRIPT
	LMSTUDIO_INSTALL_SHA256="$(sha256sum "${LMSTUDIO_INSTALL_FIXTURE}" | awk '{print $1}')"
	export TMPDIR LMSTUDIO_INSTALL_FIXTURE LMSTUDIO_EXEC_MARKER LMSTUDIO_INSTALL_SHA256
	_write_fake_bin apt-get <<'EOF'
exit 0
EOF
	_write_fake_bin curl <<'EOF'
output=""
previous=""
for arg in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${arg}"
	fi
	previous="${arg}"
done
[[ -n "${output}" ]] || exit 1
case "$*" in
*"lmstudio.ai/install.sh"*)
	cp "${LMSTUDIO_INSTALL_FIXTURE}" "${output}"
	;;
*".run.sha256sum"*)
	installer="${output%.sha256sum}"
	filename="${installer##*/}"
	if [[ "${NVIDIA_CHECKSUM_MISMATCH:-}" == "1" ]]; then
		printf '%064d  %s\n' 0 "${filename}" >"${output}"
	else
		printf '%s  %s\n' "$(sha256sum "${installer}" | awk '{print $1}')" "${filename}" >"${output}"
	fi
	;;
*".run"*)
	printf 'mock NVIDIA installer\n' >"${output}"
	;;
*)
	exit 1
	;;
esac
EOF
	_write_fake_bin systemctl <<'EOF'
exit 0
EOF
	_write_fake_bin nvidia-smi <<'EOF'
exit 0
EOF

	return 0
}

@test "install_nvidia_userspace_guest:: cleans installer after success" {
	_write_fake_bin sh <<'EOF'
exit 0
EOF
	NVIDIA_DRIVER_VERSION="570.86.16"
	export NVIDIA_DRIVER_VERSION

	run install_nvidia_userspace_guest
	[[ "${status}" -eq 0 ]]
	! compgen -G "${TMPDIR}/nvidia-userspace.*" >/dev/null
	_assert_fake_call "sh <${TMPDIR}/nvidia-userspace."
}

@test "install_nvidia_userspace_guest:: rejects checksum mismatch without execution" {
	_write_fake_bin sh <<'EOF'
exit 0
EOF
	NVIDIA_DRIVER_VERSION="570.86.16"
	NVIDIA_CHECKSUM_MISMATCH=1
	export NVIDIA_DRIVER_VERSION NVIDIA_CHECKSUM_MISMATCH

	run install_nvidia_userspace_guest
	[[ "${status}" -eq 1 ]]
	! compgen -G "${TMPDIR}/nvidia-userspace.*" >/dev/null
	_assert_no_fake_call "sh <"
}

@test "install_lmstudio_guest:: writes network bind enabled service" {
	LMSTUDIO_HOME="${BATS_TEST_TMPDIR}/root/.lmstudio"
	LMSTUDIO_SYSTEMD_DIR="${BATS_TEST_TMPDIR}/systemd"
	LMSTUDIO_PORT=1234
	LMSTUDIO_BIND=0.0.0.0
	export LMSTUDIO_HOME LMSTUDIO_SYSTEMD_DIR LMSTUDIO_PORT LMSTUDIO_BIND

	run install_lmstudio_guest
	[[ "${status}" -eq 0 ]]
	[[ -e "${LMSTUDIO_EXEC_MARKER}" ]]
	grep -Fq -- "server start --bind 0.0.0.0 --port 1234" \
		"${LMSTUDIO_SYSTEMD_DIR}/lmstudio.service"
	! grep -Fq -- "EnvironmentFile=" "${LMSTUDIO_SYSTEMD_DIR}/lmstudio.service"
	_assert_fake_call "systemctl <enable> <--now> <lmstudio.service>"
	! compgen -G "${TMPDIR}/lmstudio-install.*" >/dev/null
}

@test "install_lmstudio_guest:: rejects checksum mismatch without execution" {
	LMSTUDIO_HOME="${BATS_TEST_TMPDIR}/root/.lmstudio"
	LMSTUDIO_SYSTEMD_DIR="${BATS_TEST_TMPDIR}/systemd"
	LMSTUDIO_PORT=1234
	LMSTUDIO_INSTALL_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
	export LMSTUDIO_HOME LMSTUDIO_SYSTEMD_DIR LMSTUDIO_PORT LMSTUDIO_INSTALL_SHA256

	run install_lmstudio_guest
	[[ "${status}" -eq 1 ]]
	[[ ! -e "${LMSTUDIO_EXEC_MARKER}" ]]
	[[ ! -e "${LMSTUDIO_HOME}/bin/lms" ]]
	! compgen -G "${TMPDIR}/lmstudio-install.*" >/dev/null
}
