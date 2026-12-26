#!/usr/bin/env bash
#
# Syncthing LXC profile helpers. Bundled with scripts/guests/lxc/provision.sh.
# Always-on peer hub: install Syncthing, enable remote GUI, set admin password.
# Leaves folders, devices, and relays to Syncthing defaults and the GUI.
#

SYNCTHING_GUI_PASSWORD="${SYNCTHING_GUI_PASSWORD:-}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-${DEFAULT_APT_KEYRINGS_DIR}}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-${DEFAULT_APT_SOURCES_DIR}}"
APT_PREFERENCES_DIR="${APT_PREFERENCES_DIR:-${DEFAULT_SYNCTHING_APT_PREFERENCES_DIR}}"
SYNCTHING_HOME="${SYNCTHING_HOME:-/var/lib/syncthing}"
SYNCTHING_GUI_ADDRESS="${SYNCTHING_GUI_ADDRESS:-${DEFAULT_SYNCTHING_GUI_ADDRESS}}"
SYNCTHING_GUI_USER="${SYNCTHING_GUI_USER:-${DEFAULT_SYNCTHING_GUI_USER}}"
SYNCTHING_SYSTEMD_DIR="${SYNCTHING_SYSTEMD_DIR:-/etc/systemd/system}"

# Set workstation parse defaults for memory, cores, and rootfs.
#
# Side Effects:
# - Sets GUEST_CONFIG_MEMORY_DEFAULT, GUEST_CONFIG_CORES_DEFAULT, and GUEST_CONFIG_LXC_ROOTFS_GB
#
# Returns:
# - 0 always
syncthing_resource_defaults() {
	GUEST_CONFIG_MEMORY_DEFAULT="${DEFAULT_SYNCTHING_MEMORY_MB}"
	GUEST_CONFIG_CORES_DEFAULT="${DEFAULT_SYNCTHING_CORES}"
	GUEST_CONFIG_LXC_ROOTFS_GB="${DEFAULT_SYNCTHING_ROOTFS_GB}"

	return 0
}

# Sets the guest mount target for the Syncthing state directory.
#
# Side Effects:
# - Sets MOUNT_TARGET
#
# Returns:
# - 0 always
syncthing_set_mount_target() {
	MOUNT_TARGET="/var/lib/syncthing"

	return 0
}

# Sets the owner and mode of the Syncthing state path for the unprivileged CT.
#
# Side Effects:
# - Changes the owner and mode of LXC_STATE_PATH
#
# Returns:
# - 0 when both changes succeed
# - 1 otherwise
syncthing_prepare_state() {
	chown --no-dereference 100000:100000 "${LXC_STATE_PATH}" || return 1
	chmod 0750 "${LXC_STATE_PATH}" || return 1

	return 0
}

# Append the syncthing GUI password to GUEST_PROVISION_SECRETS on the workstation.
#
# Reads environment:
# - SYNCTHING_GUI_PASSWORD
#
# Side Effects:
# - Appends to GUEST_PROVISION_SECRETS
#
# Returns:
# - 0 always
syncthing_provision_env() {
	GUEST_PROVISION_SECRETS+=("SYNCTHING_GUI_PASSWORD=${SYNCTHING_GUI_PASSWORD:-}")
	return 0
}

# Checks that the Syncthing GUI password is set and is not the placeholder.
#
# Returns:
# - 0 when the password is set
# - 1 otherwise
syncthing_preflight() {
	if [[ -z "${SYNCTHING_GUI_PASSWORD}" || "${SYNCTHING_GUI_PASSWORD}" == "CHANGEME" ]]; then
		echo "syncthing_preflight:: SYNCTHING_GUI_PASSWORD is required for the syncthing profile" >&2
		return 1
	fi

	return 0
}

# Attaches no devices, since Syncthing needs no device mappings.
#
# Returns:
# - 0 always
syncthing_attach_devices() {
	return 0
}

