#!/bin/bash
# Check that every program and library in the installed packages finds all the
# shared libraries it links.
#
#   verify/check-linkage.sh 'dovecot*'
#
# A package can install and still ship a file that won't load, when a library
# it links is missing or was renamed. Plugins are loaded by processes that
# already hold the package's own libraries, so libraries are checked with the
# package's library directories on the search path. Programs are checked
# without, so a wrong RUNPATH still fails.
#
# The same file is in postfix.AmazonLinux and dovecot.AmazonLinux.

set -u -o pipefail

PATTERN=${1:?usage: check-linkage.sh <package pattern>}

mapfile -t pkgs < <(rpm -qa --qf '%{name}\n' "$PATTERN" |
	grep -vE -- '-(debuginfo|debugsource)$' | sort)
[ "${#pkgs[@]}" -gt 0 ] || {
	echo "no installed package matches $PATTERN"
	exit 1
}
printf 'checking %s\n' "${pkgs[@]}"

is_elf() {
	[ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 7f454c46 ]
}

# Every directory that holds one of these packages' libraries.
libpath=$(for p in "${pkgs[@]}"; do rpm -ql "$p"; done |
	grep -E '\.so(\.[0-9]+)*$' | xargs -r -n1 dirname | sort -u | paste -sd:)

fail=0
checked=0
for p in "${pkgs[@]}"; do
	while read -r f; do
		if [ ! -f "$f" ] || [ -L "$f" ] || ! is_elf "$f"; then
			continue
		fi
		case $f in
		*.so | *.so.*) out=$(LD_LIBRARY_PATH=$libpath ldd "$f" 2>&1) ;;
		*) out=$(ldd "$f" 2>&1) ;;
		esac
		checked=$((checked + 1))
		if missing=$(grep 'not found' <<<"$out"); then
			echo "$p: $f"
			echo "$missing"
			fail=1
		fi
	done < <(rpm -ql "$p")
done

echo "checked $checked files"
[ "$checked" -gt 0 ] || {
	echo "found no programs or libraries to check"
	exit 1
}
exit $fail
