#!/usr/bin/env bash
# Reads CHANGELOG.md: the version of the launcher is the first version heading
# of that file, and the notes of a GitHub release are the text of its section.
#
#   tools/changelog.sh version          the current launcher version
#   tools/changelog.sh notes [VERSION]  the text of one version (default: current)
#   tools/changelog.sh check            fails when the file is not well formed
#
# Used by the GitHub workflow and by tools/build.sh.
set -euo pipefail

FILE="${CHANGELOG_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/CHANGELOG.md}"
HEADING='^## \[?([0-9]+\.[0-9]+\.[0-9]+)\]?( - ([0-9]{4}-[0-9]{2}-[0-9]{2}))?[[:space:]]*$'

die() {
  echo "changelog: $*" >&2
  exit 1
}

[[ -f "${FILE}" ]] || die "${FILE} not found"

current() {
  local first
  first="$(sed -E -n "/${HEADING}/{s//\\1/p;q}" "${FILE}")"
  [[ -n "${first}" ]] || die "no version heading such as '## [1.0.0] - 2026-01-31' in ${FILE}"
  printf '%s\n' "${first}"
}

notes() {
  local version="$1"
  awk -v wanted="${version}" '
    /^## / {
      inside = 0
      heading = $2
      gsub(/[\[\]]/, "", heading)
      if (heading == wanted) { inside = 1; next }
    }
    inside { print }
  ' "${FILE}" | sed -e '/./,$!d' | tac | sed -e '/./,$!d' | tac
}

check() {
  local line number=0 previous="" version sorted
  while IFS= read -r line; do
    number=$((number + 1))
    [[ "${line}" == "## "* ]] || continue
    [[ "${line}" =~ ^##\ \[Unreleased\][[:space:]]*$ ]] && continue
    if [[ ! "${line}" =~ ${HEADING} ]]; then
      die "line ${number}: '${line}' is not a version heading such as '## [1.0.1] - 2026-01-31'"
    fi
    [[ -n "${BASH_REMATCH[3]}" ]] || die "line ${number}: version ${BASH_REMATCH[1]} has no date (YYYY-MM-DD)"
    version="${BASH_REMATCH[1]}"
    if [[ -n "${previous}" ]]; then
      sorted="$(printf '%s\n%s\n' "${previous}" "${version}" | sort -V | tail -n 1)"
      if [[ "${version}" == "${previous}" || "${sorted}" != "${previous}" ]]; then
        die "line ${number}: version ${version} is below ${previous} in the file but is not older: the newest version goes first"
      fi
    fi
    previous="${version}"
  done <"${FILE}"
  version="$(current)"
  grep -q '^[[:space:]]*- ' <<<"$(notes "${version}")" ||
    die "version ${version} lists no change: add at least one line starting with '- '"
}

case "${1:-}" in
  version) current ;;
  notes)
    wanted="${2:-$(current)}"
    text="$(notes "${wanted#v}")"
    [[ -n "${text}" ]] || die "no text for version ${wanted#v}"
    printf '%s\n' "${text}"
    ;;
  check) check ;;
  *)
    echo "usage: tools/changelog.sh version | notes [VERSION] | check" >&2
    exit 2
    ;;
esac