# Validate GUI password and listen address for install.
#
# Reads environment:
# - SYNCTHING_GUI_PASSWORD, SYNCTHING_GUI_ADDRESS
#
# Returns:
# - 0 when inputs are valid
# - 1 otherwise
validate_syncthing_install_inputs() {
	if [[ -z "${SYNCTHING_GUI_PASSWORD:-}" || "${SYNCTHING_GUI_PASSWORD}" == "CHANGEME" ]]; then
		echo "validate_syncthing_install_inputs:: invalid SYNCTHING_GUI_PASSWORD" >&2
		return 1
	fi
	if [[ ! "${SYNCTHING_GUI_ADDRESS:-}" =~ ^[0-9.]+:[0-9]+$ ]]; then
		echo "validate_syncthing_install_inputs:: invalid SYNCTHING_GUI_ADDRESS" >&2
		return 1
	fi

	return 0
}

# Install Syncthing from the official apt repository.
#
# Reads environment:
# - APT_KEYRINGS_DIR, APT_SOURCES_DIR
#
# Side Effects:
# - Writes the apt keyring, sources list, and preferences file, then installs syncthing
#
# Returns:
# - 0 on success
# - 1 on failure
install_syncthing_apt_guest() {
	# Defaults live here too: bootstrap runs this via declare -f inside the CT,
	# so file-level APT_* assignments on the node are not present.
	local keyrings_dir="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
	local sources_dir="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
	local preferences_dir="${APT_PREFERENCES_DIR:-/etc/apt/preferences.d}"

	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq || return 1
	apt-get install -y -qq curl ca-certificates || return 1
	install -m 0755 -d "${keyrings_dir}" "${sources_dir}" || return 1
	local key_temp
	key_temp="$(mktemp "${keyrings_dir}/syncthing.gpg.XXXXXX")" || return 1
	curl -fsSL -o "${key_temp}" https://syncthing.net/release-key.gpg || return 1
	chmod 0644 "${key_temp}" || return 1
	mv "${key_temp}" "${keyrings_dir}/syncthing-archive-keyring.gpg" || return 1
	local list_temp
	list_temp="$(mktemp "${sources_dir}/syncthing.list.XXXXXX")" || return 1
	# printf avoids heredoc breakage when this function is sent through declare -f.
	if ! printf 'deb [signed-by=%s/syncthing-archive-keyring.gpg] https://apt.syncthing.net/ syncthing stable-v2\n' \
		"${keyrings_dir}" >"${list_temp}"; then
		rm -f "${list_temp}"
		return 1
	fi

	mv -f "${list_temp}" "${sources_dir}/syncthing.list" || {
		rm -f "${list_temp}"
		return 1
	}

	mkdir -p "${preferences_dir}" || return 1
	printf 'Package: *\nPin: origin apt.syncthing.net\nPin-Priority: 990\n' \
		>"${preferences_dir}/syncthing.pref" || return 1
	apt-get update -qq || return 1
	apt-get install -y -qq syncthing || return 1

	return 0
}

# Write the syncthing.service unit for the dedicated system user.
#
# Inputs:
# - $1: Syncthing home directory
# - $2: systemd unit directory
#
# Side Effects:
# - Writes syncthing.service under the systemd unit directory through a temp file and rename
#
# Returns:
# - 0 on success
# - 1 on failure
write_syncthing_systemd_unit() {
	local home_dir="$1"
	local systemd_dir="$2"

	mkdir -p "${systemd_dir}" || return 1
	local unit_temp
	unit_temp="$(mktemp "${systemd_dir}/syncthing.service.XXXXXX")" || return 1
	# printf avoids heredoc breakage when this function is sent through declare -f.
	if ! printf '%s\n' \
		'[Unit]' \
		'Description=Syncthing' \
		'Documentation=https://docs.syncthing.net/' \
		'After=network-online.target' \
		'Wants=network-online.target' \
		'' \
		'[Service]' \
		'User=syncthing' \
		'Group=syncthing' \
		"ExecStart=/usr/bin/syncthing serve --no-browser --home=${home_dir}" \
		'Restart=on-failure' \
		'SuccessExitStatus=3 4' \
		'RestartForceExitStatus=3 4' \
		'Environment=STNORESTART=1' \
		'' \
		'[Install]' \
		'WantedBy=multi-user.target' \
		>"${unit_temp}"; then
		rm -f "${unit_temp}"
		return 1
	fi

	mv -f "${unit_temp}" "${systemd_dir}/syncthing.service" || {
		rm -f "${unit_temp}"
		return 1
	}

	return 0
}

