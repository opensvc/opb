#!/bin/bash
#
# pr-gate.sh: decide if a github pull request of opensvc/om3 may be built
# automatically. Runs on the build host, before the build container: the
# pull request code runs in the container, along with the package signing
# key, so only the code of trusted authors may get there.
#
# A pull request is trusted when its author is an owner, member or
# collaborator of the repository, or when its branch is in opensvc/om3
# (only the people who can write to the repository can push one there,
# ex dependabot). Any other pull request is refused, unless PR_APPROVED_SHA
# is its current head commit: a member read the code of this commit and
# approved its build.
#
# On success, prints the head commit id: the build must check that it
# builds this commit, and not a newer one pushed after the decision.
# Fails closed: a github api error refuses the build.
#
# usage: pr-gate.sh <pull request number>
# env:
#   GH_TOKEN         github token, avoids the anonymous api rate limit
#   PR_APPROVED_SHA  head commit id of an approved pull request
#   PR_GATE_REPO     default opensvc/om3
#   PR_GATE_API      default https://api.github.com

PR=$1
REPO=${PR_GATE_REPO:-opensvc/om3}
API=${PR_GATE_API:-https://api.github.com}

[[ $PR =~ ^[1-9][0-9]*$ ]] || {
	echo "$0: invalid pull request number '$PR'" >&2
	exit 1
}

AUTH=()
[[ -n ${GH_TOKEN:-} ]] && AUTH=(-H "Authorization: Bearer ${GH_TOKEN}")

JSON=$(curl -sS -f -m 30 "${AUTH[@]}" -H "Accept: application/vnd.github+json" \
	"$API/repos/$REPO/pulls/$PR") || {
	echo "$0: unable to read pull request $PR of $REPO, build refused" >&2
	exit 1
}

read -r AUTHOR ASSOC HEADREPO SHA < <(echo "$JSON" | jq -r \
	'[.user.login, .author_association, (.head.repo.full_name // "-"), .head.sha] | @tsv')

[[ $SHA =~ ^[0-9a-f]{40}$ ]] || {
	echo "$0: no head commit for pull request $PR, build refused" >&2
	exit 1
}

echo "pull request $PR: author $AUTHOR ($ASSOC), branch in $HEADREPO, head $SHA" >&2

case $ASSOC in
OWNER|MEMBER|COLLABORATOR)
	echo "$0: trusted author" >&2
	;;
*)
	if [[ $HEADREPO == "$REPO" ]] ; then
		echo "$0: branch in $REPO" >&2
	elif [[ -n ${PR_APPROVED_SHA:-} && ${PR_APPROVED_SHA} == "$SHA" ]] ; then
		echo "$0: head commit approved by PR_APPROVED_SHA" >&2
	else
		echo "$0: pull request $PR of $AUTHOR ($ASSOC) is not built automatically:" >&2
		echo "$0: read the code, then build it with PR_APPROVED_SHA=$SHA" >&2
		[[ -n ${PR_APPROVED_SHA:-} ]] && echo "$0: PR_APPROVED_SHA ${PR_APPROVED_SHA} is not the head commit" >&2
		exit 1
	fi
	;;
esac

echo "$SHA"
exit 0
