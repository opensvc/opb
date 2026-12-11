# Pull request builds

The QA runs of an opensvc/om3 pull request build OpenSVC packages from the
pull request code (`CODE=pull/<number>`). Before such a build, opb checks
who wrote the pull request, and builds the code of an outside contributor
only once a member of the organization has read it and approved its build.

This document explains why, what is checked, how a member approves a
build, and what to do when a build is refused.

## Why

A pull request build runs the pull request code: `make om`, `make ox`,
and everything the Makefile calls, as root, in the build container. That
container also holds the package signing key, imported to sign the
packages, and it can write the opb `tools/` directory, which the next
builds use.

Anybody on GitHub can open a pull request on opensvc/om3, and every pull
request starts the QA runs. Before this check, any GitHub user could run
code next to the signing key just by opening a pull request.

## Who is trusted

A pull request is built automatically when either:

- its author is an **owner, member or collaborator** of opensvc/om3, as
  reported by GitHub (`author_association` `OWNER`, `MEMBER` or
  `COLLABORATOR`). Most pull requests of the team come from personal
  forks: this is fine, the author counts, not the fork.
- its branch is **in opensvc/om3** itself. Only the people who can write
  to the repository can push a branch there. This covers the dependabot
  pull requests.

Any other pull request (author `CONTRIBUTOR`, `FIRST_TIME_CONTRIBUTOR`,
`NONE`...) is built only after an approval of its head commit, see below.

## Approving the build of an outside pull request

Read the code of the pull request first: approving the build lets this
code run next to the signing key, and the packages are signed with it.

Then approve the build of the **current head commit** of the pull
request, in one of two ways. The approver must be an owner, member or
collaborator.

### A GitHub review "Approve"

In the pull request, "Files changed", "Review changes", "Approve".

GitHub records the commit the review applies to: the approval is valid
for this commit only. A review "Approve" may also count toward the merge
of the pull request, if the branch protection of `main` requires
reviews. Use a `/build` comment to approve the build without approving
the merge.

### A `/build` comment

Post a pull request comment with a line:

```
/build <head commit id>
```

for example:

```
Code read, ok to build.
/build edc3072571bad1c93be72867b2e942aed9e51b3f
```

Rules:

- the commit id is the **full 40 characters** id. A short id is refused:
  a forged commit could start with the same 7 characters.
- `/build` starts its line, the line holds only `/build` and the commit
  id (trailing spaces are fine). `please /build <id>` or
  `/build <id> now` are ignored.
- the comment may hold other lines.
- the refused build log gives the exact line to post, see below.

An outside contributor cannot edit the comment of a member (only its
author and the people who can write to the repository can). Deleting
the comment withdraws the approval.

### Then run the build again

An approval does not start a build by itself. Either:

- close the pull request and reopen it: the QA runs start again, or
- run the QA run job again in Rundeck, with `pull/<number>`.

### A new commit needs a new approval

An approval is bound to the commit it names. When the author pushes a
new commit, the head commit changes and the previous approvals no longer
apply: read the new code, approve the new head commit.

## What a refused build looks like

The build step of the QA run fails before any container starts, with:

```
pull request 1239: author poolpOrg (CONTRIBUTOR), branch in poolpOrg/om3, head edc3072571bad1c93be72867b2e942aed9e51b3f
docker/pr-gate.sh: pull request 1239 of poolpOrg (CONTRIBUTOR) is not built automatically.
docker/pr-gate.sh: once an owner, member or collaborator read the code of the head commit, approve its build with
docker/pr-gate.sh: a review "Approve", or a pull request comment: /build edc3072571bad1c93be72867b2e942aed9e51b3f
docker/pr-gate.sh: then run the build again.
./rundeck-pkg.sh: pull request build refused
```

An accepted build logs the reason, one of:

