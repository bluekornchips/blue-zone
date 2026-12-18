#!/usr/bin/env bats

# Each @test runs in its own process, so SC2031 reports globals that another test sets.
# shellcheck disable=SC2031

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
	source "${REPO_ROOT}/scripts/lib/common.sh"
	source "${REPO_ROOT}/scripts/lib/services.sh"
	DRY_RUN="false"
	export DRY_RUN

	return 0
}

usage() {
	printf 'usage mock\n'
	return 0
}

@test "blue_zone_home:: defaults under HOME/.config/blue-zone and honors overrides" {
	unset BLUE_ZONE_HOME
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run blue_zone_home
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/.config/blue-zone" ]]

	BLUE_ZONE_HOME="${BATS_TEST_TMPDIR}/explicit-home"
	export BLUE_ZONE_HOME
	run blue_zone_home
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${BLUE_ZONE_HOME}" ]]
}

@test "default_backups_dir:: defaults under ~/.config/blue-zone/hosts/<alias>/backups" {
	unset BLUE_ZONE_HOME
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run default_backups_dir test-pve
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/.config/blue-zone/hosts/test-pve/backups" ]]
}

@test "blue_zone_ssh_keys_home:: defaults under ~/.config/blue-zone/ssh" {
	local home="${BATS_TEST_TMPDIR}/home"
	local custom_keys="${BATS_TEST_TMPDIR}/custom-keys"

	run env -u SSH_KEYS_DIR -u BLUE_ZONE_HOME \
		HOME="${home}" bash -c '
		source "'"${REPO_ROOT}"'/scripts/lib/common.sh"
		blue_zone_ssh_keys_home
	'
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${home}/.config/blue-zone/ssh" ]]

	run env SSH_KEYS_DIR="${custom_keys}" HOME="${home}" bash -c '
		source "'"${REPO_ROOT}"'/scripts/lib/common.sh"
		blue_zone_ssh_keys_home
	'
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${custom_keys}" ]]
}

@test "guest_config_path:: uses hosts/<alias>/guests/<vmid>/config.json under blue-zone home" {
	unset BLUE_ZONE_HOME
	HOME="${BATS_TEST_TMPDIR}/home"
	export HOME

	run guest_config_path test-pve 100
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "${HOME}/.config/blue-zone/hosts/test-pve/guests/100/config.json" ]]
}

@test "load_guest_config:: exports validated guest facts" {
	load_guest_config test-pve 100
	[[ "${GUEST_TYPE}" == "debian" ]]
	[[ "${PVE_HOST}" == "test-pve" ]]
	[[ "${GUEST_NAME}" == "test-guest" ]]
	[[ "${GUEST_USER}" == "root" ]]
	[[ "${GUEST_VMID}" == "100" ]]
}

@test "load_guest_config:: rejects missing required fields" {
	printf '{"type":"debian","name":"","storage":"local-lvm"}\n' \
		>"${LOCAL_CONFIG_FILE}"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"required"* ]]
}

@test "load_guest_config:: ignores unknown Debian fields" {
	printf '{"type":"debian","name":"test-guest","unknown_field":"unused"}\n' \
		>"${LOCAL_CONFIG_FILE}"

	load_guest_config test-pve 100
	[[ "${GUEST_USER}" == "root" ]]
}

@test "load_guest_config:: rejects guest and template ID collision" {
	printf '{"type":"debian","name":"test-guest","template":100}\n' \
		>"${LOCAL_CONFIG_FILE}"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cannot equal"* ]]
}

@test "load_guest_config:: loads lxc lmstudio profile defaults" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "lmstudio",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.52/24",
  "gateway": "203.0.113.1"
}
EOF

	load_guest_config test-pve 100
	[[ "${GUEST_TYPE}" == "lxc" ]]
	[[ "${LXC_PROFILE}" == "lmstudio" ]]
	[[ "${LXC_BRIDGE}" == "vmbr0" ]]
	[[ "${MEMORY_MB}" == "16384" ]]
	[[ "${CORES}" == "4" ]]
	[[ "${LXC_ROOTFS_GB}" == "8" ]]
	[[ "${LXC_STATE_PATH}" == "/var/lib/blue-zone/guests/100/lmstudio" ]]
	[[ "${GUEST_USER}" == "root" ]]
}