# Patch the GUI listen address in config.xml without a running daemon.
#
# Inputs:
# - $1: path to config.xml
# - $2: listen address, for example 0.0.0.0:8384
#
# Returns:
# - 0 when the address element is set
# - 1 when the file has no address element or sed fails
set_syncthing_gui_address() {
	local config_xml="$1"
	local address="$2"

	if grep -Fq -- "<address>${address}</address>" "${config_xml}"; then
		return 0
	fi
	if ! grep -Eq -- '<address>[^<]+</address>' "${config_xml}"; then
		echo "set_syncthing_gui_address:: missing GUI address element" >&2
		return 1
	fi
	sed -i "s|<address>[^<]*</address>|<address>${address}</address>|" \
		"${config_xml}" || return 1

	return 0
}

# Ensure Syncthing home exists and GUI is enabled with admin password.
#
# Syncthing 2 `cli config` talks to a live REST API. Provision configures the
# layout offline with `generate` for auth and a direct address patch, then the
# service starts with the finished config.
#
# Inputs:
# - $1: Syncthing home directory
#
# Reads environment:
# - SYNCTHING_GUI_PASSWORD, SYNCTHING_GUI_ADDRESS, SYNCTHING_GUI_USER
#
# Returns:
# - 0 on success
# - 1 on failure
configure_syncthing_gui_guest() {
	local home_dir="$1"
	local config_xml="${home_dir}/config.xml"

	mkdir -p "${home_dir}" || return 1
	# generate creates a fresh config, or updates GUI auth on an existing one.
	syncthing generate --home="${home_dir}" \
		--gui-user="${SYNCTHING_GUI_USER}" \
		--gui-password="${SYNCTHING_GUI_PASSWORD}" || return 1
	set_syncthing_gui_address "${config_xml}" "${SYNCTHING_GUI_ADDRESS}" ||
		return 1
	if ! grep -Fq -- "<address>${SYNCTHING_GUI_ADDRESS}</address>" "${config_xml}"; then
		echo "configure_syncthing_gui_guest:: GUI address was not applied" >&2
		return 1
	fi
	if ! grep -Fq -- "<user>${SYNCTHING_GUI_USER}</user>" "${config_xml}"; then
		echo "configure_syncthing_gui_guest:: GUI user was not applied" >&2
		return 1
	fi
	if ! grep -Eq -- '<password>\$2[aby]?\$' "${config_xml}"; then
		echo "configure_syncthing_gui_guest:: GUI password hash was not applied" >&2
		return 1
	fi

	return 0
}

# Install Syncthing, configure remote GUI auth, and start the service.
#
# Reads environment:
# - SYNCTHING_HOME, SYNCTHING_SYSTEMD_DIR, SYNCTHING_GUI_PASSWORD
# - SYNCTHING_GUI_ADDRESS, SYNCTHING_GUI_USER
#
# Side Effects:
# - Installs Syncthing packages, system user, config.xml, and syncthing.service
#
# Returns:
# - 0 on success
# - 1 on failure
install_syncthing_guest() {
	# Defaults live here too: bootstrap runs this via declare -f inside the CT.
	local home_dir="${SYNCTHING_HOME:-/var/lib/syncthing}"
	local systemd_dir="${SYNCTHING_SYSTEMD_DIR:-/etc/systemd/system}"

	validate_syncthing_install_inputs || return 1
	install_syncthing_apt_guest || return 1
	if ! getent group syncthing >/dev/null 2>&1; then
		groupadd --system syncthing || return 1
	fi
	if ! getent passwd syncthing >/dev/null 2>&1; then
		useradd --system --home "${home_dir}" --shell /usr/sbin/nologin \
			--gid syncthing --no-create-home syncthing || return 1
	fi
	mkdir -p "${home_dir}" || return 1
	configure_syncthing_gui_guest "${home_dir}" || return 1
	# Bind-mounted host dirs lost+found and .bootstrap are not chownable in an
	# unprivileged CT; own only Syncthing's files.
	chown syncthing:syncthing "${home_dir}" || return 1
	find "${home_dir}" -mindepth 1 \( -name lost+found -o -name .bootstrap \) -prune -o \
		-exec chown -R syncthing:syncthing {} + || return 1
	write_syncthing_systemd_unit "${home_dir}" "${systemd_dir}" || return 1
	systemctl daemon-reload || return 1
	systemctl enable --now syncthing.service || return 1

	return 0
}

