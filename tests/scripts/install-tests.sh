#!/usr/bin/env bats

load ../helpers.sh
load ../mocks.sh

setup_file() {
	_setup_file "install.sh"

	return 0
}

setup() {
	_setup
	source "${REPO_ROOT}/scripts/lib/services.sh"
	_setup_ssh_keys_tmpdir
	_setup_local_config
	DRY_RUN="false"
	FORCE="false"
	SELECTED_PROGRAMS=()
	GUEST_NAME="test-guest"
	GUEST_USER="test-user"
	DOCKER_READY="false"
	export DRY_RUN FORCE SELECTED_PROGRAMS GUEST_NAME GUEST_USER DOCKER_READY

	return 0
}

@test "guest_ssh:: uses configured user and remote sudo arguments" {
	mock_ssh

	run guest_ssh true
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<test-user>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
	[[ "${output}" == *"<sudo -n true>"* ]]
}

@test "copy_file:: uses guest mktemp, tee, and atomic rename" {
	INSTALL_CALLS="${BATS_TEST_TMPDIR}/install.calls"
	: >"${INSTALL_CALLS}"
	export INSTALL_CALLS
	ssh() {
		printf '%s\n' "$*" >>"${INSTALL_CALLS}"
		if [[ "$*" == *"test -e"* ]]; then
			return 1
		fi
		if [[ "$*" == *"mktemp"* ]]; then
			printf '/opt/blue-zone/service/forgejo/.blue-zone-copy.mock\n'
		fi

		return 0
	}
	export -f ssh

	run copy_file \
		"config/service/forgejo/docker-compose.yaml" \
		"/opt/blue-zone/service/forgejo/docker-compose.yaml"
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "mktemp" "${INSTALL_CALLS}"
	grep -Fq -- "tee" "${INSTALL_CALLS}"
	grep -Fq -- "mv" "${INSTALL_CALLS}"
}

@test "run_install:: validates all local assets before guest mutation" {
	INSTALL_CALLS="${BATS_TEST_TMPDIR}/install.calls"
	: >"${INSTALL_CALLS}"
	export INSTALL_CALLS
	ssh() {
		printf 'called\n' >>"${INSTALL_CALLS}"

		return 0
	}
	export -f ssh
	INSTALL_ASSET_ROOT="${BATS_TEST_TMPDIR}/missing-assets"
	export INSTALL_ASSET_ROOT

	run run_install
	[[ "${status}" -eq 1 ]]
	[[ ! -s "${INSTALL_CALLS}" ]]
}

@test "blue-zone install:: rejects unsupported service flags" {
	run env \
		REPO_ROOT="${REPO_ROOT}" \
		LOCAL_CONFIG_DIR="${LOCAL_CONFIG_DIR}" \
		SSH_KEYS_DIR="${SSH_KEYS_DIR}" \
		"${ENTRY}" install 201 --unknown
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown service"* ]]
}

@test "blue-zone install:: dry-run stages selected service files" {
	run env \
		REPO_ROOT="${REPO_ROOT}" \
		LOCAL_CONFIG_DIR="${LOCAL_CONFIG_DIR}" \
		SSH_KEYS_DIR="${SSH_KEYS_DIR}" \
		"${ENTRY}" install 201 --forgejo --frigate --dry-run
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"Docker CE"* ]]
	[[ "${output}" == *"/opt/blue-zone/data/forgejo"* ]]
	[[ "${output}" == *"config/service/frigate/config.yaml"* ]]
}
