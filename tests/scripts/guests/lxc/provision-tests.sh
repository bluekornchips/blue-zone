#!/usr/bin/env bats

# Each @test runs in its own process, so SC2031 reports globals that another test sets.
# shellcheck disable=SC2031

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	PROVISION="${REPO_ROOT}/scripts/guests/lxc/provision.sh"
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/lxc"
	HOST_DEV_ROOT="${FAKE_ROOT}/hostdev"
	STATE_ROOT="${FAKE_ROOT}/var/lib/blue-zone/guests"
	mkdir -p "${CONF_DIR}" "${HOST_DEV_ROOT}/dev/net" "${STATE_ROOT}"
	MOCK_PUBKEY_LINE='ssh-ed25519 AAAAC3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAAIG1vY2stZ3Vlc3Qta2V5IG1vY2s='
	PUBKEY_BASE64="$(printf '%s' "${MOCK_PUBKEY_LINE}" | base64 | tr -d '\n')"
	MEMORY_MB=512
	CORES=1
	STATIC_IP="203.0.113.51/24"
	GATEWAY="203.0.113.1"
	LXC_PROFILE="tailscale"
	LXC_BRIDGE="vmbr0"
	LXC_OSTEMPLATE="local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
	LXC_STATE_PATH="${STATE_ROOT}/101/tailscale"
	LXC_ROOTFS_GB=4
	LXC_STATE_ROOT="${STATE_ROOT}"
	TS_AUTHKEY="tskey-auth-test"
	TS_EXTRA_ARGS="--advertise-exit-node"
	export CONF_DIR HOST_DEV_ROOT PUBKEY_BASE64 MEMORY_MB CORES STATIC_IP GATEWAY
	export LXC_PROFILE LXC_BRIDGE LXC_OSTEMPLATE LXC_STATE_PATH LXC_ROOTFS_GB
	export LXC_STATE_ROOT
	export TS_AUTHKEY TS_EXTRA_ARGS
	SYNCTHING_GUI_PASSWORD="test-gui-password"
	export SYNCTHING_GUI_PASSWORD
	: >"${HOST_DEV_ROOT}/dev/net/tun"
	_install_pct
	_install_nvidia_smi
	_write_fake_bin chown <<'EOF'
exit 0
EOF

	return 0
}

_install_nvidia_smi() {
	_write_fake_bin nvidia-smi <<'EOF'
if [[ "${1:-}" == --query-gpu=* ]]; then
	printf '570.86.16\n'
	exit 0
fi
exit 0
EOF

	return 0
}

_install_pct() {
	_write_fake_bin pct <<'EOF'
cmd="${1:-}"
id="${2:-}"
cfg="${CONF_DIR}/${id}.config"
case "${cmd}" in
config)
	[[ "${PCT_QUERY_ERROR_ID:-}" == "${id}" ]] && { echo "query transport failed" >&2; exit 1; }
	[[ -f "${cfg}" ]] || { echo "Configuration file 'xxx' does not exist" >&2; exit 1; }
	cat "${cfg}"
	;;
create)
	hostname="guest"
	memory="512"
	cores="1"
	net0=""
	features=""
	prev=""
	for a in "$@"; do
		case "${prev}" in
		--hostname) hostname="${a}" ;;
		--memory) memory="${a}" ;;
		--cores) cores="${a}" ;;
		--net0) net0="${a}" ;;
		--features) features="${a}" ;;
		esac
		prev="${a}"
	done
	{
		printf 'hostname: %s\n' "${hostname}"
		printf 'memory: %s\n' "${memory}"
		printf 'cores: %s\n' "${cores}"
		printf 'unprivileged: 1\n'
		printf 'onboot: 1\n'
		printf 'create_umask: %s\n' "$(umask)"
		[[ -n "${features}" ]] && printf 'features: %s\n' "${features}"
		[[ -n "${net0}" ]] && printf 'net0: %s\n' "${net0}"
	} >"${cfg}"
	;;
