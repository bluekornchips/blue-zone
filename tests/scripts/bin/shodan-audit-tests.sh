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
