#!/usr/bin/env bash
# Renovate postUpgradeTasks for one chart: patch-bump its Chart.yaml version:, then regenerate
# the READMEs. One script because the order matters: Renovate's own bumpVersions runs after
# postUpgradeTasks, so helm-docs would render the old chart version and helm-docs-pr.yaml
# would push a README fix on top of every Renovate PR.
#
# Usage: renovate_post_upgrade.sh charts/<name>
set -euo pipefail

chart_dir="${1:?usage: $0 charts/<name>}"
if [[ ! "$chart_dir" =~ ^charts/[a-z0-9-]+$ ]]; then
  echo "not a chart directory: $chart_dir" >&2
  exit 1
fi
chart_file="$chart_dir/Chart.yaml"

# The top-level version: only. Anchored to a line start, so the indented version: of a
# dependencies: entry never matches, and appVersion: never does.
read_version() { sed -n 's/^version:[[:space:]]*"\{0,1\}\([^"[:space:]]*\)"\{0,1\}[[:space:]]*$/\1/p' | head -n 1; }

current="$(read_version <"$chart_file")"
if [[ ! "$current" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "$chart_file: version '$current' is not MAJOR.MINOR.PATCH; bump it by hand" >&2
  exit 1
fi
major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"

# Renovate can apply a new upstream version onto an existing branch that it already bumped.
# Bump once per branch: only while the chart still has the base branch's version.
base="$(git show "origin/master:$chart_file" 2>/dev/null | read_version || true)"
if [[ -n "$base" && "$current" != "$base" ]]; then
  echo "$chart_file: already bumped ($base -> $current)"
else
  new="$major.$minor.$((patch + 1))"
  tmp="$(mktemp)"
  awk -v new="$new" '!done && /^version:/ { print "version: " new; done = 1; next } { print }' \
    "$chart_file" >"$tmp"
  # cat, not mv: keep Chart.yaml's own mode instead of mktemp's 0600.
  cat "$tmp" >"$chart_file"
  rm -f "$tmp"
  echo "$chart_file: $current -> $new"
fi

# Keep options equal to helm-docs-pr.yaml and check_helm_docs_render.sh.
helm-docs --values-file values.yaml --output-file README.md --template-files README.md.gotmpl --chart-search-root .
