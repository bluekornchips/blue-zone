#!/usr/bin/env bash
#
# Ordered cleanup journal for provision rollback.
# LIFO undo of resources created this run.
#

# Globals such as VMID and IMAGE_FILE come from the bundled provision entry.
VMID="${VMID-}"
NAME="${NAME-}"
TEMPLATE_ID="${TEMPLATE_ID-}"
TEMPLATE_NAME="${TEMPLATE_NAME-}"
IMAGE_FILE="${IMAGE_FILE-}"
IMAGE_MARKER="${IMAGE_MARKER-}"
SOURCE_IMAGE_FILE="${SOURCE_IMAGE_FILE-}"
SOURCE_PARTIAL="${SOURCE_PARTIAL-}"
SNIPPETS_DIR="${SNIPPETS_DIR-}"
SNIPPET_NAME="${SNIPPET_NAME-}"
CLEANUP_JOURNAL=()

# Append one resource token created during this provision run.
#
# Inputs:
# - $1: token such as guest, template, snippet, image_marker,
#   baked_image, or source_image
#
# Side Effects:
# - Appends to CLEANUP_JOURNAL for LIFO undo on failure
#
# Returns:
# - 0 always
journal_record() {
	CLEANUP_JOURNAL+=("$1")

	return 0
}

# Undo the guest created this run when VMID and NAME still match.
# Failed checks leave the guest intact and print the reason.
#
# Side Effects:
# - Stops the guest, detaches scsi2, and purges it when every check passes
#
# Returns:
# - 0 always
cleanup_journal_guest() {
	# Journal undo trusts VMID plus expected name for resources this run
	# created. Tags may not exist yet if clone succeeded and tag set failed.
	# Operator-facing destroy stays tag-gated elsewhere.
	local cleanup_config
	if ! cleanup_config="$(qm config "${VMID}" 2>/dev/null)"; then
		echo "cleanup_journal_guest:: cannot inspect created guest; leaving it intact" >&2
		return 0
	fi
	local can_destroy="true"
	if [[ "$(config_value "${cleanup_config}" name)" != "${NAME}" ]] ||
		[[ "$(config_value "${cleanup_config}" template)" == "1" ]]; then
		can_destroy="false"
		echo "cleanup_journal_guest:: created guest ownership check failed" >&2
	fi
	local state
	if [[ "${can_destroy}" == "true" ]]; then
		state="$(qm_status_state "${VMID}" 2>/dev/null)" || state=""
		if [[ -z "${state}" ]]; then
			can_destroy="false"
			echo "cleanup_journal_guest:: cannot query created guest state" >&2
		elif [[ "${state}" == "running" ]] && ! qm stop "${VMID}"; then
			can_destroy="false"
			echo "cleanup_journal_guest:: failed to stop created guest" >&2
		fi
	fi
	if [[ "${can_destroy}" == "true" ]] &&
		printf '%s\n' "${cleanup_config}" | grep -q '^scsi2:'; then
		if ! qm set "${VMID}" --delete scsi2; then
			can_destroy="false"
			echo "cleanup_journal_guest:: failed to detach scsi2" >&2
		fi
	fi
	if [[ "${can_destroy}" == "true" ]] && ! qm destroy "${VMID}" --purge; then
		echo "cleanup_journal_guest:: failed to destroy created guest" >&2
	elif [[ "${can_destroy}" != "true" ]]; then
		echo "cleanup_journal_guest:: leaving created guest intact" >&2
	fi

	return 0
}

# Undo one journaled resource. Ownership checks stay fail-closed.
#
# Inputs:
# - $1: journal token
#
# Side Effects:
# - Removes or destroys the journaled resource when ownership checks pass
#
# Returns:
# - 0 always
cleanup_journal_entry() {
	local entry="$1"

	case "${entry}" in
	guest)
		cleanup_journal_guest
		;;
	template)
		# Same this-run trust as guest: name match is enough for journal undo.
		local cleanup_template
		if cleanup_template="$(qm config "${TEMPLATE_ID}" 2>/dev/null)" &&
			[[ "$(config_value "${cleanup_template}" name)" == "${TEMPLATE_NAME}" ]]; then
			if ! qm destroy "${TEMPLATE_ID}" --purge; then
				echo "cleanup_journal_entry:: failed to destroy created template" >&2
			fi
		else
			echo "cleanup_journal_entry:: created template ownership check failed" >&2
		fi
		;;
	snippet)
		if [[ -f "${SNIPPETS_DIR}/${SNIPPET_NAME}" ]]; then
			rm -f "${SNIPPETS_DIR}/${SNIPPET_NAME}"
		fi
		;;
	image_marker)
		if [[ -f "${IMAGE_MARKER}" ]]; then
			rm -f "${IMAGE_MARKER}"
		fi
		;;
	baked_image)
		if [[ -f "${IMAGE_FILE}" ]]; then
			rm -f "${IMAGE_FILE}"
		fi
		;;
	source_image)
		if [[ -f "${SOURCE_IMAGE_FILE}" ]]; then
			rm -f "${SOURCE_IMAGE_FILE}"
		fi
		;;
	*)
		echo "cleanup_journal_entry:: unknown journal token ${entry}" >&2
		;;
	esac

	return 0
}

# Walk the cleanup journal newest-first and undo created resources.
#
# Side Effects:
# - Undoes every entry in CLEANUP_JOURNAL and removes any partial image download
#
# Returns:
# - 0 always
cleanup_created_resources() {
	local i
	for ((i = ${#CLEANUP_JOURNAL[@]} - 1; i >= 0; i--)); do
		cleanup_journal_entry "${CLEANUP_JOURNAL[i]}"
	done
	if [[ -n "${SOURCE_PARTIAL}" && -f "${SOURCE_PARTIAL}" ]]; then
		rm -f "${SOURCE_PARTIAL}"
	fi

	return 0
}

# Removes resources created by this run when the script exits with an error.
#
# Side Effects:
# - Calls cleanup_created_resources when the exit status is nonzero
#
# Returns:
# - The script exit status, passed through unchanged
cleanup_on_exit() {
	local status=$?
	trap - EXIT

	if [[ "${status}" -ne 0 ]]; then
		cleanup_created_resources
	fi

	return "${status}"
}
