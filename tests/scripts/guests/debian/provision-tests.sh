#!/usr/bin/env bats

setup_file() {
	load ../../../helpers.sh
	_setup_file

	return 0
}

setup() {
	load ../../../helpers.sh
	load ../../../mocks.sh
	PROVISION_DIR="${REPO_ROOT}/scripts/guests/debian"
	_setup_fake_root
	IMAGE_DIR="${FAKE_ROOT}/images"
	SOURCE_IMAGE_FILE="${IMAGE_DIR}/source.qcow2"
	IMAGE_FILE="${IMAGE_DIR}/baked.qcow2"
	IMAGE_URL="https://example.test/debian.qcow2"
	# The wget mock writes an empty file, so the pin is the SHA-512 of empty input.
	IMAGE_SHA512="cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"
	CONF_DIR="${FAKE_ROOT}/qemu"
	SNIPPETS_DIR="${FAKE_ROOT}/snippets"
	SNIPPET_STORAGE="local"
	WAIT_IP_SECONDS=2
	WAIT_IP_SLEEP=0
	MOCK_PUBKEY_LINE='ssh-ed25519 AAAAC3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAAIG1vY2stZ3Vlc3Qta2V5IG1vY2s='
	PUBKEY_BASE64="$(printf '%s' "${MOCK_PUBKEY_LINE}" | base64 | tr -d '\n')"
	MEMORY_MB=2048
	CORES=1
	KVM=0
	CPU_TYPE=host
	DATA_DISK=""
	DATA_DISK_ALLOW_FILE=""
	PCI_DEVICE=""
	STATIC_IP=""
	GATEWAY=""
	export IMAGE_DIR SOURCE_IMAGE_FILE IMAGE_FILE IMAGE_URL IMAGE_SHA512
	export CONF_DIR SNIPPETS_DIR SNIPPET_STORAGE WAIT_IP_SECONDS WAIT_IP_SLEEP
	export PUBKEY_BASE64 MOCK_PUBKEY_LINE MEMORY_MB CORES KVM CPU_TYPE DATA_DISK DATA_DISK_ALLOW_FILE
	export PCI_DEVICE STATIC_IP GATEWAY
	mkdir -p "${IMAGE_DIR}" "${CONF_DIR}" "${SNIPPETS_DIR}"
	_install_provision_bins
	_install_qm

	return 0
}

_write_managed_template() {
	cat >"${CONF_DIR}/9000.config" <<'EOF'
name: blue-zone-debian-13-cloud
template: 1
tags: blue-zone
EOF

	return 0
}

_write_matching_guest() {
	cat >"${CONF_DIR}/100.config" <<'EOF'
name: test-guest
tags: blue-zone
memory: 2048
cores: 1
kvm: 0
cpu: host
onboot: 1
ciuser: root
ipconfig0: ip=dhcp
cicustom: vendor=local:snippets/blue-zone-vendor-100.yaml
agent: enabled=1
EOF
	cat >"${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" <<EOF
#cloud-config
disable_root: false
ssh_pwauth: false
users:
  - name: root
    ssh_authorized_keys:
      - ${MOCK_PUBKEY_LINE}
packages:
  - qemu-guest-agent
write_files:
  - path: /etc/ssh/sshd_config.d/99-blue-zone.conf
    content: |
      PermitRootLogin prohibit-password
      PasswordAuthentication no
      KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512
runcmd:
  - systemctl start qemu-guest-agent
  - systemctl restart ssh
EOF

	return 0
}

