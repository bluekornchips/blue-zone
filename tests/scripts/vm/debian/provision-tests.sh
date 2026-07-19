#!/usr/bin/env bats

load ../../../helpers.sh

setup_file() {
	_setup_cli

	return 0
}

setup() {
	PROVISION="${REPO_ROOT}/scripts/vm/debian/provision.sh"
	_setup_fake_root
	IMAGE_DIR="${FAKE_ROOT}/images"
	SOURCE_IMAGE_FILE="${IMAGE_DIR}/source.qcow2"
	IMAGE_FILE="${IMAGE_DIR}/baked.qcow2"
	IMAGE_URL="https://example.test/debian.qcow2"
	CONF_DIR="${FAKE_ROOT}/qemu"
	SNIPPETS_DIR="${FAKE_ROOT}/snippets"
	SNIPPET_STORAGE="local"
	WAIT_IP_SECONDS=2
	WAIT_IP_SLEEP=0
	CIUSER="test-user"
	MEMORY_MB=4096
	CORES=2
	KVM=0
	DATA_DISK=""
	DATA_DISK_ALLOW_FILE=""
	STATIC_IP=""
	GATEWAY=""
	PUBKEY_BASE64="$(printf 'ssh-ed25519 AAAA test\n' | base64 -w0)"
	export IMAGE_DIR SOURCE_IMAGE_FILE IMAGE_FILE IMAGE_URL
	export CONF_DIR SNIPPETS_DIR SNIPPET_STORAGE WAIT_IP_SECONDS WAIT_IP_SLEEP
	export CIUSER MEMORY_MB CORES KVM DATA_DISK DATA_DISK_ALLOW_FILE
	export STATIC_IP GATEWAY PUBKEY_BASE64
	mkdir -p "${IMAGE_DIR}" "${CONF_DIR}" "${SNIPPETS_DIR}"
	_install_provision_commands
	_install_qm

	return 0
}

_install_provision_commands() {
	_write_fake_bin wget <<'EOF'
output=""
previous=""
for argument in "$@"; do
	if [[ "${previous}" == "-O" ]]; then
		output="${argument}"
	fi
	previous="${argument}"
done
: >"${output}"
EOF

	_write_fake_bin virt-customize <<'EOF'
exit 0
EOF

	_write_fake_bin findmnt <<'EOF'
exit 1
EOF

	_write_fake_bin blkid <<'EOF'
printf '11111111-2222-3333-4444-555555555555\n'
EOF

	return 0
}

_install_qm() {
	_write_fake_bin qm <"${REPO_ROOT}/tests/fixtures/vm/qm.sh"

	return 0
}

_write_managed_template() {
	cat >"${CONF_DIR}/9000.config" <<'EOF'
name: blue-zone-debian-12-cloud
template: 1
tags: blue-zone
EOF

	return 0
}

_write_matching_guest() {
	cat >"${CONF_DIR}/201.config" <<'EOF'
name: test-guest
tags: blue-zone
memory: 4096
cores: 2
kvm: 0
ciuser: test-user
ipconfig0: ip=dhcp
cicustom: vendor=local:snippets/blue-zone-vendor-201.yaml
agent: enabled=1
sshkeys: ssh-ed25519%20AAAA%20test
EOF
	cat >"${SNIPPETS_DIR}/blue-zone-vendor-201.yaml" <<'EOF'
#cloud-config
packages:
  - qemu-guest-agent
write_files:
  - path: /etc/ssh/sshd_config.d/99-blue-zone.conf
    content: |
      PermitRootLogin no
runcmd:
  - systemctl enable --now qemu-guest-agent
  - systemctl restart ssh
EOF

	return 0
}

_run_provision() {
	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		IMAGE_DIR="${IMAGE_DIR}" \
		SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE}" \
		IMAGE_FILE="${IMAGE_FILE}" \
		IMAGE_URL="${IMAGE_URL}" \
		CONF_DIR="${CONF_DIR}" \
		SNIPPETS_DIR="${SNIPPETS_DIR}" \
		SNIPPET_STORAGE="${SNIPPET_STORAGE}" \
		WAIT_IP_SECONDS="${WAIT_IP_SECONDS}" \
		WAIT_IP_SLEEP="${WAIT_IP_SLEEP}" \
		CIUSER="${CIUSER}" \
		MEMORY_MB="${MEMORY_MB}" \
		CORES="${CORES}" \
		KVM="${KVM}" \
		DATA_DISK="${DATA_DISK}" \
		DATA_DISK_ALLOW_FILE="${DATA_DISK_ALLOW_FILE}" \
		STATIC_IP="${STATIC_IP}" \
		GATEWAY="${GATEWAY}" \
		QM_QUERY_ERROR_ID="${QM_QUERY_ERROR_ID:-}" \
		QM_FAIL_START="${QM_FAIL_START:-}" \
		bash <(cat "${REPO_ROOT}/config/default-values.sh" "${PROVISION}") \
		201 test-guest "${PUBKEY_BASE64}" 9000 local-lvm

	return 0
}