set)
	touch "${cfg}"
	case "${3:-}" in
	--tags) printf 'tags: %s\n' "${4}" >>"${cfg}" ;;
	--mp0) printf 'mp0: %s\n' "${4}" >>"${cfg}" ;;
	--dev[0-9]*)
		printf '%s: %s\n' "${3#--}" "${4}" >>"${cfg}"
		;;
	esac
	;;
status) [[ -f "${cfg}" ]] || exit 1; printf 'status: %s\n' "${PCT_STATE:-running}" ;;
start) [[ "${PCT_FAIL_START:-}" == "1" ]] && exit 1; true ;;
stop | push) ;;
destroy) rm -f "${cfg}" ;;
exec)
	[[ -n "${PCT_EXEC_FAIL_MATCH:-}" && "$*" == *"${PCT_EXEC_FAIL_MATCH}"* ]] && exit 1
	[[ "$*" == *"--query-gpu=driver_version"* ]] && printf '570.86.16\n'
	[[ "$*" == *"tailscale serve status"* ]] && printf 'https://web-host.tail12345.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:4173\n'
	[[ "$*" == *"tailscale funnel status"* ]] && printf 'No serve config\n'
	[[ "$*" == *"ps --status running --quiet"* ]] && printf 'abc123def456\n'
	exit 0
	;;
*) exit 1 ;;
esac
EOF

	return 0
}

_write_matching_guest() {
	cat >"${CONF_DIR}/101.config" <<EOF
hostname: test-guest
tags: blue-zone
memory: ${MEMORY_MB}
cores: ${CORES}
unprivileged: 1
onboot: 1
features: nesting=0
net0: name=eth0,bridge=${LXC_BRIDGE},ip=${STATIC_IP},gw=${GATEWAY}
mp0: ${LXC_STATE_PATH},mp=/var/lib/tailscale
EOF

	return 0
}

_mark_bootstrap_done() {
	local step

	mkdir -p "${LXC_STATE_PATH}/.bootstrap"
	for step in "$@"; do
		: >"${LXC_STATE_PATH}/.bootstrap/${step}"
	done

	return 0
}

_write_nvidia_nodes() {
	mkdir -p "${HOST_DEV_ROOT}/dev/nvidia-caps"
	: >"${HOST_DEV_ROOT}/dev/nvidia0"
	: >"${HOST_DEV_ROOT}/dev/nvidiactl"
	: >"${HOST_DEV_ROOT}/dev/nvidia-uvm"

	return 0
}

_run_provision() {
	local vmid="${1:-101}"
	local name="${2:-test-guest}"

	_load_default_values
	local profile_files=("${REPO_ROOT}/scripts/guests/lxc/${LXC_PROFILE}.sh")
	if [[ "${LXC_PROFILE}" == "webhost" ]]; then
		profile_files=(
			"${REPO_ROOT}/scripts/guests/lxc/tailscale.sh"
			"${REPO_ROOT}/scripts/guests/lxc/webhost.sh"
		)
	fi

	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		CONF_DIR="${CONF_DIR}" \
		HOST_DEV_ROOT="${HOST_DEV_ROOT}" \
		PUBKEY_BASE64="${PUBKEY_BASE64}" \
		MEMORY_MB="${MEMORY_MB}" \
		CORES="${CORES}" \
		STATIC_IP="${STATIC_IP}" \
		GATEWAY="${GATEWAY}" \
		LXC_PROFILE="${LXC_PROFILE}" \
		LXC_BRIDGE="${LXC_BRIDGE}" \
		LXC_OSTEMPLATE="${LXC_OSTEMPLATE}" \
		LXC_STATE_PATH="${LXC_STATE_PATH}" \
		LXC_ROOTFS_GB="${LXC_ROOTFS_GB}" \
		LXC_STATE_ROOT="${LXC_STATE_ROOT}" \
		TS_AUTHKEY="${TS_AUTHKEY}" \
		TS_EXTRA_ARGS="${TS_EXTRA_ARGS}" \
		SYNCTHING_GUI_PASSWORD="${SYNCTHING_GUI_PASSWORD:-}" \
		WEBHOST_COMPOSE_BASE64="${WEBHOST_COMPOSE_BASE64:-}" \
		WEBHOST_APP_ENV_BASE64="${WEBHOST_APP_ENV_BASE64:-}" \
		WEBHOST_PORT="${WEBHOST_PORT:-}" \
		WEBHOST_HEALTH_PATH="${WEBHOST_HEALTH_PATH:-}" \
		WEBHOST_MODE="${WEBHOST_MODE:-}" \
		PCT_QUERY_ERROR_ID="${PCT_QUERY_ERROR_ID:-}" \
		PCT_EXEC_FAIL_MATCH="${PCT_EXEC_FAIL_MATCH:-}" \
		PCT_FAIL_START="${PCT_FAIL_START:-}" \
		PCT_STATE="${PCT_STATE:-}" \
		bash <(cat \
			"${DEFAULT_VALUES_FILES[@]}" \
			"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
			"${profile_files[@]}" \
			"${REPO_ROOT}/scripts/guests/lxc/provision-preflight.sh" \
			"${REPO_ROOT}/scripts/guests/lxc/provision-guest.sh" \
			"${PROVISION}") \
		"${vmid}" "${name}" local-lvm

	return 0
}

