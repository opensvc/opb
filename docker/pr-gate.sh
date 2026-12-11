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
# ex dependabot). Any other pull request is built only once an owner,
# member or collaborator read the code of its current head commit and
# approved its build, with one of:
# - a github review "Approve" on this head commit,
# - a pull request comment with a line "/build <head commit id>", the
#   full 40 characters id (a short id could be matched by a forged commit),
# - PR_APPROVED_SHA=<head commit id>, for an operator on the build host.
# A new commit pushed to the pull request needs a new approval.
#
# On success, prints the head commit id: the build must check that it
# builds this commit, and not a newer one pushed after the decision.
# Fails closed: a github api error refuses the build.
#
# Documentation: docs/pull-request-builds.md
#
# usage: pr-gate.sh <pull request number>
# env:
#   GH_TOKEN         github token of a member of the organization (required)
#   PR_APPROVED_SHA  head commit id of an approved pull request
#   PR_GATE_REPO     default opensvc/om3
#   PR_GATE_API      default https://api.github.com

# an api error in a pipe must fail the pipe, not give an empty list
set -o pipefail

PR=$1
REPO=${PR_GATE_REPO:-opensvc/om3}
API=${PR_GATE_API:-https://api.github.com}

[[ $PR =~ ^[1-9][0-9]*$ ]] || {
	echo "$0: invalid pull request number '$PR'" >&2
	exit 1
}

TRUSTED='["OWNER","MEMBER","COLLABORATOR"]'

# print the items of all the pages of a github list api
function api_list() {
	local url=$1 page=1 items
	while [[ $page -le 20 ]]
	do
		items=$(curl -sS -f -m 30 "${AUTH[@]}" -H "Accept: application/vnd.github+json" \
			"$url?per_page=100&page=$page") || return 1
		[[ $(echo "$items" | jq length) -eq 0 ]] && return 0
		echo "$items" | jq -c '.[]'
		page=$((page + 1))
	done
}

# print the login of the trusted authors of a review "Approve" of the
# head commit
function approving_reviews() {
	api_list "$API/repos/$REPO/pulls/$PR/reviews" | jq -r --arg sha "$SHA" --argjson trusted "$TRUSTED" \
		'select(.state == "APPROVED" and .commit_id == $sha and (.author_association as $a | $trusted | index($a))) | .user.login'
}

# print the login of the trusted authors of a "/build <head commit>" comment
function approving_comments() {
	api_list "$API/repos/$REPO/issues/$PR/comments" | jq -r --arg sha "$SHA" --argjson trusted "$TRUSTED" \
		'select((.author_association as $a | $trusted | index($a)) and
			(.body // "" | split("\n") | map(sub("\r$"; "") | test("^/build[ \t]+" + $sha + "[ \t]*$")) | any)) | .user.login'
}

# Most members of the organization have a private membership: github
# reports them as MEMBER only to a token of a member, and as CONTRIBUTOR
# to an anonymous request. Without a token, their pull requests would be
# refused as outside ones: refuse the build with the real reason instead.
[[ -n ${GH_TOKEN:-} ]] || {
	echo "$0: GH_TOKEN is not set: the private members of the organization would look like outside contributors, build refused" >&2
	exit 1
}
AUTH=(-H "Authorization: Bearer ${GH_TOKEN}")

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
		REVIEWERS=$(approving_reviews) || {
			echo "$0: unable to read the reviews of pull request $PR, build refused" >&2
			exit 1
		}
		COMMENTERS=$(approving_comments) || {
			echo "$0: unable to read the comments of pull request $PR, build refused" >&2
			exit 1
		}
		if [[ -n $REVIEWERS ]] ; then
			echo "$0: head commit approved by the review of:" $REVIEWERS >&2
		elif [[ -n $COMMENTERS ]] ; then
			echo "$0: head commit build approved by the /build comment of:" $COMMENTERS >&2
		else
			echo "$0: pull request $PR of $AUTHOR ($ASSOC) is not built automatically." >&2
			echo "$0: once an owner, member or collaborator read the code of the head commit, approve its build with" >&2
			echo "$0: a review \"Approve\", or a pull request comment: /build $SHA" >&2
			echo "$0: then run the build again." >&2
			[[ -n ${PR_APPROVED_SHA:-} ]] && echo "$0: PR_APPROVED_SHA ${PR_APPROVED_SHA} is not the head commit" >&2
			exit 1
		fi
	fi
	;;
esac

echo "$SHA"
exit 0
