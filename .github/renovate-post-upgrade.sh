#!/usr/bin/env bash
set -euo pipefail

# Renovate post-upgrade task (executionMode: branch, see .renovaterc.json).
#
# For every chart touched by the branch's upgrades, bumps the chart's patch version and
# replaces its artifacthub.io/changes annotation with one entry per updated dependency.
#
# Runs directly inside the Renovate container, so it must only depend on bash, coreutils,
# sed and awk. Renovate writes the branch's upgrades to the file named by
# RENOVATE_POST_UPGRADE_COMMAND_DATA_FILE (see dataFileTemplate in .renovaterc.json),
# one per line:
#
#   <packageFile>|<depName>|<updateType>|<newVersion>|<newDigest>
#
# For local testing, the data file can instead be passed as the first argument.

data_file="${RENOVATE_POST_UPGRADE_COMMAND_DATA_FILE:-${1:-}}"
if [[ -z "${data_file}" || ! -f "${data_file}" ]]; then
  echo "Missing upgrades data file: set RENOVATE_POST_UPGRADE_COMMAND_DATA_FILE or pass it as the first argument" >&2
  exit 1
fi

# chart directory -> newline-separated changelog descriptions, in order of first appearance
declare -A chart_changes=()
declare -a charts=()

while IFS='|' read -r package_file dep_name update_type new_version new_digest; do
  [[ -z "${package_file}" ]] && continue

  if [[ ! "${package_file}" =~ ^(charts/[^/]+)/ ]] || [[ ! -f "${BASH_REMATCH[1]}/Chart.yaml" ]]; then
    echo "Skipping ${dep_name:-${update_type}} in ${package_file}: not part of a chart"
    continue
  fi
  chart="${BASH_REMATCH[1]}"

  case "${update_type}" in
    lockFileMaintenance)
      description="Refreshed chart dependency lock file"
      ;;
    digest | pinDigest)
      description="Updated ${dep_name} digest to ${new_digest}"
      ;;
    *)
      description="Updated ${dep_name} to ${new_version:-${new_digest}}"
      ;;
  esac

  if [[ -z "${chart_changes[${chart}]+set}" ]]; then
    charts+=("${chart}")
    chart_changes["${chart}"]=""
  fi

  # the same dependency is often updated in several files of a chart (e.g. values.yaml and
  # the appVersion in Chart.yaml), but should only be listed once in the changelog.
  if ! grep -qxF -- "${description}" <<<"${chart_changes[${chart}]}"; then
    chart_changes["${chart}"]+="${description}"$'\n'
  fi
done <"${data_file}"

if [[ ${#charts[@]} -eq 0 ]]; then
  echo "No charts affected by this update"
  exit 0
fi

for chart in "${charts[@]}"; do
  chart_yaml="${chart}/Chart.yaml"

  version=$(awk '/^version:/ { gsub(/["'\'']/, "", $2); print $2; exit }' "${chart_yaml}")
  if [[ ! "${version}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "${chart}: cannot bump version '${version}', expected MAJOR.MINOR.PATCH" >&2
    exit 1
  fi
  next_version="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((BASH_REMATCH[3] + 1))"

  changes_block="    # When using the list of objects option the valid supported kinds are"$'\n'
  changes_block+="    # added, changed, deprecated, removed, fixed and security."$'\n'
  while IFS= read -r description; do
    [[ -z "${description}" ]] && continue
    echo "${chart}: changelog: ${description}"
    description="${description//\\/\\\\}"
    description="${description//\"/\\\"}"
    changes_block+="    - kind: changed"$'\n'
    changes_block+="      description: \"${description}\""$'\n'
  done <<<"${chart_changes[${chart}]}"

  # Replace the block scalar below `  artifacthub.io/changes: |-` (all following lines that are
  # blank or indented by at least 4 spaces) with the new entries.
  updated=$(mktemp)
  if ! CHANGES_BLOCK="${changes_block}" awk '
    skipping && (/^[[:space:]]*$/ || /^    /) { next }
    { skipping = 0 }
    /^  artifacthub\.io\/changes: *\|/ {
      print
      printf "%s", ENVIRON["CHANGES_BLOCK"]
      skipping = 1
      replaced = 1
      next
    }
    { print }
    END { if (!replaced) exit 1 }
  ' "${chart_yaml}" >"${updated}"; then
    rm -f "${updated}"
    echo "${chart}: no '  artifacthub.io/changes: |-' annotation found in ${chart_yaml}" >&2
    exit 1
  fi
  cat "${updated}" >"${chart_yaml}"
  rm -f "${updated}"

  echo "${chart}: bumping version ${version} -> ${next_version}"
  sed -i "s/^version:.*/version: ${next_version}/" "${chart_yaml}"
done
