#!/usr/bin/env bash
#
# LM Studio LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Inference uses llama.cpp via llmster.
#

NVIDIA_DEVICES=()

# Set workstation parse defaults for memory, cores, and rootfs.
#
# Side Effects:
# - Sets GUEST_CONFIG_MEMORY_DEFAULT, GUEST_CONFIG_CORES_DEFAULT, and GUEST_CONFIG_LXC_ROOTFS_GB
#
# Returns:
# - 0 always
lmstudio_resource_defaults() {
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_LMSTUDIO_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_LMSTUDIO_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_LMSTUDIO_ROOTFS_GB}"

	return 0
}

# Sets the guest mount target for the LM Studio state directory.
#
# Side Effects:
# - Sets MOUNT_TARGET
#
# Returns:
# - 0 always
lmstudio_set_mount_target() {
	MOUNT_TARGET="/root/.lmstudio"

	return 0
}

# Sets the owner and mode of the LM Studio state path for the unprivileged CT.
#
# Side Effects:
# - Changes the owner and mode of LXC_STATE_PATH
#
# Returns:
# - 0 when both changes succeed
# - 1 otherwise
lmstudio_prepare_state() {
	chown --no-dereference 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0750 "${LXC_STATE_PATH}" || return 1

	return 0
}

# Append lmstudio-only KEY=VAL entries to GUEST_PROVISION_ENV on the workstation.
#
# Returns:
# - 0 always
lmstudio_provision_env() {
	return 0
}

# Discover host NVIDIA device nodes and verify nvidia-smi.
#
# Side Effects:
# - Fills NVIDIA_DEVICES with absolute /dev paths
#
# Returns:
# - 0 when mandatory nodes, at least one GPU, and nvidia-smi work
# - 1 otherwise
discover_nvidia_devices() {
	NVIDIA_DEVICES=()
	local root="${HOST_DEV_ROOT:-}"
	local mandatory
	for mandatory in /dev/nvidiactl /dev/nvidia-uvm; do
		if [[ ! -e "${root}${mandatory}" ]]; then
			echo "discover_nvidia_devices:: missing mandatory ${mandatory}" >&2
			return 1
		fi
		NVIDIA_DEVICES+=("${mandatory}")
	done

	local gpu_devices=()
	local candidate
	for candidate in "${root}"/dev/nvidia[0-9]*; do
		[[ -e "${candidate}" ]] || continue
		local gpu_path="${candidate#"${root}"}"
		[[ "${gpu_path}" =~ ^/dev/nvidia[0-9]+$ ]] || continue
		gpu_devices+=("${gpu_path}")
	done
	if [[ "${#gpu_devices[@]}" -eq 0 ]]; then
		echo "discover_nvidia_devices:: missing numeric /dev/nvidiaN device" >&2
		return 1
	fi

	local path
	for path in "${gpu_devices[@]}"; do
		NVIDIA_DEVICES+=("${path}")
	done
	if [[ -e "${root}/dev/nvidia-uvm-tools" ]]; then
		NVIDIA_DEVICES+=("/dev/nvidia-uvm-tools")
	fi
	for candidate in "${root}"/dev/nvidia-caps/nvidia-cap*; do
		[[ -e "${candidate}" ]] || continue
		path="${candidate#"${root}"}"
		[[ "${path}" =~ ^/dev/nvidia-caps/nvidia-cap[0-9]+$ ]] || continue
		NVIDIA_DEVICES+=("${path}")
	done
	if [[ "${#NVIDIA_DEVICES[@]}" -eq 0 ]]; then
		echo "discover_nvidia_devices:: no /dev/nvidia* nodes found" >&2
		return 1
	fi
	if ! command -v nvidia-smi >/dev/null 2>&1; then
		echo "discover_nvidia_devices:: nvidia-smi is required on the Proxmox host" >&2
		return 1
	fi
	if ! nvidia-smi >/dev/null 2>&1; then
		echo "discover_nvidia_devices:: nvidia-smi failed on the Proxmox host" >&2
		return 1
	fi

	return 0
}

