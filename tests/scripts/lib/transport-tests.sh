#!/usr/bin/env bats

setup_file() {
	load ../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../helpers.sh
	load ../../mocks.sh
	_setup_ssh_keys_tmpdir
	_setup_local_config
	_setup_fake_root
	_install_ssh
	GUEST_NAME="test-guest"
	GUEST_USER="root"
	export GUEST_NAME GUEST_USER
	source "${REPO_ROOT}/scripts/lib/common.sh"

	return 0
}

# Write a guest config with a static address for the derived SSH config.
#
# Inputs:
# - $1: guest name, also the OpenSSH Host alias
# - $2: IPv4 address without a prefix
#
# Side Effects:
# - Writes hosts/<alias>/guests/101/config.json under BLUE_ZONE_HOME
#
# Returns:
# - 0 when the config is written
_write_static_guest_config() {
	local name="$1"
	local ip="$2"

	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/101"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/101/config.json" <<EOF
{
  "type": "debian",
  "name": "${name}",
  "ip": "${ip}/24",
  "gateway": "203.0.113.1"
}
EOF

	return 0
}

@test "ssh_config_hostname:: resolves HostName through the mocked ssh -G path" {
	run ssh_config_hostname test-guest
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "203.0.113.50" ]]
}

@test "require_ssh_config_host:: fails when HostName equals the alias" {
	cat >"${HOME}/.ssh/config" <<'EOF'
Host bare-alias
  User root
EOF

	run require_ssh_config_host bare-alias
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"HostName"* ]]
}

@test "remote_shell_cmd:: shell-escapes every argument" {
	run remote_shell_cmd printf '%s' "two words"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "$(printf '%q %q %q' printf '%s' "two words")" ]]
}

@test "bundle_files_to_temp:: concatenates inputs and leaves a readable file" {
	local one="${BATS_TEST_TMPDIR}/one.sh"
	local two="${BATS_TEST_TMPDIR}/two.sh"
	printf 'one\n' >"${one}"
	printf 'two\n' >"${two}"

	run bundle_files_to_temp "${one}" "${two}"
	[[ "${status}" -eq 0 ]]
	local temp="${output}"
	[[ -f "${temp}" ]]
	[[ "$(cat "${temp}")" == "$(printf 'one\ntwo\n')" ]]
	rm -f "${temp}"
}

@test "pve_ssh:: passes shared options and the derived config under blue-zone home" {
	PVE_HOST="test-pve"
	export PVE_HOST

	run pve_ssh "true"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"ssh mock"* ]]
	[[ "${output}" == *"<-o>"* ]]
	[[ "${output}" == *"<BatchMode=yes>"* ]]
	[[ "${output}" == *"<ConnectTimeout=10>"* ]]
	[[ "${output}" == *"<-F>"* ]]
	[[ "${output}" == *"<${BLUE_ZONE_HOME}/ssh/config>"* ]]
	[[ "${output}" == *"<test-pve>"* ]]
	[[ "${output}" == *"<bash>"* ]]
	[[ "${output}" == *"<-s>"* ]]
}

@test "remote_ssh:: runs ssh with -F under blue-zone home" {
	run remote_ssh root test-guest true
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"<-F>"* ]]
	[[ "${output}" == *"<${BLUE_ZONE_HOME}/ssh/config>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
}

@test "write_ssh_config:: derives the bundle config and leaves the operator config alone" {
	_write_static_guest_config auto-guest 203.0.113.80
	local operator_before
	operator_before="$(cat "${HOME}/.ssh/config")"

	run write_ssh_config
	[[ "${status}" -eq 0 ]]
	local config="${BLUE_ZONE_HOME}/ssh/config"
	grep -Fxq "UserKnownHostsFile \"${BLUE_ZONE_HOME}/ssh/known_hosts\"" "${config}"
	grep -Fxq "Include \"${HOME}/.ssh/config\"" "${config}"
	grep -Fxq 'Host auto-guest' "${config}"
	grep -Fxq '  HostName 203.0.113.80' "${config}"
	grep -Fxq "  IdentityFile \"${SSH_KEYS_DIR}/blue-zone_ed25519\"" "${config}"
	grep -Fxq '  KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512' "${config}"
	[[ "$(cat "${HOME}/.ssh/config")" == "${operator_before}" ]]

	run ! grep -Fq 'BEGIN blue-zone' "${HOME}/.ssh/config"
}

@test "require_ssh_config_host:: accepts a guest whose static address is in the derived config" {
	_write_static_guest_config auto-guest 203.0.113.80

	run require_ssh_config_host auto-guest
	[[ "${status}" -eq 0 ]]
	[[ "$(ssh_config_hostname auto-guest)" == "203.0.113.80" ]]
}

@test "ssh_config_hostname:: an operator Host block still wins over the derived guest block" {
	_write_static_guest_config auto-guest 203.0.113.80
	cat >"${HOME}/.ssh/config" <<'EOF'
Host auto-guest
  HostName 203.0.113.60
  User root
EOF

	[[ "$(ssh_config_hostname auto-guest)" == "203.0.113.60" ]]
}

@test "build_guest_ssh_args:: uses -F under blue-zone home with the lab key" {
	build_guest_ssh_args
	local joined="${GUEST_SSH_ARGS[*]}"
	[[ "${joined}" == *"-F ${BLUE_ZONE_HOME}/ssh/config"* ]]
	[[ "${joined}" == *"-i ${SSH_KEYS_DIR}/blue-zone_ed25519"* ]]
	[[ "${joined}" == *"StrictHostKeyChecking=accept-new"* ]]
	[[ "${joined}" == *"BatchMode=yes"* ]]
	[[ "${joined}" == *"ConnectTimeout=10"* ]]
	[[ "${joined}" == *"KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512"* ]]
}

@test "build_guest_ssh_args:: fails when the lab key is missing" {
	rm -f "${SSH_KEYS_DIR}/blue-zone_ed25519"

	run build_guest_ssh_args
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"shared SSH key missing"* ]]
}