@test "load_guest_config:: loads lxc syncthing profile defaults" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "syncthing",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.53/24",
  "gateway": "203.0.113.1"
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/syncthing"
	printf 'SYNCTHING_GUI_PASSWORD=secret\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/syncthing/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/syncthing/secrets.env"

	load_guest_config test-pve 100
	[[ "${GUEST_TYPE}" == "lxc" ]]
	[[ "${LXC_PROFILE}" == "syncthing" ]]
	[[ "${MEMORY_MB}" == "512" ]]
	[[ "${CORES}" == "1" ]]
	[[ "${LXC_ROOTFS_GB}" == "4" ]]
	[[ "${LXC_STATE_PATH}" == "/var/lib/blue-zone/guests/100/syncthing" ]]
	[[ "${SYNCTHING_GUI_PASSWORD}" == "secret" ]]
}

@test "load_guest_config:: ignores unknown LXC fields" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "lmstudio",
  "name": "test-guest",
  "unknown_field": "unused",
  "bridge": "vmbr0",
  "ip": "203.0.113.52/24",
  "gateway": "203.0.113.1"
}
EOF

	load_guest_config test-pve 100
	[[ "${GUEST_USER}" == "root" ]]
}

@test "load_guest_config:: loads lxc tailscale profile defaults" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale"
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	load_guest_config test-pve 100
	[[ "${LXC_PROFILE}" == "tailscale" ]]
	[[ "${MEMORY_MB}" == "512" ]]
	[[ "${LXC_ROOTFS_GB}" == "4" ]]
	[[ "${TS_AUTHKEY}" == "tskey-test" ]]
	[[ "${SERVICES}" == "" ]]
	[[ "${GUEST_USER}" == "root" ]]
}

@test "load_guest_config:: loads services exit and frigate from an object" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": {
    "exit": true,
    "frigate": 200
  }
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	load_guest_config test-pve 100
	[[ "${SERVICES}" == "exit,frigate:200" ]]
	[[ "${LAN_CIDR}" == "203.0.113.0/24" ]]
	[[ "${FRIGATE_VMID}" == "200" ]]
}

@test "load_guest_config:: loads Mullvad as an exit-only profile" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "mullvad",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/mullvad"
}
EOF
	# shellcheck disable=SC2031
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/mullvad"
	# shellcheck disable=SC2031
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/mullvad/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/mullvad/secrets.env"

	load_guest_config test-pve 100
	[[ "${LXC_PROFILE}" == "mullvad" ]]
	[[ "${SERVICES}" == "exit" ]]
	[[ "${LAN_CIDR}" == "203.0.113.0/24" ]]
}

@test "load_guest_config:: loads lxc webhost profile defaults and secrets" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "webhost",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.55/24",
  "gateway": "203.0.113.1"
}
EOF
	# shellcheck disable=SC2031
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/webhost"
	# shellcheck disable=SC2031
	printf 'TS_AUTHKEY=tskey-webhost\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/webhost/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/webhost/secrets.env"

	load_guest_config test-pve 100
	[[ "${LXC_PROFILE}" == "webhost" ]]
	[[ "${MEMORY_MB}" == "2048" ]]
	[[ "${CORES}" == "2" ]]
	[[ "${LXC_ROOTFS_GB}" == "16" ]]
	[[ "${LXC_STATE_PATH}" == "/var/lib/blue-zone/guests/100/webhost" ]]
	[[ "${TS_AUTHKEY}" == "tskey-webhost" ]]
	[[ "${SERVICES}" == "" ]]
	[[ "${WEBHOST_PORT}" == "4173" ]]
	[[ "${WEBHOST_HEALTH_PATH}" == "/api/health" ]]
	[[ "${WEBHOST_MODE}" == "serve" ]]
}

@test "load_guest_config:: loads custom webhost port, health_path, and funnel mode" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "webhost",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.55/24",
  "gateway": "203.0.113.1",
  "webhost": {
    "port": 8080,
    "health_path": "/healthz",
    "mode": "funnel"
  }
}
EOF

	load_guest_config test-pve 100
	[[ "${WEBHOST_PORT}" == "8080" ]]
	[[ "${WEBHOST_HEALTH_PATH}" == "/healthz" ]]
	[[ "${WEBHOST_MODE}" == "funnel" ]]
}

@test "load_guest_config:: rejects invalid webhost mode" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "webhost",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.55/24",
  "gateway": "203.0.113.1",
  "webhost": {
    "mode": "open"
  }
}
EOF

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"serve or funnel"* ]]
}

@test "load_guest_config:: defaults exit to false and skips frigate when absent" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": {}
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	load_guest_config test-pve 100
	[[ "${SERVICES}" == "" ]]
	[[ "${LAN_CIDR}" == "" ]]
	[[ "${FRIGATE_VMID}" == "" ]]
}

@test "load_guest_config:: rejects services given as an array" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": ["exit", "frigate"]
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"services must be an object"* ]]
}

@test "load_guest_config:: rejects a non-boolean services.exit" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": {
    "exit": 1
  }
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"services.exit must be true or false"* ]]
}

