#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	PROVISION_DIR="${REPO_ROOT}/scripts/guests/opnsense"
	_setup_fake_root
	CONF_DIR="${FAKE_ROOT}/qemu"
	MEMORY_MB=4096
	CORES=2
	KVM=0
	GUEST_STARTUP="order=1"
	MACHINE_TYPE="q35"
	TEMPLATE_NAME="blue-zone-opnsense-cloud"
	NICS_FILE="${FAKE_ROOT}/nics.json"
	printf '%s\n' \
		'[{"bridge":"vmbr0","model":"virtio"},{"bridge":"vmbr1","model":"virtio"}]' \
		>"${NICS_FILE}"
	export CONF_DIR MEMORY_MB CORES KVM GUEST_STARTUP MACHINE_TYPE
	export TEMPLATE_NAME NICS_FILE
	mkdir -p "${CONF_DIR}"
	_install_qm

	return 0
}

_write_golden_template() {
	cat >"${CONF_DIR}/9100.config" <<'EOF'
name: blue-zone-opnsense-cloud
template: 1
tags: blue-zone
agent: enabled=1
EOF

	return 0
}

_write_matching_guest() {
	cat >"${CONF_DIR}/200.config" <<'EOF'
name: router-node
tags: blue-zone
memory: 4096
cores: 2
kvm: 0
onboot: 1
startup: order=1
machine: q35
cpu: host
balloon: 0
agent: enabled=1
net0: virtio=AA:BB:CC:DD:EE:01,firewall=0,bridge=vmbr0
net1: virtio=AA:BB:CC:DD:EE:02,bridge=vmbr1,firewall=0
EOF

	return 0
}

_run_provision() {
	_load_default_values
	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		CONF_DIR="${CONF_DIR}" \
		MEMORY_MB="${MEMORY_MB}" \
		CORES="${CORES}" \
		KVM="${KVM}" \
		GUEST_STARTUP="${GUEST_STARTUP}" \
		MACHINE_TYPE="${MACHINE_TYPE}" \
		TEMPLATE_NAME="${TEMPLATE_NAME}" \
		GUEST_NICS_JSON="$(cat "${NICS_FILE}")" \
		QM_QUERY_ERROR_ID="${QM_QUERY_ERROR_ID:-}" \
		QM_FAIL_START="${QM_FAIL_START:-}" \
		QM_FAIL_TAGS="${QM_FAIL_TAGS:-}" \
		QM_STATE="${QM_STATE:-}" \
		bash <(cat \
			"${DEFAULT_VALUES_FILES[@]}" \
			"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
			"${PROVISION_DIR}/provision-preflight.sh" \
			"${PROVISION_DIR}/provision-guest.sh" \
			"${PROVISION_DIR}/provision.sh") \
		200 router-node 9100 local-lvm

	return 0
}

@test "opnsense provision:: clones golden template with ordered nics" {
	_write_golden_template

	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "qm <clone> <9100> <200> <--name> <router-node> <--full> <1> <--storage> <local-lvm>"
	_assert_fake_call "qm <set> <200> <--tags> <blue-zone>"
	_assert_fake_call "qm <set> <200> <--onboot> <1>"
	_assert_fake_call "qm <set> <200> <--startup> <order=1>"
	_assert_fake_call "qm <set> <200> <--machine> <q35>"
	_assert_fake_call "qm <set> <200> <--balloon> <0>"
	_assert_fake_call "qm <set> <200> <--net0> <virtio,bridge=vmbr0,firewall=0>"
	_assert_fake_call "qm <set> <200> <--net1> <virtio,bridge=vmbr1,firewall=0>"
}

@test "opnsense provision:: reuses exact managed guest" {
	_write_golden_template
	_write_matching_guest
	QM_STATE="running"
	export QM_STATE

	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"managed configuration matches"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects missing golden template" {
	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"golden template"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects unmanaged golden template" {
	cat >"${CONF_DIR}/9100.config" <<'EOF'
name: blue-zone-opnsense-cloud
template: 1
tags: other
agent: enabled=1
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged template"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects template without guest agent" {
	cat >"${CONF_DIR}/9100.config" <<'EOF'
name: blue-zone-opnsense-cloud
template: 1
tags: blue-zone
agent: enabled=0
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"qemu guest agent"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects nic drift on existing guest" {
	_write_golden_template
	cat >"${CONF_DIR}/200.config" <<'EOF'
name: router-node
tags: blue-zone
memory: 4096
cores: 2
kvm: 0
onboot: 1
startup: order=1
machine: q35
cpu: host
balloon: 0
agent: enabled=1
net0: virtio,bridge=vmbr0,firewall=0
net1: virtio=AA:BB:CC:DD:EE:02,firewall=0,bridge=vmbr9
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects nic model drift on existing guest" {
	_write_golden_template
	cat >"${CONF_DIR}/200.config" <<'EOF'
name: router-node
tags: blue-zone
memory: 4096
cores: 2
kvm: 0
onboot: 1
startup: order=1
machine: q35
cpu: host
balloon: 0
agent: enabled=1
net0: e1000=AA:BB:CC:DD:EE:01,bridge=vmbr0,firewall=0
net1: virtio=AA:BB:CC:DD:EE:02,bridge=vmbr1,firewall=0
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects firewall drift on existing guest" {
	_write_golden_template
	cat >"${CONF_DIR}/200.config" <<'EOF'
name: router-node
tags: blue-zone
memory: 4096
cores: 2
kvm: 0
onboot: 1
startup: order=1
machine: q35
cpu: host
balloon: 0
agent: enabled=1
net0: virtio=AA:BB:CC:DD:EE:01,firewall=1,bridge=vmbr0
net1: virtio=AA:BB:CC:DD:EE:02,bridge=vmbr1,firewall=0
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: rejects an unexpected extra nic" {
	_write_golden_template
	_write_matching_guest
	printf 'net2: virtio=AA:BB:CC:DD:EE:03,bridge=vmbr2\n' >>"${CONF_DIR}/200.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: requires at least two nics" {
	_write_golden_template
	printf '%s\n' '[{"bridge":"vmbr0","model":"virtio"}]' >"${NICS_FILE}"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"two nics"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "opnsense provision:: cleans up created guest after start failure" {
	_write_golden_template
	QM_FAIL_START=1
	export QM_FAIL_START

	_run_provision
	[[ "${status}" -eq 1 ]]
	_assert_fake_call "qm <clone> <9100> <200>"
	_assert_fake_call "qm <destroy> <200> <--purge>"
}
