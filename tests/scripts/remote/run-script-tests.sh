#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	RUN_SCRIPT="${REPO_ROOT}/scripts/remote/run-script.sh"
	_setup_fake_root

	return 0
}

@test "run-script.sh:: removes the decoded temp file after success" {
	local payload
	# Payload text must keep $1 for the guest script.
	payload="$(
		cat <<'PAYLOAD' | base64 | tr -d '\n'
#!/usr/bin/env bash
printf "ok-arg=%s\n" "$1"
PAYLOAD
	)"
	local before
	before="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'blue-zone-remote.*' 2>/dev/null | LC_ALL=C sort)"

	run env PATH="${FAKE_ROOT}/bin:${PATH}" bash "${RUN_SCRIPT}" "${payload}" hello
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "ok-arg=hello" ]]
	local after
	after="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'blue-zone-remote.*' 2>/dev/null | LC_ALL=C sort)"
	[[ "${after}" == "${before}" ]]
}

@test "run-script.sh:: removes the decoded temp file after failure" {
	local payload
	payload="$(printf '#!/usr/bin/env bash\nexit 42\n' | base64 | tr -d '\n')"
	local before
	before="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'blue-zone-remote.*' 2>/dev/null | LC_ALL=C sort)"

	run env PATH="${FAKE_ROOT}/bin:${PATH}" bash "${RUN_SCRIPT}" "${payload}"
	[[ "${status}" -eq 42 ]]
	local after
	after="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'blue-zone-remote.*' 2>/dev/null | LC_ALL=C sort)"
	[[ "${after}" == "${before}" ]]
}
