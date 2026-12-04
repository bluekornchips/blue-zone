#!/usr/bin/env bats

setup_file() {
	load ../helpers.sh
	_setup_file install.sh

	return 0
}

setup() {
	load ../helpers.sh
	load ../mocks.sh
	_setup
	source "${REPO_ROOT}/scripts/lib/services.sh"
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	DRY_RUN="false"
	FORCE="false"
	SELECTED_PROGRAMS=()
	GUEST_NAME="test-guest"
	GUEST_USER="root"
	DOCKER_READY="false"
	INSTALL_PUBLISH_RECORDS=()
	SSH_TEST_E=1
	SSH_MKTEMP_PATH="/opt/blue-zone/data/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/opt/blue-zone/data/.blue-zone-backup.mock"
	SSH_SYSCTL_STATUS=0
	SSH_FAIL_MATCH=""
	export DRY_RUN FORCE SELECTED_PROGRAMS GUEST_NAME GUEST_USER DOCKER_READY
	export INSTALL_PUBLISH_RECORDS
	export SSH_TEST_E SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP SSH_SYSCTL_STATUS SSH_FAIL_MATCH

	return 0
}

# Guest SSH stub that logs argv and answers via SSH_* env knobs.
# SSH_REMOTE_SHA256 is the digest reported for any guest sha256sum call.
_setup_install_ssh() {
	: >"${BATS_TEST_TMPDIR}/install.calls"
	_write_fake_bin ssh <<'EOF'
printf '%s\n' "$*" >>"${BATS_TEST_TMPDIR}/install.calls"
line="$*"
if [[ "${line}" == *"test -e"* || "${line}" == *"test -f"* ]]; then
	exit "${SSH_TEST_E:-1}"
fi
if [[ "${line}" == *"sha256sum"* ]]; then
	printf '%s  mock\n' "${SSH_REMOTE_SHA256:-}"
	exit 0
fi
if [[ "${line}" == *"mktemp"* ]]; then
	if [[ "${line}" == *"blue-zone-install"* ]]; then
		printf '/tmp/blue-zone-install.mock\n'
	elif [[ "${line}" == *"backup"* ]]; then
		printf '%s\n' "${SSH_MKTEMP_BACKUP}"
	elif [[ "${line}" == *"/config/"* ]]; then
		printf '/opt/blue-zone/data/frigate/config/.blue-zone-copy.mock\n'
	else
		printf '%s\n' "${SSH_MKTEMP_PATH}"
	fi
	exit 0
fi
if [[ "${line}" == *"sysctl -p"* ]]; then
	exit "${SSH_SYSCTL_STATUS:-0}"
fi
if [[ -n "${SSH_FAIL_MATCH:-}" && "${line}" == *"${SSH_FAIL_MATCH}"* ]]; then
	exit 1
fi
exit 0
EOF

	return 0
}

@test "guest_ssh:: uses configured root user" {
	_install_ssh

	run guest_ssh true
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"<-n>"* ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<root>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
	[[ "${output}" == *"<true>"* ]]
	[[ "${output}" != *"<-t>"* ]]
}

@test "guest_ssh_tty:: adds -t so remote progress output stays on one line" {
	_install_ssh

	run guest_ssh_tty true
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"<-t>"* ]]
	[[ "${output}" == *"<-n>"* ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<root>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
	[[ "${output}" == *"<true>"* ]]
}

@test "guest_ssh_stdin:: omits -n so a redirected file reaches the remote command" {
	_install_ssh

	run guest_ssh_stdin tee /tmp/out
	[[ "${status}" -eq 0 ]]
	[[ "${output}" != *"<-n>"* ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<tee /tmp/out>"* ]]
}

@test "copy_file:: uses guest mktemp, tee, and atomic rename" {
	SSH_MKTEMP_PATH="/opt/blue-zone/data/forgejo/.blue-zone-copy.mock"
	export SSH_MKTEMP_PATH
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "mktemp" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "tee" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_file:: FORCE overwrites an existing destination without prompting" {
	FORCE="true"
	SSH_TEST_E=0
	SSH_MKTEMP_PATH="/opt/blue-zone/data/forgejo/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/opt/blue-zone/data/forgejo/.blue-zone-backup.mock"
	export FORCE SSH_TEST_E SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_file:: prompts before overwriting and proceeds on yes" {
	SSH_TEST_E=0
	SSH_MKTEMP_PATH="/opt/blue-zone/data/forgejo/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/opt/blue-zone/data/forgejo/.blue-zone-backup.mock"
	export SSH_TEST_E SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml" <<<"y"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"overwrite?"* ]]
	grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_file:: declines to overwrite without --force and no confirmation" {
	SSH_TEST_E=0
	SSH_MKTEMP_PATH="/opt/blue-zone/data/forgejo/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/opt/blue-zone/data/forgejo/.blue-zone-backup.mock"
	export SSH_TEST_E SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml" </dev/null
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"declined to overwrite"* ]]
	run grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
	[[ "${status}" -ne 0 ]]
}

@test "copy_file:: prompts when the guest copy differs from the source" {
	SSH_TEST_E=0
	SSH_REMOTE_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
	SSH_MKTEMP_PATH="/opt/blue-zone/data/forgejo/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/opt/blue-zone/data/forgejo/.blue-zone-backup.mock"
	export SSH_TEST_E SSH_REMOTE_SHA256 SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml" <<<"y"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"overwrite?"* ]]
	grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_file:: skips an unchanged destination without prompting" {
	local digest
	digest="$(sha256_file "${REPO_ROOT}/config/service/forgejo/docker-compose.yaml")"
	SSH_TEST_E=0
	SSH_REMOTE_SHA256="${digest}"
	export SSH_TEST_E SSH_REMOTE_SHA256
	_setup_install_ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/data/forgejo/docker-compose.yaml" </dev/null
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"already matches"* ]]
	[[ "${output}" != *"overwrite?"* ]]
	run grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
	[[ "${status}" -ne 0 ]]
}

