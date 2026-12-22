#!/usr/bin/env bash
# xl1-autoupdate.sh's decisions, against stubbed docker, curl and xl1ctl.
# A release in the channel wins; otherwise a newer npm CLI is built here, but
# only once it has settled; a fetch failure or an equal version changes nothing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${HERE}/../scripts/xl1-autoupdate.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
FAILED=0
check() { if [[ "$2" == "$3" ]]; then printf '    ok   %s\n' "$1"; else printf '    FAIL %s\n         want: %s\n         got:  %s\n' "$1" "$3" "$2"; FAILED=$((FAILED+1)); fi; }
command -v jq >/dev/null || { printf '    skip autoupdate tests (jq not installed)\n'; exit 0; }

cat > "${WORK}/bin/docker" <<STUB
#!/usr/bin/env bash
cat "${WORK}/installed"
STUB
cat > "${WORK}/bin/curl" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in
    *latest.json) [[ -f "${WORK}/manifest" ]] && { cat "${WORK}/manifest"; exit 0; }; exit 22 ;;
    *registry*)   [[ -f "${WORK}/npm" ]] && { cat "${WORK}/npm"; exit 0; }; exit 22 ;;
  esac
done
exit 22
STUB
cat > "${WORK}/bin/xl1ctl" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "${WORK}/calls"; exit 0
STUB
chmod +x "${WORK}/bin/"*

iso() { date -u -d "@$(( $(date +%s) - $1 * 3600 ))" +%Y-%m-%dT%H:%M:%S.000Z; }
npm_has() { printf '{"dist-tags":{"latest":"%s"},"time":{"%s":"%s"}}' "$1" "$1" "$(iso "$2")" > "${WORK}/npm"; }
manifest() { printf '{"cli":"%s","tag":"%s"}' "$1" "$2" > "${WORK}/manifest"; }
run() { : > "${WORK}/calls"; PATH="${WORK}/bin:${PATH}" XL1_NPM_REGISTRY=https://registry.test bash "${SCRIPT}" "$@" >/dev/null 2>&1; echo $?; }
calls() { tr '\n' ';' < "${WORK}/calls"; }

echo 5.8.9 > "${WORK}/installed"
manifest 5.8.10 v2.7.0; npm_has 5.8.11 48
check "a newer release in the channel is installed (exit 0)" "$(run)" "0"
check "through xl1ctl update --release, not a local build" "$(calls)" "update --release v2.7.0;"

manifest 5.8.8 v2.6.1; npm_has 5.8.10 12
check "channel behind, npm ahead and settled: exit 0" "$(run)" "0"
check "builds that version here" "$(calls)" "update --build 5.8.10;"

npm_has 5.8.10 2
check "npm ahead but only 2h old: exit 0" "$(run)" "0"
check "waits instead of building" "$(calls)" ""

npm_has 5.8.10 12
check "--check reports and changes nothing" "$(run --check; calls)" "$(printf '0\n')"
check "XL1_CLI_AUTOBUILD=off: no local build" "$(XL1_CLI_AUTOBUILD=off run; calls)" "$(printf '0\n')"

npm_has 5.8.9 100
check "npm equal to installed: nothing" "$(run; calls)" "$(printf '0\n')"
npm_has 5.10.0 100; echo 5.9.0 > "${WORK}/installed"
check "5.10.0 is newer than 5.9.0 (version order, not string order)" "$(run; calls)" "$(printf '0\nupdate --build 5.10.0;')"

echo 5.8.9 > "${WORK}/installed"; rm -f "${WORK}/manifest" "${WORK}/npm"
check "nothing reachable: exit 0, nothing changed" "$(run; calls)" "$(printf '0\n')"
rm -f "${WORK}/manifest"; npm_has 5.8.10 12
check "manifest unreachable still falls through to npm" "$(run; calls)" "$(printf '0\nupdate --build 5.8.10;')"

: > "${WORK}/installed"
check "unknown installed version: refuses (exit 1)" "$(run; calls)" "$(printf '1\n')"
exit $(( FAILED > 0 ))
