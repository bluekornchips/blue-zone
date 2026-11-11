#!/usr/bin/env bats
#
# Tests for scripts/bin/shodan-audit.sh
#

setup_file() {
	load ../../helpers.sh
	_setup_file bin/shodan-audit.sh

	return 0
}

setup() {
	load ../../helpers.sh
	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/blue-zone"
	TMPDIR="${BATS_TEST_TMPDIR}"
	export BLUE_ZONE_HOME TMPDIR
	source "${SCRIPT}"
	unset SHODAN_API_KEY

	return 0
}

@test "usage:: prints help text" {
	run usage
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"Usage:"* ]]
	[[ "${output}" == *"SHODAN_API_KEY"* ]]
	[[ "${output}" == *"--scan"* ]]
}

@test "validate_config:: fails without SHODAN_API_KEY" {
	run validate_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SHODAN_API_KEY is required"* ]]
}

@test "validate_config:: passes when SHODAN_API_KEY is set" {
	SHODAN_API_KEY="test-key"
	export SHODAN_API_KEY

	run validate_config
	[[ "${status}" -eq 0 ]]
}

@test "validate_config:: rejects CHANGEME SHODAN_API_KEY" {
	SHODAN_API_KEY="CHANGEME"
	export SHODAN_API_KEY

	run validate_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must not be CHANGEME"* ]]
}

@test "validate_config:: loads SHODAN_API_KEY from the blue-zone home secrets file" {
	mkdir -p "${BLUE_ZONE_HOME}/shodan"
	printf 'SHODAN_API_KEY=file-key\n' >"${BLUE_ZONE_HOME}/shodan/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/shodan/secrets.env"

	validate_config
	write_key_config
	grep -Fxq 'data-urlencode = "key=file-key"' "${SHODAN_KEY_CONFIG}"
}

@test "validate_config:: rejects a shodan secrets file that is not mode 0600" {
	mkdir -p "${BLUE_ZONE_HOME}/shodan"
	printf 'SHODAN_API_KEY=file-key\n' >"${BLUE_ZONE_HOME}/shodan/secrets.env"
	chmod 0644 "${BLUE_ZONE_HOME}/shodan/secrets.env"

	run validate_config
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must be mode 0600"* ]]
}

@test "shodan_get:: sends the key through curl -K and keeps it off argv" {
	_setup_fake_root
	_write_fake_bin curl <<'INNER'
printf '%s\n' "$@" >"${FAKE_ROOT}/curl-args"
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-K" ]]; then
		cp "${argument}" "${FAKE_ROOT}/curl-config.seen"
	fi

	previous="${argument}"
done

printf '{}'
INNER
	SHODAN_API_KEY="test-key"
	export SHODAN_API_KEY
	write_key_config

	run shodan_get /api-info
	[[ "${status}" -eq 0 ]]
	grep -Fxq -- '-K' "${FAKE_ROOT}/curl-args"

	run ! grep -Fq -- 'test-key' "${FAKE_ROOT}/curl-args"
	grep -Fxq 'data-urlencode = "key=test-key"' "${FAKE_ROOT}/curl-config.seen"
}

@test "validate_ipv4:: accepts a valid address" {
	run validate_ipv4 203.0.113.25
	[[ "${status}" -eq 0 ]]
}

@test "validate_ipv4:: rejects invalid addresses" {
	run validate_ipv4 203.0.113.256
	[[ "${status}" -eq 1 ]]

	run validate_ipv4 203.00.113.25
	[[ "${status}" -eq 1 ]]

	run validate_ipv4 not-an-ip
	[[ "${status}" -eq 1 ]]

	run validate_ipv4 1.2.3
	[[ "${status}" -eq 1 ]]
}

@test "check_dependencies:: passes when curl and jq exist" {
	run check_dependencies
	[[ "${status}" -eq 0 ]]
}

@test "main:: --help returns success" {
	run main --help
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"Usage:"* ]]
}

@test "main:: unknown option fails" {
	run main --nope
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unknown option"* ]]
}

@test "main:: fails without SHODAN_API_KEY" {
	run main 203.0.113.25
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SHODAN_API_KEY is required"* ]]
}