@test "publish_selected_services:: skips a tracked file whose guest copy matches" {
	local digest
	digest="$(sha256_file "${REPO_ROOT}/config/service/forgejo/docker-compose.yaml")"
	SELECTED_PROGRAMS=(forgejo)
	SSH_TEST_E=0
	SSH_REMOTE_SHA256="${digest}"
	export SELECTED_PROGRAMS SSH_TEST_E SSH_REMOTE_SHA256
	_setup_install_ssh

	run publish_selected_services
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"already matches"* ]]
	[[ "${output}" != *"overwrite?"* ]]
	run grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
	[[ "${status}" -ne 0 ]]
}

@test "stage_remote_temp:: rejects an unsafe temporary path" {
	SSH_MKTEMP_PATH="relative-unsafe"
	export SSH_MKTEMP_PATH
	_setup_install_ssh

	run stage_remote_temp \
		"${REPO_ROOT}/config/service/forgejo/docker-compose.yaml" \
		"/tmp/blue-zone-copy.XXXXXX"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsafe temporary path"* ]]
}

@test "copy_local_overrides:: pushes every local per-service file onto the guest" {
	GUEST_VMID="100"
	export GUEST_VMID
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate"
	printf 'FRIGATE_CAMERA_1_URL=rtsp://example\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate/secrets.env"
	SSH_MKTEMP_PATH="/opt/blue-zone/data/frigate/.blue-zone-copy.mock"
	export SSH_MKTEMP_PATH
	_setup_install_ssh

	run copy_local_overrides "frigate" "100"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"/opt/blue-zone/data/frigate/secrets.env"* ]]
	grep -Fq -- "mktemp" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "tee" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "mv" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_local_overrides:: is a no-op when no local override directory exists" {
	run copy_local_overrides "forgejo" "100"
	[[ "${status}" -eq 0 ]]
	[[ -z "${output}" ]]
}

@test "run_install:: validates all local assets before guest mutation" {
	SELECTED_PROGRAMS=(forgejo)
	INSTALL_ASSET_ROOT="${BATS_TEST_TMPDIR}/missing-assets"
	export SELECTED_PROGRAMS INSTALL_ASSET_ROOT
	_setup_install_ssh

	run run_install
	[[ "${status}" -eq 1 ]]
	[[ ! -s "${BATS_TEST_TMPDIR}/install.calls" ]]
}

@test "run_install:: rejects an empty service selection" {
	SELECTED_PROGRAMS=()
	export SELECTED_PROGRAMS

	run run_install
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"select at least one service"* ]]
}

@test "run_install:: publishes every frigate file when ssh would steal loop stdin" {
	SELECTED_PROGRAMS=(frigate)
	DOCKER_READY="true"
	FORCE="true"
	GUEST_VMID="100"
	export SELECTED_PROGRAMS DOCKER_READY FORCE GUEST_VMID
	: >"${BATS_TEST_TMPDIR}/install.calls"
	# Mimic OpenSSH without -n: drain caller stdin so a while-read loop loses
	# later rows unless guest_ssh passes -n.
	_write_fake_bin ssh <<'EOF'
printf '%s\n' "$*" >>"${BATS_TEST_TMPDIR}/install.calls"
line="$*"
case " ${line} " in
*" -n "* | *" -n")
	;;
*)
	cat >/dev/null || true
	;;
esac
if [[ "${line}" == *"test -e"* ]]; then
	exit 1
fi
if [[ "${line}" == *"mktemp"* ]]; then
	if [[ "${line}" == *"blue-zone-install"* ]]; then
		printf '/tmp/blue-zone-install.mock\n'
	elif [[ "${line}" == *"/config/"* ]]; then
		printf '/opt/blue-zone/data/frigate/config/.blue-zone-copy.mock\n'
	else
		printf '/opt/blue-zone/data/frigate/.blue-zone-copy.mock\n'
	fi
	exit 0