# Checks that syncthing.service is enabled and active and that the GUI health endpoint answers in the CT.
#
# Returns:
# - 0 when every check passes
# - 1 otherwise
verify_syncthing() {
	local gui_port="${DEFAULT_SYNCTHING_GUI_PORT}"

	if ! pct exec "${VMID}" -- systemctl is-enabled --quiet syncthing.service; then
		echo "verify_syncthing:: syncthing.service is not enabled" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- systemctl is-active --quiet syncthing.service; then
		echo "verify_syncthing:: syncthing.service is not active" >&2
		return 1
	fi
	if ! pct exec "${VMID}" -- curl -fsS \
		"http://127.0.0.1:${gui_port}/rest/noauth/health" >/dev/null; then
		echo "verify_syncthing:: GUI health check failed" >&2
		return 1
	fi
	echo "verify_syncthing:: Syncthing healthy"

	return 0
}

# Checks that an existing Syncthing CT passes verify_syncthing.
#
# Returns:
# - 0 when the CT is healthy
# - 1 when the CT needs a rebuild
syncthing_health() {
	if ! verify_syncthing; then
		echo "syncthing_health:: existing CT is unhealthy; rebuild it with --force" >&2
		return 1
	fi

	return 0
}

# Install Syncthing and enable the password-protected remote GUI.
#
# Side Effects:
# - Runs the install through pct exec, which passes the GUI password on argv
# - Records the install step under LXC_STATE_PATH/.bootstrap
#
# Returns:
# - 0 when Syncthing is installed and reports a device ID
# - 1 on failure
syncthing_bootstrap() {
	# pct exec and syncthing generate put the password on argv, visible in process lists.
	bootstrap_step syncthing_install pct exec "${VMID}" -- env \
		SYNCTHING_GUI_PASSWORD="${SYNCTHING_GUI_PASSWORD}" \
		SYNCTHING_GUI_ADDRESS="${DEFAULT_SYNCTHING_GUI_ADDRESS}" \
		SYNCTHING_GUI_USER="${DEFAULT_SYNCTHING_GUI_USER}" \
		SYNCTHING_HOME=/var/lib/syncthing \
		SYNCTHING_SYSTEMD_DIR=/etc/systemd/system \
		APT_KEYRINGS_DIR="${DEFAULT_APT_KEYRINGS_DIR}" \
		APT_SOURCES_DIR="${DEFAULT_APT_SOURCES_DIR}" \
		APT_PREFERENCES_DIR="${DEFAULT_SYNCTHING_APT_PREFERENCES_DIR}" \
		bash -c "$(declare -f \
			validate_syncthing_install_inputs \
			install_syncthing_apt_guest \
			write_syncthing_systemd_unit \
			set_syncthing_gui_address \
			configure_syncthing_gui_guest \
			install_syncthing_guest); install_syncthing_guest" ||
		return 1
	local device_id
	device_id="$(pct exec "${VMID}" -- syncthing device-id --home=/var/lib/syncthing)" ||
		return 1
	echo "syncthing_bootstrap:: device ID ${device_id}"

	return 0
}
