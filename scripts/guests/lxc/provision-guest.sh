#!/usr/bin/env bash
#
# Create or start a managed unprivileged LXC and bootstrap its profile.
#

VMID="${VMID-}"
NAME="${NAME-}"
STORAGE="${STORAGE-}"
MEMORY_MB="${MEMORY_MB-}"
CORES="${CORES-}"
PUBKEY_BASE64="${PUBKEY_BASE64-}"
LXC_OSTEMPLATE="${LXC_OSTEMPLATE-}"
LXC_STATE_PATH="${LXC_STATE_PATH-}"
LXC_ROOTFS_GB="${LXC_ROOTFS_GB-}"
GUEST_EXISTS="${GUEST_EXISTS-}"

# Enable key-only root SSH inside the CT.
#
# Reads environment:
# - PUBKEY_BASE64
#
# Side Effects:
# - Writes /root/.ssh/authorized_keys and sshd drop-in
# - Restarts ssh or sshd
#
# Returns:
# - 0 on success
# - 1 on failure
bootstrap_root_ssh() {
	local ssh_dir="/root/.ssh"
	local auth_keys="${ssh_dir}/authorized_keys"

	if [[ -z "${PUBKEY_BASE64:-}" ]]; then
		echo "bootstrap_root_ssh:: PUBKEY_BASE64 is required" >&2
		return 1
	fi

	local pubkey
	pubkey="$(printf '%s' "${PUBKEY_BASE64}" | base64 -d)" || return 1
	mkdir -p "${ssh_dir}" || return 1
	chmod 700 "${ssh_dir}" || return 1
	printf '%s\n' "${pubkey}" >"${auth_keys}" || return 1
	chmod 600 "${auth_keys}" || return 1
	# printf avoids heredoc breakage when this function is sent through declare -f
	# into pct exec bash -c.
	local sshd_temp
	sshd_temp="$(mktemp /etc/ssh/sshd_config.d/99-blue-zone.conf.XXXXXX)" || return 1
	if ! printf '%s\n' \
		'PermitRootLogin prohibit-password' \
		'PasswordAuthentication no' \
		'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512' \
		>"${sshd_temp}"; then
		rm -f "${sshd_temp}"
		return 1
	fi

	mv -f "${sshd_temp}" /etc/ssh/sshd_config.d/99-blue-zone.conf || {
		rm -f "${sshd_temp}"
		return 1
	}

	if systemctl restart sshd >/dev/null 2>&1; then
		:
	elif systemctl restart ssh >/dev/null 2>&1; then
		:
	else
		echo "bootstrap_root_ssh:: failed to restart ssh" >&2
		return 1
	fi

	return 0
}

# Creates the LXC state directory after checking its resolved path.
#
# Side Effects:
# - Creates LXC_STATE_PATH and prepares its owner and mode
#
# Returns:
# - 0 when the state directory is ready
# - 1 otherwise
ensure_state_dir() {
	validate_state_path_resolution || return 1
	mkdir -p "${LXC_STATE_PATH}" || return 1
	validate_state_path_resolution || return 1
	lxc_profile_call prepare_state || return 1

	return 0
}

# Create one managed CT with bind mount and profile devices.
#
# Side Effects:
# - Clears ${LXC_STATE_PATH}/.bootstrap, so a new CT bootstraps from scratch
# - Creates CT, tags it, attaches mp0 and devices, starts it
# - Records journal ct on success of pct create
#
# Returns:
# - 0 when create and start succeed
# - 1 on failure
create_guest() {
	echo "create_guest:: create managed LXC ${VMID}"
	rm -rf "${LXC_STATE_PATH}/.bootstrap" || return 1
	local features
	features="$(desired_features)" || return 1
	# Remote run-script.sh sets umask 077 for secrets. That makes pct create
	# build /var/lib/lxc/<vmid> as mode 0700, and lxc-usernsexec then cannot
	# extract the template as mapped UID 100000. Use a permissive umask only
	# for create.
	old_umask="$(umask)"
	umask 022
	if ! pct create "${VMID}" "${LXC_OSTEMPLATE}" \
		--hostname "${NAME}" \
		--storage "${STORAGE}" \
		--rootfs "${STORAGE}:${LXC_ROOTFS_GB}" \
		--memory "${MEMORY_MB}" \
		--cores "${CORES}" \
		--net0 "$(desired_net)" \
		--unprivileged 1 \
		--features "${features}" \
		--onboot 1 \
		--start 0; then
		umask "${old_umask}"
		return 1
	fi
	umask "${old_umask}"
	journal_record ct
	pct set "${VMID}" --tags blue-zone || return 1
	pct set "${VMID}" --mp0 "$(desired_mp0)" || return 1
	lxc_profile_call attach_devices || return 1
	pct start "${VMID}" || return 1

	return 0
}

# Starts a managed CT, or creates it when it does not exist.
#
# Side Effects:
# - Starts the existing CT or creates a new one
#
# Returns:
# - 0 when the CT is running or created
# - 1 otherwise
ensure_guest() {
	if [[ "${GUEST_EXISTS}" == "true" ]]; then
		proxmox_ensure_running pct "${VMID}" || return 1
		echo "ensure_guest:: managed configuration matches"
		return 0
	fi
	create_guest || return 1

	return 0
}

# Waits up to 120 seconds for pct exec to reach the CT.
#
# Returns:
# - 0 when pct exec succeeds before the deadline
# - 1 when the wait times out
wait_agent() {
	local deadline=$((SECONDS + 120))
	while ((SECONDS < deadline)); do
		if pct exec "${VMID}" -- true >/dev/null 2>&1; then
			return 0
		fi
		sleep 2
	done
	echo "wait_agent:: timed out waiting for pct exec" >&2

	return 1
}

# Runs the root SSH bootstrap inside the CT with the public key.
#
# Side Effects:
# - Installs the public key for root inside the CT
#
# Returns:
# - Status of the pct exec call
bootstrap_root_ssh_remote() {
	pct exec "${VMID}" -- env \
		PUBKEY_BASE64="${PUBKEY_BASE64}" \
		bash -c "$(declare -f bootstrap_root_ssh); bootstrap_root_ssh"

	return $?
}

# Run root SSH and profile bootstrap steps that have no completion record.
#
# Side Effects:
# - Installs the managed public key for root inside the CT
# - Runs profile bootstrap hooks, for example Tailscale or LM Studio install
#
# Returns:
# - 0 on success
# - 1 on failure
bootstrap_profile() {
	bootstrap_step root_ssh bootstrap_root_ssh_remote || return 1
	lxc_profile_call bootstrap || return 1

	return 0
}

# Run one bootstrap step unless its completion record exists, then write the record.
#
# Inputs:
# - $1: step name, used as the record file name
# - $2 and later: command that performs the step
#
# Reads environment:
# - LXC_STATE_PATH
#
# Side Effects:
# - Creates ${LXC_STATE_PATH}/.bootstrap/<name> after the command succeeds
#
# Returns:
# - 0 when the step is recorded or was already recorded
# - 1 when the command or the record write fails
bootstrap_step() {
	local name="$1"
	local record_dir="${LXC_STATE_PATH}/.bootstrap"
	shift

	mkdir -p "${record_dir}" || return 1
	if [[ -e "${record_dir}/${name}" ]]; then
		echo "bootstrap_step:: ${name} already done"
		return 0
	fi
	"$@" || return 1
	: >"${record_dir}/${name}" || return 1

	return 0
}