@test "provision.sh:: creates unprivileged tailscale CT with TUN and bind mount" {
	umask 077
	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <create> <101>"
	_assert_fake_call "pct <set> <101> <--tags> <blue-zone>"
	_assert_fake_call "pct <set> <101> <--dev0> </dev/net/tun>"
	grep -Fq -- "mp0: ${LXC_STATE_PATH},mp=/var/lib/tailscale" "${CONF_DIR}/101.config"
	grep -Fq -- "unprivileged: 1" "${CONF_DIR}/101.config"
	grep -Fq -- "features: nesting=0" "${CONF_DIR}/101.config"
	grep -Fq -- "create_umask: 0022" "${CONF_DIR}/101.config"
	[[ -d "${LXC_STATE_PATH}" ]]
	_assert_fake_call "chown <--no-dereference> <100000:100000> <${LXC_STATE_PATH}>"
	[[ "${output}" == *"GUEST_IP=203.0.113.51"* ]]
}

@test "provision.sh:: reuses exact managed CT without recreate" {
	_write_matching_guest
	_mark_bootstrap_done root_ssh tailscale_apt tailscale_up tailscale_serve

	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_no_fake_call "pct <create>"
	_assert_no_fake_call "install_tailscale_apt_guest"
	[[ "${output}" == *"managed configuration matches"* ]]
	_assert_fake_call "pct <exec> <101> <--> <systemctl> <is-active> <--quiet> <tailscaled>"
	_assert_fake_call "pct <exec> <101> <--> <tailscale> <status>"
}

@test "provision.sh:: existing unhealthy tailscale CT requests force rebuild" {
	_write_matching_guest
	_mark_bootstrap_done root_ssh tailscale_apt tailscale_up tailscale_serve
	PCT_EXEC_FAIL_MATCH="tailscale status"
	export PCT_EXEC_FAIL_MATCH

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"rebuild it with --force"* ]]
	_assert_no_fake_call "pct <create>"
}

@test "provision.sh:: resumes bootstrap at the first unrecorded step" {
	PCT_EXEC_FAIL_MATCH="tailscale up"
	export PCT_EXEC_FAIL_MATCH

	_run_provision
	[[ "${status}" -eq 1 ]]
	_assert_no_fake_call "pct <destroy>"
	[[ -f "${LXC_STATE_PATH}/.bootstrap/root_ssh" ]]
	[[ -f "${LXC_STATE_PATH}/.bootstrap/tailscale_apt" ]]
	[[ ! -e "${LXC_STATE_PATH}/.bootstrap/tailscale_up" ]]

	: >"${FAKE_ROOT}/calls.log"
	unset PCT_EXEC_FAIL_MATCH
	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_no_fake_call "pct <create>"
	_assert_no_fake_call "bootstrap_root_ssh"
	_assert_no_fake_call "install_tailscale_apt_guest"
	_assert_fake_call "tailscale up"
	[[ -f "${LXC_STATE_PATH}/.bootstrap/tailscale_up" ]]
	[[ -f "${LXC_STATE_PATH}/.bootstrap/tailscale_serve" ]]
	[[ "${output}" == *"GUEST_IP=203.0.113.51"* ]]
}