```
docker/pr-gate.sh: trusted author
docker/pr-gate.sh: branch in opensvc/om3
docker/pr-gate.sh: head commit approved by the review of: <login>
docker/pr-gate.sh: head commit build approved by the /build comment of: <login>
docker/pr-gate.sh: head commit approved by PR_APPROVED_SHA
```

## How it works

1. `docker/rundeck-pkg.sh` runs `docker/pr-gate.sh <number>` on the build
   host, before the build container, for any `CODE=pull/<number>`.
2. `pr-gate.sh` reads the pull request, its reviews and its comments with
   the GitHub API, using the `GH_TOKEN` of the build host (see "The
   GitHub token"). The token never enters the build container. It prints the head commit id when
   the build is allowed, and fails otherwise.
3. `rundeck-pkg.sh` passes this head commit id to the container as
   `OSVC_PR_HEAD_SHA`.
4. In the container, `tools/common.sh` fetches the pull request merge ref
   (`refs/pull/<number>/merge`) and checks that it merges this commit
   (`FETCH_HEAD^2`). A commit pushed after the decision is not built.
   GitHub updates the merge ref a few seconds after a push: the check
   fetches it again every 10 seconds, 6 times, before refusing. This
   check runs before the import of the signing key.

The check fails closed: when the GitHub API cannot be read (network
error, rate limit, 404...), the build is refused, with
`unable to read pull request ...`, `unable to read the reviews ...` or
`unable to read the comments ...`. Run the build again later.

Builds of a branch, a commit id or a version tag are not checked: they
build code already in opensvc/om3.

## For operators

### Approving from the build host

On the build host, an operator can approve the head commit of a pull
request with `PR_APPROVED_SHA`, without a GitHub review or comment:

```
env PR_APPROVED_SHA=<head commit id> NAME=<distro> CODE=pull/<number> \
    /home/builder/opb/docker/rundeck-build-publish.sh
```

The Rundeck build job does not expose `PR_APPROVED_SHA` yet.

### Checking a pull request by hand

`pr-gate.sh` only reads GitHub, it can be run anywhere:

```
GH_TOKEN=... docker/pr-gate.sh <number>; echo rc=$?
```

### Settings

| variable          | default                  | use                                  |
|-------------------|--------------------------|--------------------------------------|
| `GH_TOKEN`        | (required)               | GitHub token of a member of the organization, see "The GitHub token" |
| `PR_APPROVED_SHA` | (unset)                  | head commit approved by an operator  |
| `PR_GATE_REPO`    | `opensvc/om3`            | repository of the pull requests      |
| `PR_GATE_API`     | `https://api.github.com` | GitHub API url (tests)               |

### The GitHub token

`pr-gate.sh` needs `GH_TOKEN`, the token of a **member of the
organization**. On the build host, it is the token of `opensvc-user`,
set in `~builder/.bashrc`.

Most members of the organization have a private membership. GitHub
reports a member as `MEMBER` only to a token of another member, and as
`CONTRIBUTOR` to an anonymous request or to the token of an outsider.
With such a token, the pull requests of the members would be refused as
outside ones.

So:

- without `GH_TOKEN`, every pull request build is refused with
  `GH_TOKEN is not set: the private members of the organization would
  look like outside contributors`.
- with an expired or revoked token, GitHub answers 401 and every pull
  request build is refused with `unable to read pull request ...`.
- with the token of an account that is not a member, the pull requests
  of the members with a private membership are refused as outside ones.
  Check with `GH_TOKEN=... docker/pr-gate.sh <number of a pull request of
  a member>`: the log must say `(MEMBER)`.

A member can also make their membership public (organization page,
"People", "Organization visibility"): GitHub then reports them as
`MEMBER` to everybody.

### Manual builds

`docker/go.sh -p -c pull/<number>` builds without this check: it is run
by hand, by someone who chose the pull request.

## Limits

- An approved outside pull request is still built in the container that
  holds the signing key, and its packages are signed with it, like any
  other build. The approval is a code review, not a sandbox.
- Approving a build does not start it (see "Then run the build again").
