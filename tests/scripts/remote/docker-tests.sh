#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	DOCKER_SCRIPT="${REPO_ROOT}/scripts/remote/docker.sh"
	_setup_fake_root
	APT_KEYRINGS_DIR="${FAKE_ROOT}/etc/apt/keyrings"
	APT_SOURCES_DIR="${FAKE_ROOT}/etc/apt/sources.list.d"
	OS_RELEASE_FILE="${FAKE_ROOT}/etc/os-release"
	mkdir -p "${APT_KEYRINGS_DIR}" "${APT_SOURCES_DIR}"
	printf 'VERSION_CODENAME=bookworm\n' >"${OS_RELEASE_FILE}"
	_install_docker_commands

	return 0
}

_install_docker_commands() {
	_write_fake_bin dpkg <<'INNER'
if [[ "${1:-}" == "-s" && "${2:-}" == "docker-ce" ]]; then
	exit "${DPKG_DOCKER_STATUS:-1}"
fi
if [[ "${1:-}" == "--print-architecture" ]]; then
	printf 'amd64\n'
fi
INNER

	_write_fake_bin docker <<'INNER'
exit "${DOCKER_COMPOSE_STATUS:-0}"
INNER

	_write_fake_bin apt-get <<'INNER'
exit "${APT_GET_STATUS:-0}"
INNER

	_write_fake_bin install <<'INNER'
exit 0
INNER

	_write_fake_bin curl <<'INNER'
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-o" ]]; then
		output="${argument}"
	fi
	previous="${argument}"
done
: >"${output}"
INNER

	_write_fake_bin systemctl <<'INNER'
exit 0
INNER

	return 0
}

_run_docker_install() {
	_load_default_values
	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${APT_SOURCES_DIR}" \
		OS_RELEASE_FILE="${OS_RELEASE_FILE}" \
		APT_LOCK_WAIT_SECONDS=90 \
		DPKG_DOCKER_STATUS="${DPKG_DOCKER_STATUS:-1}" \
		APT_GET_STATUS="${APT_GET_STATUS:-0}" \
		DOCKER_COMPOSE_STATUS="${DOCKER_COMPOSE_STATUS:-0}" \
		bash <(cat "${DEFAULT_VALUES_FILES[@]}" "${DOCKER_SCRIPT}")

	return 0
}

@test "docker.sh:: skips when Docker Compose is ready" {
	DPKG_DOCKER_STATUS=0
	export DPKG_DOCKER_STATUS

	_run_docker_install
	[[ "${status}" -eq 0 ]]
	run grep -Fq -- "apt-get" "${FAKE_ROOT}/calls.log"
	[[ "${status}" -ne 0 ]]
}

@test "docker.sh:: installs packages and writes the repo key" {
	_run_docker_install
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "DPkg::Lock::Timeout=90" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "docker-compose-plugin" "${FAKE_ROOT}/calls.log"
	_assert_fake_call "systemctl <enable> <--now> <docker>" "${FAKE_ROOT}/calls.log"
	[[ -f "${APT_KEYRINGS_DIR}/docker.asc" ]]
	[[ -f "${APT_SOURCES_DIR}/docker.sources" ]]
}

@test "docker.sh:: stops when apt fails" {
	APT_GET_STATUS=1
	export APT_GET_STATUS

	_run_docker_install
	[[ "${status}" -eq 1 ]]
	run grep -Fq -- "systemctl" "${FAKE_ROOT}/calls.log"
	[[ "${status}" -ne 0 ]]
}