@test "provision.sh:: a new CT discards bootstrap records left by an earlier CT" {
	_mark_bootstrap_done root_ssh tailscale_apt tailscale_up tailscale_serve

	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <create> <101>"
	_assert_fake_call "bootstrap_root_ssh"
	_assert_fake_call "install_tailscale_apt_guest"
}

@test "provision.sh:: destroys a new CT when start fails before bootstrap" {
	PCT_FAIL_START=1
	export PCT_FAIL_START

	_run_provision
	[[ "${status}" -eq 1 ]]
	_assert_fake_call "pct <destroy> <101>"
	_assert_no_fake_call "bootstrap_root_ssh"
}

@test "provision.sh:: refuses unmanaged CT" {
	cat >"${CONF_DIR}/101.config" <<'EOF'
hostname: test-guest
tags: other
memory: 512
cores: 1
unprivileged: 1
onboot: 1
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged"* ]]
	_assert_no_fake_call "pct <create>"
}

@test "provision.sh:: refuses unexpected hostname on managed CT" {
	cat >"${CONF_DIR}/101.config" <<'EOF'
hostname: wrong-name
tags: blue-zone
memory: 512
cores: 1
unprivileged: 1
onboot: 1
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unexpected hostname"* ]]
}

@test "provision.sh:: refuses state path outside guest scope" {
	LXC_STATE_PATH="${STATE_ROOT}/999/tailscale"
	export LXC_STATE_PATH

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"state path must be under"* ]]
}

@test "provision.sh:: rejects symlinked state parent and leaf without chowning outside" {
	local outside_parent="${FAKE_ROOT}/outside-parent"
	local outside_leaf="${FAKE_ROOT}/outside-leaf"
	mkdir -p "${outside_parent}" "${STATE_ROOT}/101"
	: >"${outside_leaf}"
	local parent_owner
	parent_owner="$(stat -c '%u:%g' "${outside_parent}")"
	local leaf_owner
	leaf_owner="$(stat -c '%u:%g' "${outside_leaf}")"
	rmdir "${STATE_ROOT}/101"
	ln -s "${outside_parent}" "${STATE_ROOT}/101"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must not use symlinks"* ]]
	[[ "$(stat -c '%u:%g' "${outside_parent}")" == "${parent_owner}" ]]
	_assert_no_fake_call "chown"

	rm "${STATE_ROOT}/101"
	mkdir -p "${STATE_ROOT}/101"
	# shellcheck disable=SC2031
	ln -s "${outside_leaf}" "${LXC_STATE_PATH}"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"must not use symlinks"* ]]
	[[ "$(stat -c '%u:%g' "${outside_leaf}")" == "${leaf_owner}" ]]
	_assert_no_fake_call "chown"
}

@test "provision.sh:: lmstudio requires host NVIDIA devices" {
	LXC_PROFILE="lmstudio"
	LXC_STATE_PATH="${STATE_ROOT}/102/lmstudio"
	MEMORY_MB=16384
	CORES=4
	STATIC_IP="203.0.113.52/24"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP

	_run_provision 102
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing mandatory /dev/nvidiactl"* ]]
}

