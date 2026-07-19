command_name="${1:-}"
vmid="${2:-}"

case "${command_name}" in
config)
	if [[ "${QM_QUERY_ERROR_ID:-}" == "${vmid}" ]]; then
		echo "query transport failed" >&2
		exit 1
	fi
	if [[ ! -f "${CONF_DIR}/${vmid}.config" ]]; then
		echo "Configuration file does not exist" >&2
		exit 1
	fi
	cat "${CONF_DIR}/${vmid}.config"
	;;
create)
	printf 'name: blue-zone-debian-12-cloud\n' >"${CONF_DIR}/${vmid}.config"
	;;
clone)
	guest_id="${3}"
	printf 'name: test-guest\n' >"${CONF_DIR}/${guest_id}.config"
	;;
set)
	touch "${CONF_DIR}/${vmid}.config"
	case "${3:-}" in
	--tags)
		printf 'tags: %s\n' "${4}" >>"${CONF_DIR}/${vmid}.config"
		;;
	--scsi2)
		printf 'scsi2: %s\n' "${4}" >>"${CONF_DIR}/${vmid}.config"
		;;
	--delete)
		if [[ "${4:-}" == "scsi2" ]]; then
			grep -v '^scsi2:' "${CONF_DIR}/${vmid}.config" \
				>"${CONF_DIR}/${vmid}.config.tmp"
			mv "${CONF_DIR}/${vmid}.config.tmp" "${CONF_DIR}/${vmid}.config"
		fi
		;;
	esac
	;;
template)
	printf 'template: 1\n' >>"${CONF_DIR}/${vmid}.config"
	;;
status)
	[[ -f "${CONF_DIR}/${vmid}.config" ]] || exit 1
	printf 'status: %s\n' "${QM_STATE:-stopped}"
	;;
start)
	if [[ "${QM_FAIL_START:-}" == "1" ]]; then
		exit 1
	fi
	;;
guest)
	cat <<'JSON'
[{"name":"eth0","ip-addresses":[{"ip-address":"203.0.113.50","ip-address-type":"ipv4"}]}]
JSON
	;;
destroy)
	rm -f "${CONF_DIR}/${vmid}.config"
	;;
stop | resize)
	;;
*)
	exit 1
	;;
esac