@test "load_guest_config:: rejects a non-integer services.frigate" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": {
    "frigate": "abc"
  }
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"services.frigate must be an integer VMID"* ]]
}

@test "guest_lan_ip:: returns the guest LAN address without CIDR" {
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/200"
	cat >"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/200/config.json" <<'EOF'
{
  "type": "debian",
  "name": "frigate-guest",
  "ip": "203.0.113.10/24",
  "gateway": "203.0.113.1"
}
EOF

	run guest_lan_ip test-pve 200
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "203.0.113.10" ]]
}

@test "guest_lan_ip:: fails when the guest config is missing" {
	run guest_lan_ip test-pve 999
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing"* ]]
}

@test "load_guest_config:: rejects unknown services entry" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "lxc",
  "profile": "tailscale",
  "name": "test-guest",
  "bridge": "vmbr0",
  "ip": "203.0.113.51/24",
  "gateway": "203.0.113.1",
  "state_path": "/var/lib/blue-zone/guests/100/tailscale",
  "services": {
    "serve": 1
  }
}
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale"
	printf 'TS_AUTHKEY=tskey-test\n' \
		>"${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"
	chmod 0600 "${BLUE_ZONE_HOME}/hosts/${TEST_PVE_HOST}/guests/100/tailscale/secrets.env"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unsupported service"* ]]
}

@test "load_guest_config:: requires two nics for opnsense" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "opnsense",
  "name": "test-guest",
  "template": 9100,
  "nics": [{"bridge": "vmbr0"}]
}
EOF

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"two nics"* ]]
}

@test "load_guest_config:: ignores unknown OPNsense fields" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "opnsense",
  "name": "test-guest",
  "unknown_field": "unused",
  "template": 9100,
  "nics": [
    {"bridge": "vmbr0", "model": "virtio"},
    {"bridge": "vmbr1", "model": "virtio"}
  ]
}
EOF

	load_guest_config test-pve 100
	[[ -z "${GUEST_USER}" ]]
}

@test "load_guest_config:: loads opnsense nics and startup" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "opnsense",
  "name": "test-guest",
  "template": 9100,
  "nics": [
    {"bridge": "vmbr0", "model": "virtio", "queues": 2},
    {"bridge": "vmbr1", "model": "virtio", "tag": 20}
  ]
}
EOF

	load_guest_config test-pve 100
	[[ "${GUEST_TYPE}" == "opnsense" ]]
	[[ "${MEMORY_MB}" == "4096" ]]
	[[ "${CORES}" == "2" ]]
	[[ "${GUEST_STARTUP}" == "order=1" ]]
	[[ "${GUEST_NICS_JSON}" == *"vmbr0"* ]]
	[[ "${GUEST_NICS_JSON}" == *"vmbr1"* ]]
	[[ "${GUEST_NICS_JSON}" == *"queues"* ]]
	[[ "${GUEST_NICS_JSON}" == *"tag"* ]]
}

@test "load_guest_config:: rejects invalid opnsense nic queues" {
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "opnsense",
  "name": "test-guest",
  "template": 9100,
  "nics": [
    {"bridge": "vmbr0", "queues": 0},
    {"bridge": "vmbr1"}
  ]
}
EOF

	run load_guest_config test-pve 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"queues"* ]]
}

@test "load_guest_config:: rejects SSH aliases without HostName" {
	cat >"${HOME}/.ssh/config" <<'EOF'
Host bare-alias
  User root
EOF
	mkdir -p "${BLUE_ZONE_HOME}/hosts/bare-alias/guests/100"
	printf '{"type":"debian","name":"test-guest"}\n' \
		>"${BLUE_ZONE_HOME}/hosts/bare-alias/guests/100/config.json"

	run load_guest_config bare-alias 100
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"HostName"* ]]
}

@test "load_guest_config:: writes a guest Host block to the derived config only" {
	local operator_before
	operator_before="$(cat "${HOME}/.ssh/config")"
	cat >"${LOCAL_CONFIG_FILE}" <<'EOF'
{
  "type": "debian",
  "name": "fresh-guest",
  "ip": "203.0.113.88/24",
  "gateway": "203.0.113.1"
}
EOF

	run load_guest_config test-pve 100
	[[ "${status}" -eq 0 ]]
	grep -Fxq 'Host fresh-guest' "${BLUE_ZONE_HOME}/ssh/config"
	grep -Fxq '  HostName 203.0.113.88' "${BLUE_ZONE_HOME}/ssh/config"
	[[ "$(cat "${HOME}/.ssh/config")" == "${operator_before}" ]]
	[[ "$(ssh_config_hostname fresh-guest)" == "203.0.113.88" ]]
}

