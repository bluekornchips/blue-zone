#!/usr/bin/env bash
#
# Shared command mocks.
#

mock_ssh() {
	ssh() {
		printf 'ssh mock'
		printf ' <%s>' "$@"
		printf '\n'

		return 0
	}
	export -f ssh

	return 0
}

mock_ssh_fail() {
	ssh() {
		printf 'ssh mock failure\n' >&2

		return 1
	}
	export -f ssh

	return 0
}

mock_ssh_provision() {
	MOCK_SSH_GUEST_IP="${1:-203.0.113.50}"
	export MOCK_SSH_GUEST_IP

	ssh() {
		printf 'ssh mock'
		printf ' <%s>' "$@"
		printf '\n'
		if [[ "$*" == *blue-zone-provision* || "$*" == *base64\ -d* ]]; then
			printf 'GUEST_IP=%s\n' "${MOCK_SSH_GUEST_IP}"
		fi

		return 0
	}
	export -f ssh

	return 0
}

mock_rsync() {
	rsync() {
		printf 'rsync mock'
		printf ' <%s>' "$@"
		printf '\n'

		return 0
	}
	export -f rsync

	return 0
}

mock_ssh_keygen() {
	ssh-keygen() {
		if [[ "${1:-}" == "-F" ]]; then
			return 1
		fi
		printf 'ssh-keygen mock'
		printf ' <%s>' "$@"
		printf '\n'

		local output=""
		local previous=""
		local argument
		for argument in "$@"; do
			if [[ "${previous}" == "-f" ]]; then
				output="${argument}"
			fi
			previous="${argument}"
		done
		if [[ -n "${output}" ]]; then
			mkdir -p "$(dirname "${output}")"
			: >"${output}"
			printf 'ssh-ed25519 AAAA mock\n' >"${output}.pub"
		fi

		return 0
	}
	export -f ssh-keygen

	return 0
}

write_mock_ssh_keys() {
	mkdir -p "${SSH_KEYS_DIR}"
	printf 'mock key file\n' >"${SSH_KEYS_DIR}/blue-zone_ed25519"
	printf 'ssh-ed25519 AAAA mock\n' >"${SSH_KEYS_DIR}/blue-zone_ed25519.pub"

	return 0
}