@test "reset_known_host:: skips when the bundle known_hosts file is absent" {
	run reset_known_host test-guest
	[[ "${status}" -eq 0 ]]
	[[ ! -e "${BLUE_ZONE_HOME}/ssh/known_hosts" ]]
}

@test "reset_known_host:: removes a pinned host from the bundle known_hosts file" {
	mkdir -p "${BLUE_ZONE_HOME}/ssh"
	: >"${BLUE_ZONE_HOME}/ssh/known_hosts"
	_write_fake_bin ssh-keygen <<'INNER'
case "${1:-}" in
-F | -R) exit 0 ;;
esac

exit 1
INNER

	run reset_known_host test-guest
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "ssh-keygen <-R> <test-guest> <-f> <${BLUE_ZONE_HOME}/ssh/known_hosts>"
}

@test "ensure_ssh_key:: reuses an existing shared lab key pair" {
	run ensure_ssh_key
	[[ "${status}" -eq 0 ]]
	[[ -f "${SSH_KEYS_DIR}/blue-zone_ed25519" ]]
	[[ -f "${SSH_KEYS_DIR}/blue-zone_ed25519.pub" ]]
}

@test "ensure_ssh_key:: derives a missing .pub from the private key" {
	rm -f "${SSH_KEYS_DIR}/blue-zone_ed25519.pub"
	_write_fake_bin ssh-keygen <<'INNER'
if [[ "${1:-}" == "-y" ]]; then
	printf 'ssh-ed25519 AAAA derived\n'
	exit 0
fi

exit 1
INNER

	run ensure_ssh_key
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "ssh-keygen <-y> <-f> <${SSH_KEYS_DIR}/blue-zone_ed25519>"
	[[ "$(cat "${SSH_KEYS_DIR}/blue-zone_ed25519.pub")" == "ssh-ed25519 AAAA derived" ]]
}

@test "ensure_ssh_key:: creates its missing key directory" {
	rm -rf -- "${SSH_KEYS_DIR}"
	_write_fake_bin ssh-keygen <<'EOF'
key_path=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-f" ]]; then
		key_path="${argument}"
	fi
	previous="${argument}"
done
[[ -d "${key_path%/*}" ]] || exit 1
printf 'private\n' >"${key_path}"
printf 'ssh-ed25519 AAAA test\n' >"${key_path}.pub"
EOF

	run ensure_ssh_key
	[[ "${status}" -eq 0 ]]
	[[ -f "${SSH_KEYS_DIR}/blue-zone_ed25519" ]]
	[[ -f "${SSH_KEYS_DIR}/blue-zone_ed25519.pub" ]]
	[[ "$(stat -c '%a' "${SSH_KEYS_DIR}")" == "700" ]]
}

@test "guest_ssh_pubkey_base64:: encodes the shared lab public key" {
	run guest_ssh_pubkey_base64
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "$(base64 <"${SSH_KEYS_DIR}/blue-zone_ed25519.pub" | tr -d '\n')" ]]
}

@test "remote_ssh_stdin:: omits -n so callers can feed remote stdin" {
	source /dev/stdin <<'EOF'
ssh() {
	printf '<%s>\n' "$@"

	return 0
}
EOF
	export -f ssh

	run remote_ssh_stdin "root" "test-guest" tee /tmp/out
	[[ "${status}" -eq 0 ]]
	[[ "${output}" != *"<-n>"* ]]
	[[ "${output}" == *"<-l>"* ]]
	[[ "${output}" == *"<root>"* ]]
	[[ "${output}" == *"<test-guest>"* ]]
}
