#!/usr/bin/env bats
#
# Tests for scripts/guests/lxc/syncthing.sh profile helpers.
#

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
gui_user="admin"
previous=""
for arg in "$@"; do
	if [[ "${arg}" == --home=* ]]; then
		home="${arg#--home=}"
	elif [[ "${previous}" == "--home" ]]; then
		home="${arg}"
	elif [[ "${arg}" == --gui-user=* ]]; then
		gui_user="${arg#--gui-user=}"
	elif [[ "${previous}" == "--gui-user" ]]; then
		gui_user="${arg}"
	fi
	previous="${arg}"
done
case "$*" in
*"generate"*)
	[[ -n "${home}" ]] || exit 1
	mkdir -p "${home}"
	if [[ -f "${home}/config.xml" ]]; then
		sed -i "s|<user>[^<]*</user>|<user>${gui_user}</user>|" "${home}/config.xml"
		exit 0
	fi
	cat >"${home}/config.xml" <<XML
<configuration>
  <gui>
    <address>127.0.0.1:8384</address>
    <user>${gui_user}</user>
    <password>\$2a\$10\$abcdefghijklmnopqrstuv</password>
  </gui>
</configuration>
XML
	exit 0
	;;
*"device-id"*)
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

@test "set_syncthing_gui_address:: rewrites the listen address offline" {
	local config_xml="${BATS_TEST_TMPDIR}/config.xml"

	cat >"${config_xml}" <<'EOF'
<configuration>
  <gui>
    <address>127.0.0.1:8384</address>
  </gui>
</configuration>
EOF

	run set_syncthing_gui_address "${config_xml}" "0.0.0.0:8384"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "<address>0.0.0.0:8384</address>" "${config_xml}"
}

@test "configure_syncthing_gui_guest:: enables remote GUI and keeps password hash" {
	home_dir="${BATS_TEST_TMPDIR}/syncthing-home"

	run configure_syncthing_gui_guest "${home_dir}"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "<address>0.0.0.0:8384</address>" "${home_dir}/config.xml"
	grep -Fq -- "<user>admin</user>" "${home_dir}/config.xml"
	grep -Eq -- '<password>\$2a\$' "${home_dir}/config.xml"
}

@test "configure_syncthing_gui_guest:: updates auth on an existing home" {
	home_dir="${BATS_TEST_TMPDIR}/syncthing-home"
	mkdir -p "${home_dir}"
	cat >"${home_dir}/config.xml" <<'EOF'
<configuration>
  <gui>
    <address>127.0.0.1:8384</address>
    <user>old</user>
    <password>$2a$10$abcdefghijklmnopqrstuv</password>
  </gui>
</configuration>
EOF

	run configure_syncthing_gui_guest "${home_dir}"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "<address>0.0.0.0:8384</address>" "${home_dir}/config.xml"
	grep -Fq -- "<user>admin</user>" "${home_dir}/config.xml"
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

@test "install_syncthing_apt_guest:: writes apt pin preferences" {
	run install_syncthing_apt_guest
	[[ "${status}" -eq 0 ]]
	[[ -f "${APT_PREFERENCES_DIR}/syncthing.pref" ]]
	grep -Fq 'Pin: origin apt.syncthing.net' "${APT_PREFERENCES_DIR}/syncthing.pref"
}

@test "syncthing_bootstrap:: passes apt and home paths into the CT env" {
	local body
	body="$(declare -f syncthing_bootstrap)"
	[[ "${body}" == *APT_PREFERENCES_DIR=* ]]
	[[ "${body}" == *SYNCTHING_HOME=* ]]
	[[ "${body}" == *SYNCTHING_SYSTEMD_DIR=* ]]
}
