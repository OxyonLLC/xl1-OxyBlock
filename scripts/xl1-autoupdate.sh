#!/usr/bin/env bash
# xl1-autoupdate — keep the producer on the newest xl1-cli.
#
#   xl1-autoupdate.sh            check, and update if something newer exists
#   xl1-autoupdate.sh --check    report only, change nothing
#
# Two sources, in this order:
#   1. the published OxyBlock release (manifest below): a tested bundle, preferred;
#   2. otherwise, if npm has a newer xl1-cli than this Pi runs and it has been out
#      for XL1_CLI_SETTLE_HOURS, build it here (xl1ctl update --build). Releases
#      lag the CLI by days; a producer a version behind loses its blocks.
#      XL1_CLI_AUTOBUILD=off turns this second path off.
#
# Deliberately thin. Everything hard is already written:
#
#   xl1ctl update --release   downloads the release, verifies SHA256SUMS before
#                             touching a running image, tags the outgoing one for
#                             rollback, and refuses to restart if a load failed
#   xl1ctl rollback           goes back to the tagged previous image
#
# This adds only the two things that were missing: something that runs on a
# timer, and a reason not to run. Without the second, a timer re-downloads the
# same release forever.
#
# The manifest is the same shape the WinLEW APK already updates from -- a small
# JSON on winlew.co naming the current version and where to get it. One pattern
# for both, rather than a second one invented here.

set -uo pipefail

MANIFEST="${XL1_UPDATE_MANIFEST:-https://winlew.co/xl1/latest.json}"
NPM_REGISTRY="${XL1_NPM_REGISTRY:-https://registry.npmjs.org}"
AUTOBUILD="${XL1_CLI_AUTOBUILD:-on}"
# A brand-new CLI is sometimes replaced within hours (5.8.7 and 5.8.8 shipped the
# same day). Waiting a few hours means most nodes skip the one that was pulled.
SETTLE_HOURS="${XL1_CLI_SETTLE_HOURS:-6}"
CHECK_ONLY=0
[[ "${1:-}" == "--check" ]] && CHECK_ONLY=1

log() { printf '%s xl1-autoupdate: %s\n' "$(date -Is)" "$*"; }

command -v jq >/dev/null 2>&1 || { log "jq is required"; exit 1; }

# Installed xl1-cli, read the same way xl1ctl reads it.
installed="$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' xl1:local 2>/dev/null)"
[[ -z "${installed}" || "${installed}" == "<no value>" ]] && \
  installed="$(docker run --rm --entrypoint xl1 xl1:local --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
if [[ -z "${installed}" ]]; then
  log "cannot determine the installed xl1-cli version — refusing to update blind"
  exit 1
fi

doc="$(curl -fsS --max-time 20 --retry 2 "${MANIFEST}" 2>/dev/null)" || {
  # A manifest that cannot be fetched is not a reason to do anything. Silence
  # here means "unknown", never "up to date".
  log "could not fetch ${MANIFEST}"
  doc=""
}

# True when $2 is a newer version than $1. sort -V so 5.10.0 beats
# 5.9.0, which a string compare gets backwards.
newer() { [[ "$2" != "$1" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" == "$2" ]]; }

release_update() {
  local tag="$1"
  # Hand off to the tested path rather than reimplementing download and verify.
  log "running: xl1ctl update --release ${tag}"
  if xl1ctl update --release "${tag}"; then
    now="$(docker run --rm --entrypoint xl1 xl1:local --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    log "updated, now running ${now:-unknown}"
  else
    # xl1ctl refuses to restart anything when a load fails, so the node is still
    # on the old image here. Say so plainly: a failed update that reads as an
    # outage sends someone hunting the wrong problem.
    log "update FAILED — still running ${installed}; roll back with: xl1ctl rollback"
    exit 1
  fi
  return 0
}

want=""; tag=""; notes=""
if [[ -n "${doc}" ]]; then
  want="$(printf '%s' "${doc}" | jq -r '.cli // empty')"
  tag="$(printf '%s' "${doc}" | jq -r '.tag // empty')"
  notes="$(printf '%s' "${doc}" | jq -r '.notes // ""')"
  [[ -z "${want}" || -z "${tag}" ]] && { log "manifest has no cli/tag — ignoring it rather than guessing"; want=""; }
fi

if [[ -n "${want}" ]] && newer "${installed}" "${want}"; then
  log "xl1-cli ${installed} -> ${want} available as release ${tag}${notes:+ (${notes})}"
  if (( CHECK_ONLY )); then log "--check given, stopping here"; exit 0; fi
  release_update "${tag}"
  exit $?
fi
[[ -n "${want}" ]] && log "release channel: ${want} (this Pi: ${installed})"

# The channel has nothing newer. Is npm ahead of it?
if [[ "${AUTOBUILD}" != "on" ]]; then
  log "xl1-cli ${installed}; local builds are off (XL1_CLI_AUTOBUILD=${AUTOBUILD})"
  exit 0
fi
meta="$(curl -fsS --max-time 20 --retry 2 "${NPM_REGISTRY}/@xyo-network/xl1-cli" 2>/dev/null)" || {
  log "could not reach ${NPM_REGISTRY} — leaving ${installed} alone"
  exit 0
}
latest="$(printf '%s' "${meta}" | jq -r '."dist-tags".latest // empty')"
published="$(printf '%s' "${meta}" | jq -r --arg v "${latest}" '.time[$v] // empty')"
if [[ -z "${latest}" ]] || ! newer "${installed}" "${latest}"; then
  log "xl1-cli ${installed} is current (npm latest ${latest:-unknown}) — nothing to do"
  exit 0
fi
age_h=""
if [[ -n "${published}" ]]; then
  pub_s="$(date -d "${published}" +%s 2>/dev/null)" && age_h=$(( ( $(date +%s) - pub_s ) / 3600 ))
fi
if [[ -z "${age_h}" ]]; then
  log "npm has ${latest} but no publish time — not building an unknown release"
  exit 0
fi
if (( age_h < SETTLE_HOURS )); then
  log "npm has ${latest} (published ${age_h}h ago); waiting until it is ${SETTLE_HOURS}h old"
  exit 0
fi
log "xl1-cli ${installed} -> ${latest} on npm (${age_h}h old); no release carries it yet — building it here"
if (( CHECK_ONLY )); then log "--check given, stopping here"; exit 0; fi
if xl1ctl update --build "${latest}"; then
  now="$(docker run --rm --entrypoint xl1 xl1:local --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
  log "built and running ${now:-unknown}"
  exit 0
fi
log "local build FAILED — still running ${installed}; roll back with: xl1ctl rollback"
exit 1