# Checks that the CT device mappings match the detected NVIDIA devices.
#
# Returns:
# - 0 when the mappings match
# - 1 otherwise
lmstudio_devices_match() {
	local index=0
	local path
	for path in "${NVIDIA_DEVICES[@]}"; do
		if [[ "$(config_value "${GUEST_CONFIG}" "dev${index}")" != "${path}" ]]; then
			return 1
		fi
		index=$((index + 1))
	done

	local actual_count=0
	local line
	while IFS= read -r line; do
		if [[ "${line}" =~ ^dev[0-9]+:[[:space:]]+ ]]; then
			actual_count=$((actual_count + 1))
		fi
	done <<<"${GUEST_CONFIG}"

	[[ "${actual_count}" -eq "${#NVIDIA_DEVICES[@]}" ]]

	return $?
}

# Detects NVIDIA devices and checks that an existing CT still maps them.
#
# Returns:
# - 0 when the devices are found and any existing CT matches
# - 1 on discovery failure or drift
lmstudio_preflight() {
	discover_nvidia_devices || return 1
	if [[ "${GUEST_EXISTS}" == "true" ]] && ! lmstudio_devices_match; then
		echo "lmstudio_preflight:: existing CT NVIDIA device mappings drifted" >&2
		return 1
	fi

	return 0
}

# Maps each detected NVIDIA device into the CT config.
#
# Side Effects:
# - Sets the devN entries of the CT with pct set
#
# Returns:
# - 0 when every device is attached
# - 1 when a pct call fails
lmstudio_attach_devices() {
	local index=0
	local path
	for path in "${NVIDIA_DEVICES[@]}"; do
		pct set "${VMID}" --"dev${index}" "${path}" || return 1
		index=$((index + 1))
	done

	return 0
}

