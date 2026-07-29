#!/usr/bin/env bash
#
# Central table of hardcoded defaults.
#
# Every config/guests/<name>.sh module is sourced. Add a new guest or
# profile's defaults by dropping a file there; no registration elsewhere is
# needed.
#

_guests_dir="${BASH_SOURCE[0]%/*}/guests"
DEFAULT_VALUES_FILES=("${_guests_dir}"/*.sh)
for _defaults_file in "${DEFAULT_VALUES_FILES[@]}"; do
	source "${_defaults_file}"
done
unset _guests_dir _defaults_file