_run_provision() {
	_load_default_values
	run env \
		PATH="${FAKE_ROOT}/bin:${PATH}" \
		FAKE_ROOT="${FAKE_ROOT}" \
		IMAGE_DIR="${IMAGE_DIR}" \
		SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE}" \
		IMAGE_FILE="${IMAGE_FILE}" \
		IMAGE_URL="${IMAGE_URL}" \
		IMAGE_SHA512="${IMAGE_SHA512}" \
		CONF_DIR="${CONF_DIR}" \
		SNIPPETS_DIR="${SNIPPETS_DIR}" \
		SNIPPET_STORAGE="${SNIPPET_STORAGE}" \
		WAIT_IP_SECONDS="${WAIT_IP_SECONDS}" \
		WAIT_IP_SLEEP="${WAIT_IP_SLEEP}" \
		PUBKEY_BASE64="${PUBKEY_BASE64}" \
		MEMORY_MB="${MEMORY_MB}" \
		CORES="${CORES}" \
		KVM="${KVM}" \
		CPU_TYPE="${CPU_TYPE}" \
		DATA_DISK="${DATA_DISK}" \
		DATA_DISK_ALLOW_FILE="${DATA_DISK_ALLOW_FILE}" \
		PCI_DEVICE="${PCI_DEVICE}" \
		STATIC_IP="${STATIC_IP}" \
		GATEWAY="${GATEWAY}" \
		QM_QUERY_ERROR_ID="${QM_QUERY_ERROR_ID:-}" \
		QM_FAIL_START="${QM_FAIL_START:-}" \
		QM_FAIL_TAGS="${QM_FAIL_TAGS:-}" \
		QM_GUEST_EMPTY="${QM_GUEST_EMPTY:-}" \
		QM_STATE="${QM_STATE:-}" \
		QM_FAIL_CLONE="${QM_FAIL_CLONE:-}" \
		bash <(cat \
			"${DEFAULT_VALUES_FILES[@]}" \
			"${REPO_ROOT}/scripts/remote/proxmox-config.sh" \
			"${PROVISION_DIR}/provision-cleanup.sh" \
			"${PROVISION_DIR}/provision-preflight.sh" \
			"${PROVISION_DIR}/provision-image-template.sh" \
			"${PROVISION_DIR}/provision-guest.sh" \
			"${PROVISION_DIR}/provision.sh") \
		100 test-guest 9000 local-lvm

	return 0
}

@test "provision.sh:: creates marked template and guest from downloaded image" {
	_run_provision
	[[ "${status}" -eq 0 ]]
	grep -Eq -- '^wget ' "${FAKE_ROOT}/calls.log"
	_assert_fake_call "qm <create> <9000>"
	_assert_fake_call "qm <set> <9000> <--tags> <blue-zone>"
	_assert_fake_call "qm <resize> <9000>"
	_assert_fake_call "qm <template> <9000>"
	_assert_fake_call "qm <clone> <9000> <100>"
	_assert_fake_call "qm <set> <100> <--tags> <blue-zone>"
	_assert_fake_call "qm <set> <100> <--cpu> <host>"
	_assert_fake_call "qm <set> <100> <--onboot> <1>"
	_assert_fake_call "qm <set> <100> <--ipconfig0> <ip=dhcp>"
	[[ "${output}" == *"GUEST_IP=203.0.113.50"* ]]
}

@test "provision.sh:: vendor snippet enables key-only root SSH" {
	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ -f "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
	grep -Fq -- 'PermitRootLogin prohibit-password' "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
	grep -Fq -- 'PasswordAuthentication no' "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
	grep -Fq -- 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512' "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
	grep -Fq -- "${MOCK_PUBKEY_LINE}" "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
	grep -Fq -- 'ssh_pwauth: false' "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"

	run ! grep -Fq -- 'passwd -l root' "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
}

@test "provision.sh:: removes stale vendor snippet when guest is absent" {
	printf '#cloud-config\npackages: []\n' >"${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"

	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"removing stale snippet for absent VMID 100"* ]]
	_assert_fake_call "qm <clone> <9000> <100>"
	[[ -e "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
}

@test "provision.sh:: reuses only an exact managed guest" {
	_write_managed_template
	_write_matching_guest
	QM_STATE="running"
	export QM_STATE

	_run_provision
	[[ "${status}" -eq 0 ]]
	[[ "${output}" == *"managed configuration matches"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "provision.sh:: rejects an unmanaged existing guest before mutation" {
	_write_managed_template
	printf 'name: test-guest\ntags: other\n' >"${CONF_DIR}/100.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged guest"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "provision.sh:: rejects a template at the guest VMID" {
	_write_managed_template
	cat >"${CONF_DIR}/100.config" <<'EOF'
name: test-guest
template: 1
tags: blue-zone
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"refusing template"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "provision.sh:: rejects an unmanaged existing template" {
	cat >"${CONF_DIR}/9000.config" <<'EOF'
name: blue-zone-debian-13-cloud
template: 1
tags: other
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"unmanaged template"* ]]
	_assert_no_fake_call "qm <create>"
}

@test "provision.sh:: query errors fail before mutation" {
	QM_QUERY_ERROR_ID=100
	export QM_QUERY_ERROR_ID

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"failed to query VMID 100"* ]]
	_assert_no_fake_call "qm <clone>"
}

@test "provision.sh:: compares data disk identity exactly" {
	_write_managed_template
	DATA_DISK="${FAKE_ROOT}/data.disk"
	DATA_DISK_ALLOW_FILE=1
	export DATA_DISK DATA_DISK_ALLOW_FILE
	: >"${DATA_DISK}"
	_write_matching_guest
	printf 'scsi2: %s-extra,backup=0\n' "${DATA_DISK}" >>"${CONF_DIR}/100.config"

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"configuration drift"* ]]
	_assert_no_fake_call "qm <set> <100> <--scsi2>"
}