# Install NVIDIA userspace matching NVIDIA_DRIVER_VERSION with no kernel module.
#
# Reads environment:
# - NVIDIA_DRIVER_VERSION
# - NVIDIA_DRIVER_SHA256, the pinned SHA-256 of that version's installer
#
# Side Effects:
# - Installs build packages, then runs the installer with --no-kernel-module
#
# Returns:
# - 0 on success
# - 1 on failure
install_nvidia_userspace_guest() {
	if [[ ! "${NVIDIA_DRIVER_SHA256:-}" =~ ^[a-f0-9]{64}$ ]]; then
		echo "install_nvidia_userspace_guest:: NVIDIA_DRIVER_SHA256 must be a SHA-256 digest" >&2
		return 1
	fi
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq || return 1
	apt-get install -y -qq curl ca-certificates coreutils build-essential pkg-config libglvnd-dev ||
		return 1
	if [[ ! "${NVIDIA_DRIVER_VERSION:-}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
		echo "install_nvidia_userspace_guest:: invalid NVIDIA_DRIVER_VERSION" >&2
		return 1
	fi
	local temp_dir
	temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/nvidia-userspace.XXXXXX")" || return 1
	trap 'rm -rf "${temp_dir}"; trap - RETURN' RETURN
	local filename="NVIDIA-Linux-x86_64-${NVIDIA_DRIVER_VERSION}.run"
	local installer="${temp_dir}/${filename}"
	local url="https://us.download.nvidia.com/XFree86/Linux-x86_64/${NVIDIA_DRIVER_VERSION}/${filename}"
	curl -fsSL -o "${installer}" "${url}" || return 1
	printf '%s  %s\n' "${NVIDIA_DRIVER_SHA256}" "${installer}" | sha256sum -c - >/dev/null || return 1
	chmod 0755 "${installer}" || return 1
	sh "${installer}" --no-kernel-module --silent --accept-license --no-questions || return 1
	nvidia-smi >/dev/null || return 1

	return 0
}

# Validate port, bind address, and install checksum for llmster install.
#
# Inputs:
# - $1: bind address
#
# Reads environment:
# - LMSTUDIO_PORT
# - LMSTUDIO_INSTALL_SHA256
#
# Returns:
# - 0 when inputs are valid
# - 1 otherwise
validate_lmstudio_install_inputs() {
	local bind_addr="$1"

	if [[ ! "${LMSTUDIO_PORT:-}" =~ ^[0-9]+$ ]] ||
		[[ "${LMSTUDIO_PORT}" -lt 1 || "${LMSTUDIO_PORT}" -gt 65535 ]]; then
		echo "validate_lmstudio_install_inputs:: invalid LMSTUDIO_PORT" >&2
		return 1
	fi
	if [[ ! "${bind_addr}" =~ ^[0-9.]+$ ]]; then
		echo "validate_lmstudio_install_inputs:: invalid LMSTUDIO_BIND" >&2
		return 1
	fi
	if [[ ! "${LMSTUDIO_INSTALL_SHA256:-}" =~ ^[a-f0-9]{64}$ ]]; then
		echo "validate_lmstudio_install_inputs:: invalid LMSTUDIO_INSTALL_SHA256" >&2
		return 1
	fi

	return 0
}

# Download, checksum-verify, and install llmster; update the llama.cpp runtime.
#
# Inputs:
# - $1: LM Studio home directory, usually /root/.lmstudio
#
# Outputs:
# - Prints the absolute path of the lms binary to stdout
#
# Returns:
# - 0 on success
# - 1 on failure
fetch_and_install_lmstudio() {
	local lmstudio_home="$1"
	local temp_dir
	temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/lmstudio-install.XXXXXX")" || return 1
	trap 'rm -rf "${temp_dir}"; trap - RETURN' RETURN
	local install_script="${temp_dir}/install.sh"
	curl -fsSL -o "${install_script}" https://lmstudio.ai/install.sh || return 1
	printf '%s  %s\n' "${LMSTUDIO_INSTALL_SHA256}" "${install_script}" |
		sha256sum -c - >/dev/null || return 1
	bash "${install_script}" || return 1
	local lms_bin="${lmstudio_home}/bin/lms"
	if [[ ! -x "${lms_bin}" ]]; then
		echo "fetch_and_install_lmstudio:: missing ${lms_bin}" >&2
		return 1
	fi
	"${lms_bin}" runtime update llama.cpp || return 1
	printf '%s\n' "${lms_bin}"

	return 0
}

# Write the lmstudio.service unit for the LAN-reachable API.
#
# Inputs:
# - $1: absolute path to the lms binary
# - $2: systemd unit directory
# - $3: bind address
#
# Reads environment:
# - HOME
# - LMSTUDIO_PORT
#
# Returns:
# - 0 on success
# - 1 on failure
write_lmstudio_systemd_unit() {
	local lms_bin="$1"
	local systemd_dir="$2"
	local bind_addr="$3"

	mkdir -p "${systemd_dir}" || return 1
	local unit_temp
	unit_temp="$(mktemp "${systemd_dir}/lmstudio.service.XXXXXX")" || return 1
	if ! cat >"${unit_temp}" <<EOF
[Unit]
Description=LM Studio Server
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
User=root
Environment="HOME=${HOME}"
ExecStartPre=${lms_bin} daemon up
ExecStart=${lms_bin} server start --bind ${bind_addr} --port ${LMSTUDIO_PORT}
ExecStop=${lms_bin} daemon down

[Install]
WantedBy=multi-user.target
EOF
	then
		rm -f "${unit_temp}"
		return 1
	fi

	mv -f "${unit_temp}" "${systemd_dir}/lmstudio.service" || {
		rm -f "${unit_temp}"
		return 1
	}

	return 0
}

# Install llmster, update the llama.cpp runtime, and start the LAN-reachable API.
#
# Reads environment:
# - LMSTUDIO_HOME, LMSTUDIO_SYSTEMD_DIR, LMSTUDIO_BIND, STATIC_IP
# - LMSTUDIO_PORT, LMSTUDIO_INSTALL_SHA256
#
# Side Effects:
# - Installs packages, llmster, and lmstudio.service, then starts the service
#
# Returns:
# - 0 on success
# - 1 on failure
install_lmstudio_guest() {
	export DEBIAN_FRONTEND=noninteractive
	local lmstudio_home="${LMSTUDIO_HOME:-/root/.lmstudio}"
	local systemd_dir="${LMSTUDIO_SYSTEMD_DIR:-/etc/systemd/system}"
	local bind_addr="${LMSTUDIO_BIND:-}"
	if [[ -z "${bind_addr}" ]]; then
		bind_addr="${STATIC_IP%%/*}"
	fi
	if [[ -z "${bind_addr}" ]]; then
		echo "install_lmstudio_guest:: LMSTUDIO_BIND or STATIC_IP is required" >&2
		return 1
	fi
	HOME="${lmstudio_home%/.lmstudio}"
	export HOME
	apt-get update -qq || return 1
	apt-get install -y -qq curl ca-certificates coreutils || return 1
	validate_lmstudio_install_inputs "${bind_addr}" || return 1
	mkdir -p "${lmstudio_home}" || return 1
	local lms_bin
	lms_bin="$(fetch_and_install_lmstudio "${lmstudio_home}")" || return 1
	write_lmstudio_systemd_unit "${lms_bin}" "${systemd_dir}" "${bind_addr}" || return 1
	systemctl daemon-reload || return 1
	systemctl enable --now lmstudio.service || return 1

	return 0
}

# Prints the host NVIDIA driver version.
#
# Outputs:
# - Driver version on stdout
#
# Returns:
# - 0 when a valid version is printed
# - 1 when nvidia-smi fails or the version is invalid
host_nvidia_driver_version() {
	local output
	output="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader)" || return 1
	local version="${output%%$'\n'*}"
	version="${version//[[:space:]]/}"
	if [[ ! "${version}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
		echo "host_nvidia_driver_version:: invalid host driver version '${version}'" >&2
		return 1
	fi
	printf '%s\n' "${version}"

	return 0
}

# Install NVIDIA userspace matching the host driver into the CT.
#
# Side Effects:
# - Runs install_nvidia_userspace_guest inside the CT
#
# Returns:
# - Status of the pct exec call
install_nvidia_userspace() {
	local driver_version
	driver_version="$(host_nvidia_driver_version)" || return 1

	pct exec "${VMID}" -- env NVIDIA_DRIVER_VERSION="${driver_version}" \
		NVIDIA_DRIVER_SHA256="${DEFAULT_NVIDIA_DRIVER_SHA256}" \
		bash -c "$(declare -f install_nvidia_userspace_guest); install_nvidia_userspace_guest"

	return $?
}

# Checks that the CT NVIDIA driver matches the host and nvidia-smi runs in the CT.
#
# Returns:
# - 0 when both checks pass
# - 1 otherwise
verify_lmstudio() {
	local host_version
	host_version="$(host_nvidia_driver_version)" || return 1
	local guest_version
	guest_version="$(pct exec "${VMID}" -- nvidia-smi \
		--query-gpu=driver_version --format=csv,noheader)" || return 1
	guest_version="${guest_version%%$'\n'*}"
	guest_version="${guest_version//[[:space:]]/}"
	if [[ "${guest_version}" != "${host_version}" ]]; then
		echo "verify_lmstudio:: NVIDIA driver mismatch, host ${host_version}, CT ${guest_version}" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- nvidia-smi >/dev/null 2>&1; then
		echo "verify_lmstudio:: nvidia-smi failed in CT" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- systemctl is-enabled --quiet lmstudio.service; then
		echo "verify_lmstudio:: lmstudio.service is not enabled" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- systemctl is-active --quiet lmstudio.service; then
		echo "verify_lmstudio:: lmstudio.service is not active" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- curl -fsS \
		"http://127.0.0.1:${DEFAULT_LMSTUDIO_PORT}/v1/models" >/dev/null; then
		echo "verify_lmstudio:: API health check failed" >&2
		return 1
	fi
	echo "verify_lmstudio:: NVIDIA and LM Studio API healthy"

	return 0
}

# Checks that an existing LM Studio CT passes the driver check.
#
# Returns:
# - 0 when the CT is healthy
# - 1 when the CT needs a rebuild
lmstudio_health() {
	if ! verify_lmstudio; then
		echo "lmstudio_health:: existing CT is unhealthy; rebuild it with --force" >&2
		return 1
	fi

	return 0
}

# Install NVIDIA userspace, llmster, and the network-reachable API service.
#
# Side Effects:
# - Records the NVIDIA and llmster steps under LXC_STATE_PATH/.bootstrap
#
# Returns:
# - 0 on success
# - 1 on failure
lmstudio_bootstrap() {
	bootstrap_step lmstudio_nvidia install_nvidia_userspace || return 1
	bootstrap_step lmstudio_install pct exec "${VMID}" -- env \
		LMSTUDIO_PORT="${DEFAULT_LMSTUDIO_PORT}" \
		LMSTUDIO_BIND="${DEFAULT_LMSTUDIO_BIND}" \
		LMSTUDIO_INSTALL_SHA256="${DEFAULT_LMSTUDIO_INSTALL_SHA256}" \
		STATIC_IP="${STATIC_IP}" \
		bash -c "$(declare -f \
			validate_lmstudio_install_inputs \
			fetch_and_install_lmstudio \
			write_lmstudio_systemd_unit \
			install_lmstudio_guest); install_lmstudio_guest" ||
		return 1

	return 0
}