@test "load_guest_config:: does not create the lab key" {
	rm -f "${SSH_KEYS_DIR}/blue-zone_ed25519" "${SSH_KEYS_DIR}/blue-zone_ed25519.pub"

	run load_guest_config test-pve 100
	[[ "${status}" -eq 0 ]]
	[[ ! -e "${SSH_KEYS_DIR}/blue-zone_ed25519" ]]
	[[ ! -e "${SSH_KEYS_DIR}/blue-zone_ed25519.pub" ]]
}

@test "load_secrets_env:: rejects a file that is not mode 0600" {
	local secrets="${BATS_TEST_TMPDIR}/secrets.env"
	printf 'SMTP_PASSWORD=real-secret\n' >"${secrets}"
	chmod 0644 "${secrets}"

	run load_secrets_env "${secrets}"
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must be mode 0600"* ]]
}

@test "load_secrets_env:: exports values literally without running command substitution" {
	local marker="${BATS_TEST_TMPDIR}/marker"
	local secrets="${BATS_TEST_TMPDIR}/secrets.env"
	printf 'PLAIN=plain-value\nSUBST=$(touch %s)\nTICK=`touch %s`\n' "${marker}" "${marker}" >"${secrets}"
	chmod 0600 "${secrets}"

	load_secrets_env "${secrets}"
	[[ "${PLAIN}" == "plain-value" ]]
	[[ "${SUBST}" == "\$(touch ${marker})" ]]
	[[ "${TICK}" == "\`touch ${marker}\`" ]]
	[[ ! -e "${marker}" ]]
}

@test "sha256_file:: prints the SHA-256 digest of the file contents" {
	printf 'hello\n' >"${BATS_TEST_TMPDIR}/digest.txt"

	run sha256_file "${BATS_TEST_TMPDIR}/digest.txt"
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03" ]]
}

@test "remote_ssh:: passes exact SSH option arguments with config file" {
	_setup_fake_root
	_write_fake_bin ssh <<'EOF'
printf '<%s>\n' "$@"
EOF
	local key_path="${SSH_KEYS_DIR}/blue-zone_ed25519"

	run remote_ssh "root" "test-guest" printf '%s' "two words"
	[[ "${status}" -eq 0 ]]
	local expected
	expected="$(printf '<%s>\n' \
		-n \
		-o \
		BatchMode=yes \
		-o \
		ConnectTimeout=10 \
		-o \
		StrictHostKeyChecking=accept-new \
		-o \
		KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512 \
		-F \
		"${BLUE_ZONE_HOME}/ssh/config" \
		-i \
		"${key_path}" \
		-l \
		root \
		test-guest \
		"$(remote_shell_cmd printf '%s' "two words")")"
	[[ "${output}" == "${expected}" ]]
}

@test "remote_ssh_tty:: forces pty allocation with -t before the other options" {
	_setup_fake_root
	_write_fake_bin ssh <<'EOF'
printf '<%s>\n' "$@"
EOF
	local key_path="${SSH_KEYS_DIR}/blue-zone_ed25519"

	run remote_ssh_tty "root" "test-guest" true
	[[ "${status}" -eq 0 ]]
	local expected
	expected="$(printf '<%s>\n' \
		-t \
		-n \
		-o \
		BatchMode=yes \
		-o \
		ConnectTimeout=10 \
		-o \
		StrictHostKeyChecking=accept-new \
		-o \
		KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512 \
		-F \
		"${BLUE_ZONE_HOME}/ssh/config" \
		-i \
		"${key_path}" \
		-l \
		root \
		test-guest \
		true)"
	[[ "${output}" == "${expected}" ]]
}

@test "services:: install list matches the on-disk service directories" {
	local supported
	supported="$(printf '%s\n' "${SUPPORTED_INSTALL_SERVICES[@]}" | LC_ALL=C sort)"

	local on_disk
	on_disk="$(cd "${REPO_ROOT}/config/service" && printf '%s\n' */ | sed 's:/$::' | LC_ALL=C sort)"
	[[ "${on_disk}" == "${supported}" ]]
}

@test "services:: compose files validate when integration checks are enabled" {
	[[ "${BLUE_ZONE_INTEGRATION:-}" == "1" ]] || skip "set BLUE_ZONE_INTEGRATION=1"
	command -v docker >/dev/null 2>&1 || skip "docker not available"

	local service
	for service in "${SUPPORTED_INSTALL_SERVICES[@]}"; do
		run docker compose -f "${REPO_ROOT}/config/service/${service}/docker-compose.yaml" config --services
		[[ "${status}" -eq 0 ]]
		[[ "${output}" == "${service}" ]]
	done
}
