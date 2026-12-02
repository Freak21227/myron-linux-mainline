#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Upload a directory made by make-release.sh as a GitHub release (DRAFT).
#
#   publish-release.sh <release-dir> <owner/repo> <tag> [--target <branch|commit>]
#
# Needs the GitHub CLI, logged in (gh auth login). The tag is created on
# GitHub from --target (default: the repository's default branch) when it
# does not exist yet, so push that branch/commit first. The release stays a
# draft: check it on GitHub and press "Publish release" there.
set -euo pipefail
DIR=${1:?usage: $0 <release-dir> <owner/repo> <tag> [--target ref]}
REPO=${2:?owner/repo}
TAG=${3:?tag}
shift 3
TARGET=()
[ "${1:-}" = --target ] && TARGET=(--target "${2:?--target needs a ref}")
command -v gh >/dev/null || { echo "install the GitHub CLI: https://cli.github.com" >&2; exit 1; }
gh auth status >/dev/null || { echo "log in first: gh auth login" >&2; exit 1; }
cd "$DIR"
sha256sum -c --quiet SHA256SUMS
REL=$(sed -n 's/^# myron-linux \([^ ]*\).*/\1/p' NOTES.md | head -1)
files=()
for f in *; do [ "$f" = NOTES.md ] || files+=("$f"); done
gh release create "$TAG" --repo "$REPO" --draft --title "myron-linux ${REL:-$TAG}" \
	--notes-file NOTES.md "${TARGET[@]}" "${files[@]}"
echo "Draft created. Review and publish it on https://github.com/$REPO/releases"
