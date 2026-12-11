#!/bin/bash

OPBDOCKER="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
OPBROOT="${OPBDOCKER}/.."

cd ${OPBDOCKER} || exit 1

. ${OPBROOT}/environment.sh
# shell trace on demand: OPB_DEBUG=1
if [ -n "${OPB_DEBUG:-}" ] ; then set -x ; fi
[[ -z $NAME ]] && {
	echo "$0: variable NAME is not defined"
	exit 1
}

LREPO=${REPOS[$NAME]}
if [ -n "${TARGETREPOENV:-}" ] ; then
	echo "variable TARGETREPOENV is set to ${TARGETREPOENV}"
	LREPO=$(echo $LREPO|sed -e "s@dev-@${TARGETREPOENV}-@")
	echo "variable LREPO now points to ${LREPO}"
fi

if [ -n "${RELEASE_NAME:-}" ] ; then
    [ "${PRERELEASE:-}" = true ] && LREPO=uat${LREPO#dev} || LREPO=prod${LREPO#dev}
fi

echo "$0 starting..."
echo "NAME=$NAME"
echo "CODE=$CODE"
echo "LREPO=$LREPO"
echo

[[ -z $LREPO ]] && {
	echo "$0: package repository LREPO is not defined"
	exit 1
}

# a pull request runs its code in the container, with the signing key:
# build only the pull requests of trusted authors, and only the head
# commit the gate saw (see pr-gate.sh)
PR_HEAD_SHA=
if [[ ${CODE:-} =~ ^pull/([1-9][0-9]*)$ ]] ; then
    PR_HEAD_SHA=$(${OPBDOCKER}/pr-gate.sh ${BASH_REMATCH[1]}) || {
        echo "$0: pull request build refused"
        exit 1
    }
fi

TIMESTAMP=$(date --utc +%Y%m%d%H%M%S)
echo "${TIMESTAMP} docker run -e OSVC_CODE_TO_BUILD=${CODE} -e OSVC_PR_HEAD_SHA=${PR_HEAD_SHA} -e OSVCDIST=${NAME} -e OSVCREPO=$LREPO -e OSVC_RELEASE_NAME=${RELEASE_NAME} -e OSVC_PRERELEASE=${PRERELEASE} -v ${OPBROOT}/tools:/tools --rm $NAME:pkgbuild build" | tee -a $0.log

docker run -e OSVC_CODE_TO_BUILD=${CODE} -e OSVC_PR_HEAD_SHA=${PR_HEAD_SHA} -e OSVCDIST=${NAME} -e OSVCREPO=$LREPO -e OSVC_RELEASE_NAME=${RELEASE_NAME} -e OSVC_PRERELEASE=${PRERELEASE} -v ${OPBROOT}/tools:/tools --rm $NAME:pkgbuild build || {
    echo "$0: error while trying to build package"
    exit 1
}