@test "provision.sh:: creates marked template and guest from downloaded image" {
	_run_provision
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "wget" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <set> <9000> <--tags> <blue-zone>" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <template> <9000>" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <clone> <9000> <201>" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <set> <201> <--tags> <blue-zone>" "${FAKE_ROOT}/calls.log"
	[[ "${output}" == *"GUEST_IP=203.0.113.50"* ]]
}

@test "provision.sh:: removes stale vendor snippet when guest is absent" {
	printf '#cloud-config\npackages: []\n' >"${SNIPPETS_DIR}/blue-zone-vendor-201.yaml"

	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"removing stale snippet for absent VMID 201"* ]]
	grep -Fq -- "qm <clone> <9000> <201>" "${FAKE_ROOT}/calls.log"
	[[ -e "${SNIPPETS_DIR}/blue-zone-vendor-201.yaml" ]]
}

@test "provision.sh:: reuses only an exact managed guest" {
	_write_managed_template
	_write_matching_guest
	QM_STATE="running"
	export QM_STATE

	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"managed configuration matches"* ]]
	! grep -Fq -- "qm <clone>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: rejects an unmanaged existing guest before mutation" {
	_write_managed_template
	printf 'name: test-guest\ntags: other\n' >"${CONF_DIR}/201.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged guest"* ]]
	! grep -Fq -- "qm <set>" "${FAKE_ROOT}/calls.log"
	! grep -Fq -- "qm <clone>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: rejects a template at the guest VMID" {
	_write_managed_template
	cat >"${CONF_DIR}/201.config" <<'EOF'
name: test-guest
template: 1
tags: blue-zone
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"template at guest VMID"* ]]
	! grep -Fq -- "qm <set>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: rejects an unmanaged existing template" {
	cat >"${CONF_DIR}/9000.config" <<'EOF'
name: blue-zone-debian-12-cloud
template: 1
tags: other
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged template"* ]]
	! grep -Fq -- "qm <create>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: query errors fail before mutation" {
	QM_QUERY_ERROR_ID=201
	export QM_QUERY_ERROR_ID

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to query VMID 201"* ]]
	! grep -Fq -- "qm <create>" "${FAKE_ROOT}/calls.log"
	! grep -Fq -- "qm <clone>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: compares data disk identity exactly" {
	_write_managed_template
	DATA_DISK="${FAKE_ROOT}/data.disk"
	DATA_DISK_ALLOW_FILE=1
	export DATA_DISK DATA_DISK_ALLOW_FILE
	: >"${DATA_DISK}"
	_write_matching_guest
	printf 'scsi2: %s-extra,backup=0\n' "${DATA_DISK}" >>"${CONF_DIR}/201.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	! grep -Fq -- "qm <set>" "${FAKE_ROOT}/calls.log"
}

@test "provision.sh:: attaches a preflighted disk without formatting" {
	_write_managed_template
	DATA_DISK="${FAKE_ROOT}/data.disk"
	DATA_DISK_ALLOW_FILE=1
	export DATA_DISK DATA_DISK_ALLOW_FILE
	: >"${DATA_DISK}"

	_run_provision
	[[ "${status}" -eq 0 ]]
	grep -Fq -- "qm <set> <201> <--scsi2> <${DATA_DISK},backup=0>" "${FAKE_ROOT}/calls.log"
	! grep -Fq -- "mkfs" "${FAKE_ROOT}/calls.log"
	grep -Fq -- \
		"UUID=11111111-2222-3333-4444-555555555555" \
		"${SNIPPETS_DIR}/blue-zone-vendor-201.yaml"
}

@test "provision.sh:: cleans up created guest and detaches disk after failure" {
	_write_managed_template
	DATA_DISK="${FAKE_ROOT}/data.disk"
	DATA_DISK_ALLOW_FILE=1
	QM_FAIL_START=1
	export DATA_DISK DATA_DISK_ALLOW_FILE QM_FAIL_START
	: >"${DATA_DISK}"

	_run_provision
	[[ "${status}" -eq 1 ]]
	grep -Fq -- "qm <set> <201> <--delete> <scsi2>" "${FAKE_ROOT}/calls.log"
	grep -Fq -- "qm <destroy> <201> <--purge>" "${FAKE_ROOT}/calls.log"
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-201.yaml" ]]
}