@test "provision.sh:: creates lmstudio CT with every NVIDIA device and network API" {
	LXC_PROFILE="lmstudio"
	LXC_STATE_PATH="${STATE_ROOT}/102/lmstudio"
	MEMORY_MB=16384
	CORES=4
	LXC_ROOTFS_GB=8
	STATIC_IP="203.0.113.52/24"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES LXC_ROOTFS_GB STATIC_IP
	_write_nvidia_nodes
	: >"${HOST_DEV_ROOT}/dev/nvidia1"
	: >"${HOST_DEV_ROOT}/dev/nvidia-uvm-tools"
	: >"${HOST_DEV_ROOT}/dev/nvidia-caps/nvidia-cap1"
	: >"${HOST_DEV_ROOT}/dev/nvidia-caps/nvidia-cap2"

	_run_provision 102
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <create> <102>"
	_assert_fake_call "pct <set> <102> <--dev0> </dev/nvidiactl>"
	_assert_fake_call "pct <set> <102> <--dev1> </dev/nvidia-uvm>"
	_assert_fake_call "pct <set> <102> <--dev2> </dev/nvidia0>"
	_assert_fake_call "pct <set> <102> <--dev3> </dev/nvidia1>"
	_assert_fake_call "pct <set> <102> <--dev4> </dev/nvidia-uvm-tools>"
	_assert_fake_call "pct <set> <102> <--dev5> </dev/nvidia-caps/nvidia-cap1>"
	_assert_fake_call "pct <set> <102> <--dev6> </dev/nvidia-caps/nvidia-cap2>"
	grep -Fq -- "mp0: ${LXC_STATE_PATH},mp=/root/.lmstudio" "${CONF_DIR}/102.config"
	_assert_fake_call "chown <--no-dereference> <100000:100000> <${LXC_STATE_PATH}>"
	[[ -d "${LXC_STATE_PATH}" ]]
}

@test "provision.sh:: rejects lmstudio without a numeric GPU device" {
	LXC_PROFILE="lmstudio"
	LXC_STATE_PATH="${STATE_ROOT}/102/lmstudio"
	MEMORY_MB=16384
	CORES=4
	STATIC_IP="203.0.113.52/24"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP
	: >"${HOST_DEV_ROOT}/dev/nvidiactl"
	: >"${HOST_DEV_ROOT}/dev/nvidia-uvm"

	_run_provision 102
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"missing numeric /dev/nvidiaN"* ]]
}

@test "provision.sh:: rejects custom idmap before changing state ownership" {
	_write_matching_guest
	printf 'lxc.idmap: u 0 200000 65536\n' >>"${CONF_DIR}/101.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"custom lxc.idmap is not supported"* ]]
	# shellcheck disable=SC2031
	_assert_no_fake_call "chown <100000:100000> <${LXC_STATE_PATH}>"
}

@test "provision.sh:: rejects stale existing lmstudio device mappings" {
	LXC_PROFILE="lmstudio"
	LXC_STATE_PATH="${STATE_ROOT}/102/lmstudio"
	MEMORY_MB=16384
	CORES=4
	STATIC_IP="203.0.113.52/24"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP
	_write_nvidia_nodes
	cat >"${CONF_DIR}/102.config" <<EOF
hostname: test-guest
tags: blue-zone
memory: ${MEMORY_MB}
cores: ${CORES}
unprivileged: 1
onboot: 1
features: nesting=0
net0: name=eth0,bridge=${LXC_BRIDGE},ip=${STATIC_IP},gw=${GATEWAY}
mp0: ${LXC_STATE_PATH},mp=/root/.lmstudio
dev0: /dev/nvidia0
dev1: /dev/nvidiactl
dev2: /dev/nvidia-uvm
EOF

	_run_provision 102
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"NVIDIA device mappings drifted"* ]]
}

@test "provision.sh:: existing unhealthy lmstudio CT requests force rebuild" {
	LXC_PROFILE="lmstudio"
	LXC_STATE_PATH="${STATE_ROOT}/102/lmstudio"
	MEMORY_MB=16384
	CORES=4
	STATIC_IP="203.0.113.52/24"
	PCT_EXEC_FAIL_MATCH="systemctl is-active"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP PCT_EXEC_FAIL_MATCH
	_write_nvidia_nodes
	_mark_bootstrap_done root_ssh lmstudio_nvidia lmstudio_install
	cat >"${CONF_DIR}/102.config" <<EOF
hostname: test-guest
tags: blue-zone
memory: ${MEMORY_MB}
cores: ${CORES}
unprivileged: 1
onboot: 1
features: nesting=0
net0: name=eth0,bridge=${LXC_BRIDGE},ip=${STATIC_IP},gw=${GATEWAY}
mp0: ${LXC_STATE_PATH},mp=/root/.lmstudio
dev0: /dev/nvidiactl
dev1: /dev/nvidia-uvm
dev2: /dev/nvidia0
EOF

	_run_provision 102
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"rebuild it with --force"* ]]
	_assert_no_fake_call "pct <create>"
}