fi
exit 0
EOF

	run run_install
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"config/service/frigate/docker-compose.yaml"* ]]
	[[ "${output}" == *"config/service/frigate/config.yaml"* ]]
	grep -Fq -- "frigate/docker-compose.yaml" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "frigate/config/config.yaml" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "run_install:: rolls back earlier publishes when a later service fails" {
	SELECTED_PROGRAMS=(forgejo frigate)
	DOCKER_READY="true"
	# Match publish mv of final dest only; staged tee paths also contain frigate/docker-compose.yaml.
	SSH_FAIL_MATCH="frigate/docker-compose.yaml /opt/blue-zone/data/frigate/docker-compose.yaml"
	export SELECTED_PROGRAMS DOCKER_READY SSH_FAIL_MATCH
	_setup_install_ssh

	run run_install
	[[ "${status}" -eq 1 ]]
	grep -Fq -- "forgejo/docker-compose.yaml" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Eq -- 'rm -f.*/opt/blue-zone/data/forgejo/docker-compose.yaml' "${BATS_TEST_TMPDIR}/install.calls"
}

@test "publish_local_file:: sysctl hook restores prior file when sysctl -p fails" {
	FORCE="true"
	SSH_TEST_E=0
	SSH_SYSCTL_STATUS=1
	SSH_MKTEMP_PATH="/etc/sysctl.d/.blue-zone-copy.mock"
	SSH_MKTEMP_BACKUP="/etc/sysctl.d/.blue-zone-backup.mock"
	export FORCE SSH_TEST_E SSH_SYSCTL_STATUS SSH_MKTEMP_PATH SSH_MKTEMP_BACKUP
	_setup_install_ssh
	local_sysctl="${BATS_TEST_TMPDIR}/99-test-sysctl.conf"
	printf 'net.ipv4.ip_forward=1\n' >"${local_sysctl}"

	run publish_local_file \
		"${local_sysctl}" \
		"/etc/sysctl.d/99-test-sysctl.conf" \
		"99-test-sysctl.conf" \
		"sysctl"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to apply"* ]]
	grep -Fq -- ".blue-zone-backup.mock" "${BATS_TEST_TMPDIR}/install.calls"
	grep -Fq -- "99-test-sysctl.conf" "${BATS_TEST_TMPDIR}/install.calls"
}

@test "copy_local_overrides:: rolls back earlier override files when a later one fails" {
	GUEST_VMID="100"
	FORCE="true"
	SSH_FAIL_MATCH="secrets.env"
	SSH_MKTEMP_PATH="/opt/blue-zone/data/frigate/.blue-zone-copy.mock"
	export GUEST_VMID FORCE SSH_FAIL_MATCH SSH_MKTEMP_PATH
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate/config"
	printf 'one=1\n' >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate/secrets.env"
	printf 'two=2\n' >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate/config/extra.yaml"
	_setup_install_ssh

	INSTALL_PUBLISH_RECORDS=()
	# Call in-shell so the journal array is not trapped in a bats subshell.
	run_status=0
	copy_local_overrides "frigate" "100" || run_status=$?
	[[ "${run_status}" -eq 1 ]]
	[[ "${#INSTALL_PUBLISH_RECORDS[@]}" -eq 1 ]]
	rollback_install_publishes
	grep -Eq -- 'rm -f.*/opt/blue-zone/data/frigate/config/extra\.yaml' "${BATS_TEST_TMPDIR}/install.calls"
}

@test "rollback_install_publishes:: reloads restored sysctl drop-in" {
	SSH_TEST_E=0
	export SSH_TEST_E
	_setup_install_ssh
	INSTALL_PUBLISH_RECORDS=(
		$'/etc/sysctl.d/99-test-sysctl.conf\t/etc/sysctl.d/.blue-zone-backup.mock\tsysctl'
	)

	run rollback_install_publishes
	[[ "${status}" -eq 0 ]]
	grep -Eq -- 'sysctl -p.*/etc/sysctl.d/99-test-sysctl\.conf' "${BATS_TEST_TMPDIR}/install.calls"
}

@test "blue-zone install:: rejects unsupported service flags" {
	_run_entry install test-pve 100 --unknown
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown service"* ]]
}

@test "blue-zone install:: dry-run stages selected service files" {
	_run_entry install test-pve 100 --forgejo --frigate --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"Docker CE"* ]]
	[[ "${output}" == *"/opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"config/service/frigate/config.yaml"* ]]
}

@test "blue-zone install:: dry-run also stages local per-service override files" {
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate"
	printf 'FRIGATE_CAMERA_1_URL=rtsp://example\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/frigate/secrets.env"

	_run_entry install test-pve 100 --frigate --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"/opt/blue-zone/data/frigate/secrets.env"* ]]
}

@test "blue-zone install:: dry-run uses default staging for forgejo" {
	_run_entry install test-pve 100 --forgejo --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"/opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" != *"config/service/frigate/config.yaml"* ]]
}