@test "provision.sh:: attaches a preflighted disk without formatting" {
	_write_managed_template
	DATA_DISK="${FAKE_ROOT}/data.disk"
	DATA_DISK_ALLOW_FILE=1
	export DATA_DISK DATA_DISK_ALLOW_FILE
	: >"${DATA_DISK}"

	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "qm <set> <100> <--scsi2> <${DATA_DISK},backup=0>"
	_assert_no_fake_call "mkfs"
	grep -Fq -- \
		"UUID=11111111-2222-3333-4444-555555555555" \
		"${SNIPPETS_DIR}/blue-zone-vendor-100.yaml"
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
	_assert_fake_call "qm <set> <100> <--delete> <scsi2>"
	_assert_fake_call "qm <destroy> <100> <--purge>"
	[[ ! -e "${SNIPPETS_DIR}/blue-zone-vendor-100.yaml" ]]
}

@test "provision.sh:: destroys a partially cloned guest when clone is interrupted" {
	_write_managed_template
	QM_FAIL_CLONE=partial
	export QM_FAIL_CLONE

	_run_provision
	[[ "${status}" -eq 1 ]]
	_assert_fake_call "qm <clone> <9000> <100>"
	_assert_fake_call "qm <destroy> <100> <--purge>"
}

@test "provision.sh:: leaves VMID alone when clone fails before creating the guest" {
	_write_managed_template
	QM_FAIL_CLONE=early
	export QM_FAIL_CLONE

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"cannot inspect created guest"* ]]
	_assert_fake_call "qm <clone> <9000> <100>"
	_assert_no_fake_call "qm <destroy>"
}

@test "provision.sh:: rejects a downloaded image that does not match the pinned digest" {
	_write_fake_bin wget <<'EOF'
prev=""
for a in "$@"; do
	[[ "${prev}" == "-O" ]] && printf 'tampered\n' >"${a}"
	prev="${a}"
done
EOF

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"does not match IMAGE_SHA512"* ]]
	_assert_no_fake_call "qm <create>"
	[[ ! -e "${SOURCE_IMAGE_FILE}" ]]

	run ! compgen -G "${SOURCE_IMAGE_FILE}.partial.*" >/dev/null
}

@test "provision.sh:: destroys journaled guest when tag set fails before tags exist" {
	_write_managed_template
	QM_FAIL_TAGS=1
	export QM_FAIL_TAGS

	_run_provision
	[[ "${status}" -eq 1 ]]
	_assert_fake_call "qm <clone> <9000> <100>"
	_assert_fake_call "qm <destroy> <100> <--purge>"
	if grep -Eq -- 'tags: blue-zone' "${CONF_DIR}/100.config" 2>/dev/null; then
		return 1
	fi
}

@test "provision.sh:: applies static IP and gateway on the guest" {
	_write_managed_template
	STATIC_IP="203.0.113.13/24"
	GATEWAY="203.0.113.1"
	export STATIC_IP GATEWAY

	_run_provision
	[[ "${status}" -eq 0 ]]
	_assert_fake_call "qm <set> <100> <--ipconfig0> <ip=${STATIC_IP},gw=${GATEWAY}>"
}

@test "provision.sh:: wait_ip times out when no guest address appears" {
	_write_managed_template
	WAIT_IP_SECONDS=0
	WAIT_IP_SLEEP=0
	QM_GUEST_EMPTY=1
	export WAIT_IP_SECONDS WAIT_IP_SLEEP QM_GUEST_EMPTY

	_run_provision
	[[ "${status}" -eq 1 ]]
	[[ "${output}" == *"timed out"* ]]
}
