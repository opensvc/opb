#!/bin/bash
#
# rundeck-build-publish.sh: build the opensvc packages of a distro, then
# publish them, while holding a lock on the distro.
#
# The builds of a distro share their build tree (tools/tmp/<build>/<distro>)
# and their output directory (tools/out/<distro>), and each build empties
# them first. Two builds of the same distro running at the same time make
# one of them fail, or publish the packages of the other: the v3.0.0-rc76
# debian13 release build failed when a main build of debian13 started 30s
# later. The lock covers the publication too, because the output directory
# must not change between the build and its publication.
#
# The distro lock is taken before the build slot, so a build waiting for
# its distro does not hold a slot.
#
# usage: env NAME=<distro> CODE=<code> [RELEASE_NAME=..] [PRERELEASE=..]
#            [TARGETREPOENV=..] rundeck-build-publish.sh
#
# env:
#   DISTRO_LOCK_DIR   lock files directory (default /var/tmp/opb-build-slots)
#   DISTRO_LOCK_WAIT  max seconds to wait for the distro (default 10800)

OPBDOCKER="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
OPBROOT="${OPBDOCKER}/.."

# shell trace on demand: OPB_DEBUG=1
if [ -n "${OPB_DEBUG:-}" ] ; then set -x ; fi

[[ -z $NAME ]] && {
	echo "$0: variable NAME is not defined"
	exit 1
}

DIR=${DISTRO_LOCK_DIR:-/var/tmp/opb-build-slots}
WAIT=${DISTRO_LOCK_WAIT:-10800}

mkdir -p "$DIR" || exit 1

exec {fd}>>"$DIR/distro.$NAME"
start=$(date +%s)
if ! flock -n "$fd" ; then
	echo "$0: another build of $NAME is running, waiting"
	flock -w "$WAIT" "$fd" || {
		echo "$0: $NAME still locked after ${WAIT}s, giving up" >&2
		exit 1
	}
fi
echo "$0: lock on $NAME acquired after $(( $(date +%s) - start ))s"

"${OPBROOT}/tools/build-slot.sh" "${OPBDOCKER}/rundeck-pkg.sh" || exit 1
"${OPBROOT}/scripts/publish.sh" "$NAME" || exit 1
exit 0