@test "provision.sh:: dry path preserves bind directory across destroy marker" {
	# shellcheck disable=SC2031
	mkdir -p "${LXC_STATE_PATH}"
	# shellcheck disable=SC2031
	printf 'state\n' >"${LXC_STATE_PATH}/tailscaled.state"
	_run_provision
	[[ "${status}" -eq 0 ]]
	# shellcheck disable=SC2031
	[[ -f "${LXC_STATE_PATH}/tailscaled.state" ]]
}

@test "provision.sh:: rejects missing PUBKEY_BASE64 for lxc" {
	PUBKEY_BASE64=""

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"PUBKEY_BASE64"* ]]
}

@test "provision.sh:: rejects missing TS_AUTHKEY for tailscale" {
	TS_AUTHKEY="CHANGEME"
	export TS_AUTHKEY

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"TS_AUTHKEY is required"* ]]
}

@test "provision.sh:: creates syncthing CT with data bind mount" {
	LXC_PROFILE="syncthing"
	LXC_STATE_PATH="${STATE_ROOT}/103/syncthing"
	MEMORY_MB=512
	CORES=1
	LXC_ROOTFS_GB=4
	STATIC_IP="203.0.113.53/24"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES LXC_ROOTFS_GB STATIC_IP

	_run_provision 103
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <create> <103>"
	_assert_fake_call "pct <set> <103> <--tags> <blue-zone>"
	grep -Fq -- "mp0: ${LXC_STATE_PATH},mp=/var/lib/syncthing" "${CONF_DIR}/103.config"
	grep -Fq -- "unprivileged: 1" "${CONF_DIR}/103.config"
	[[ -d "${LXC_STATE_PATH}" ]]
	_assert_fake_call "chown <--no-dereference> <100000:100000> <${LXC_STATE_PATH}>"
	[[ "${output}" == *"GUEST_IP=203.0.113.53"* ]]
}

@test "provision.sh:: rejects missing SYNCTHING_GUI_PASSWORD for syncthing" {
	LXC_PROFILE="syncthing"
	LXC_STATE_PATH="${STATE_ROOT}/103/syncthing"
	MEMORY_MB=512
	CORES=1
	STATIC_IP="203.0.113.53/24"
	SYNCTHING_GUI_PASSWORD="CHANGEME"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP SYNCTHING_GUI_PASSWORD

	_run_provision 103
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"SYNCTHING_GUI_PASSWORD is required"* ]]
}

@test "load_provision_secrets:: exports literal values and deletes SECRETS_FILE" {
	source "${PROVISION}"
	SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.env"
	export SECRETS_FILE
	printf 'TS_AUTHKEY=tskey-test\nSYNCTHING_GUI_PASSWORD=$(touch %s/pwned) x\n' "${BATS_TEST_TMPDIR}" >"${SECRETS_FILE}"

	load_provision_secrets
	[[ "${TS_AUTHKEY}" == "tskey-test" ]]
	[[ "${SYNCTHING_GUI_PASSWORD}" == *"pwned) x" ]]
	[[ ! -e "${BATS_TEST_TMPDIR}/pwned" ]]
	[[ ! -e "${SECRETS_FILE}" ]]
}

@test "load_provision_secrets:: rejects a line that is not KEY=VAL and deletes SECRETS_FILE" {
	source "${PROVISION}"
	SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.env"
	export SECRETS_FILE
	printf 'not a pair\n' >"${SECRETS_FILE}"

	run load_provision_secrets
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"malformed line"* ]]
	[[ ! -e "${SECRETS_FILE}" ]]
}

