#!/usr/bin/env bats
#
# Tests for scripts/guests/lxc/syncthing.sh profile helpers.
#

load ../../../helpers.sh
load ../../../mocks.sh

setup_file() {
	_setup_file

	return 0
}

setup() {
	_setup_fake_root
	source "${REPO_ROOT}/config/defaults.sh"
	source "${REPO_ROOT}/scripts/guests/lxc/syncthing.sh"
	TMPDIR="${BATS_TEST_TMPDIR}"
	SYNCTHING_GUI_PASSWORD="test-gui-password"
	SYNCTHING_GUI_ADDRESS="0.0.0.0:8384"
	SYNCTHING_GUI_USER="admin"
	export TMPDIR SYNCTHING_GUI_PASSWORD SYNCTHING_GUI_ADDRESS SYNCTHING_GUI_USER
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
printf 'mock-syncthing-key\n' >"${output}"
EOF
	_write_fake_bin systemctl <<'EOF'
exit 0
EOF
	_write_fake_bin groupadd <<'EOF'
exit 0
EOF
	_write_fake_bin useradd <<'EOF'
exit 0
EOF
	_write_fake_bin getent <<'EOF'
exit 1
EOF
	_write_fake_bin chown <<'EOF'
exit 0
EOF
	_write_fake_bin syncthing <<'EOF'
home=""
previous=""
for arg in "$@"; do
	if [[ "${arg}" == --home=* ]]; then
		home="${arg#--home=}"
	elif [[ "${previous}" == "--home" ]]; then
		home="${arg}"
	fi
	previous="${arg}"
done
case "$*" in
*"generate"*)
	[[ -n "${home}" ]] || exit 1
	mkdir -p "${home}"
	cat >"${home}/config.xml" <<'XML'
<configuration>
  <gui>
    <address>127.0.0.1:8384</address>
    <user>admin</user>
    <password>$2a$10$abcdefghijklmnopqrstuv</password>
  </gui>
</configuration>
XML
	exit 0
	;;
*"cli"*"config"*"gui"*"address"*"set"*)
	addr=""
	for arg in "$@"; do
		addr="${arg}"
	done
	sed -i "s|<address>.*</address>|<address>${addr}</address>|" "${home}/config.xml"
	exit 0
	;;
*"cli"*"config"*"gui"*"user"*"set"*)
	user=""
	for arg in "$@"; do
		user="${arg}"
	done
	sed -i "s|<user>.*</user>|<user>${user}</user>|" "${home}/config.xml"
	exit 0
	;;
*"cli"*"config"*"gui"*"password"*"set"*)
	grep -Fq '<password>$2a$10$abcdefghijklmnopqrstuv</password>' "${home}/config.xml" || exit 1
	exit 0
	;;
*"--device-id"*)
	printf 'TESTDEVICE-ID\n'
	exit 0
	;;
*)
	exit 1
	;;
esac
EOF
	APT_KEYRINGS_DIR="${BATS_TEST_TMPDIR}/apt/keyrings"
	APT_SOURCES_DIR="${BATS_TEST_TMPDIR}/apt/sources"
	APT_PREFERENCES_DIR="${BATS_TEST_TMPDIR}/apt/preferences"
	export APT_KEYRINGS_DIR APT_SOURCES_DIR APT_PREFERENCES_DIR

	return 0
}

@test "syncthing_preflight:: requires SYNCTHING_GUI_PASSWORD" {
	SYNCTHING_GUI_PASSWORD=""
	run syncthing_preflight
	[[ "${status}" -eq 1 ]]

	SYNCTHING_GUI_PASSWORD="CHANGEME"
	run syncthing_preflight
	[[ "${status}" -eq 1 ]]

	SYNCTHING_GUI_PASSWORD="real-password"
	run syncthing_preflight
	[[ "${status}" -eq 0 ]]
}

@test "configure_syncthing_gui_guest:: enables remote GUI and keeps password hash" {
	home_dir="${BATS_TEST_TMPDIR}/syncthing-home"

	run configure_syncthing_gui_guest "${home_dir}"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "<address>0.0.0.0:8384</address>" "${home_dir}/config.xml"
	grep -Fq -- "<user>admin</user>" "${home_dir}/config.xml"
	grep -Eq -- '<password>\$2a\$' "${home_dir}/config.xml"
}

@test "install_syncthing_guest:: writes unit and enables service" {
	SYNCTHING_HOME="${BATS_TEST_TMPDIR}/var/lib/syncthing"
	SYNCTHING_SYSTEMD_DIR="${BATS_TEST_TMPDIR}/systemd"
	export SYNCTHING_HOME SYNCTHING_SYSTEMD_DIR

	run install_syncthing_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${SYNCTHING_HOME}/config.xml" ]]
	grep -Fq -- "<address>0.0.0.0:8384</address>" "${SYNCTHING_HOME}/config.xml"
	grep -Fq -- "ExecStart=/usr/bin/syncthing serve --no-browser --home=${SYNCTHING_HOME}" \
		"${SYNCTHING_SYSTEMD_DIR}/syncthing.service"
	grep -Fq -- "Environment=STNORESTART=1" "${SYNCTHING_SYSTEMD_DIR}/syncthing.service"
	_assert_fake_call "systemctl <enable> <--now> <syncthing.service>"
}