@test "provision.sh:: existing unhealthy syncthing CT requests force rebuild" {
	LXC_PROFILE="syncthing"
	LXC_STATE_PATH="${STATE_ROOT}/103/syncthing"
	MEMORY_MB=512
	CORES=1
	STATIC_IP="203.0.113.53/24"
	PCT_EXEC_FAIL_MATCH="systemctl is-active"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP PCT_EXEC_FAIL_MATCH
	_mark_bootstrap_done root_ssh syncthing_install
	cat >"${CONF_DIR}/103.config" <<EOF
hostname: test-guest
tags: blue-zone
memory: ${MEMORY_MB}
cores: ${CORES}
unprivileged: 1
onboot: 1
features: nesting=0
net0: name=eth0,bridge=${LXC_BRIDGE},ip=${STATIC_IP},gw=${GATEWAY}
mp0: ${LXC_STATE_PATH},mp=/var/lib/syncthing
EOF

	_run_provision 103
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"rebuild it with --force"* ]]
	_assert_no_fake_call "pct <create>"
}

@test "provision.sh:: creates unprivileged webhost CT with keyctl,nesting features and bind mount" {
	LXC_PROFILE="webhost"
	LXC_STATE_PATH="${STATE_ROOT}/105/webhost"
	MEMORY_MB=2048
	CORES=2
	LXC_ROOTFS_GB=16
	STATIC_IP="203.0.113.55/24"
	TS_EXTRA_ARGS=""
	WEBHOST_COMPOSE_BASE64="$(printf 'services:\n  app:\n    image: example:latest\n' | base64 | tr -d '\n')"
	WEBHOST_PORT=4173
	WEBHOST_HEALTH_PATH="/api/health"
	WEBHOST_MODE="serve"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES LXC_ROOTFS_GB STATIC_IP TS_EXTRA_ARGS
	export WEBHOST_COMPOSE_BASE64 WEBHOST_PORT WEBHOST_HEALTH_PATH WEBHOST_MODE

	_run_provision 105
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "pct <create> <105>"
	_assert_fake_call "pct <set> <105> <--dev0> </dev/net/tun>"
	grep -Fq -- "features: keyctl=1,nesting=1" "${CONF_DIR}/105.config"
	grep -Fq -- "mp0: ${LXC_STATE_PATH},mp=/var/lib/webhost" "${CONF_DIR}/105.config"
	grep -Fq -- "unprivileged: 1" "${CONF_DIR}/105.config"
	[[ "${output}" == *"GUEST_IP=203.0.113.55"* ]]
}

@test "provision.sh:: accepts reordered Proxmox features on managed webhost CT" {
	LXC_PROFILE="webhost"
	LXC_STATE_PATH="${STATE_ROOT}/105/webhost"
	MEMORY_MB=2048
	CORES=2
	STATIC_IP="203.0.113.55/24"
	TS_EXTRA_ARGS=""
	WEBHOST_COMPOSE_BASE64="$(printf 'services:\n  app:\n    image: example:latest\n' | base64 | tr -d '\n')"
	WEBHOST_PORT=4173
	WEBHOST_HEALTH_PATH="/api/health"
	WEBHOST_MODE="serve"
	export LXC_PROFILE LXC_STATE_PATH MEMORY_MB CORES STATIC_IP TS_EXTRA_ARGS
	export WEBHOST_COMPOSE_BASE64 WEBHOST_PORT WEBHOST_HEALTH_PATH WEBHOST_MODE
	_mark_bootstrap_done root_ssh webhost_layout webhost_tailscale_apt webhost_docker webhost_tailscale_up
	cat >"${CONF_DIR}/105.config" <<EOF
hostname: test-guest
tags: blue-zone
memory: ${MEMORY_MB}
cores: ${CORES}
unprivileged: 1
onboot: 1
features: nesting=1,keyctl=1
net0: name=eth0,bridge=${LXC_BRIDGE},ip=${STATIC_IP},gw=${GATEWAY}
mp0: ${LXC_STATE_PATH},mp=/var/lib/webhost
EOF

	_run_provision 105
	[[ "${status}" -eq 0 ]]
	_assert_no_fake_call "pct <create>"
	[[ "${output}" == *"managed configuration matches"* ]]
}

@test "provision.sh:: rejects feature drift on managed LXC" {
	_write_matching_guest
	sed -i 's/features: nesting=0/features: keyctl=1,nesting=1/' "${CONF_DIR}/101.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift detected"* ]]
}
