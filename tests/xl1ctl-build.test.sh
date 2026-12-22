#!/usr/bin/env bash
# `xl1ctl update --build`: the guards that keep a failed or unsafe build from
# touching the running producer. docker is stubbed: it records every call and
# reports the installed version; systemctl is stubbed so nothing restarts.
# Needs root (xl1ctl's need_root), like xl1ctl-release.test.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CTL="${HERE}/../scripts/xl1ctl"
WORK="$(mktemp -d)"; trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
FAILED=0
check() { if [[ "$2" == "$3" ]]; then printf '    ok   %s\n' "$1"; else printf '    FAIL %s\n         want: %s\n         got:  %s\n' "$1" "$3" "$2"; FAILED=$((FAILED+1)); fi; }
if [[ ${EUID} -ne 0 ]]; then printf '    skip xl1ctl build tests (need root)\n'; exit 0; fi

cat > "${WORK}/bin/docker" <<STUB
#!/usr/bin/env bash
echo "docker \$*" >> "${WORK}/calls"
case "\$1 \$2" in
  "image inspect") [[ "\$*" == *"{{index"* ]] && { cat "${WORK}/installed"; exit 0; }; exit 0 ;;
  "build "*|"build -q") [[ -f "${WORK}/build-fails" ]] && exit 1; exit 0 ;;
esac
[[ "\$1" == build ]] && { [[ -f "${WORK}/build-fails" ]] && exit 1; exit 0; }
[[ "\$1" == run ]] && { cat "${WORK}/built"; exit 0; }
exit 0
STUB
printf '#!/usr/bin/env bash\necho "systemctl $*" >> "%s/calls"; exit 0\n' "${WORK}" > "${WORK}/bin/systemctl"
chmod +x "${WORK}/bin/"*
run() { : > "${WORK}/calls"; PATH="${WORK}/bin:${PATH}" XL1_BUILD_MIN_AVAILABLE_MB=0 bash "${CTL}" update --build "$@" >/dev/null 2>&1; echo $?; }
restarts() { grep -c 'systemctl restart xl1-producer' "${WORK}/calls"; }

echo 5.8.10 > "${WORK}/installed"; echo 5.8.10 > "${WORK}/built"
check "a version that is not x.y.z is refused" "$( [[ $(run 'latest; rm') -ne 0 ]] && echo yes )" "yes"
check "already on that version: exit 0" "$(run 5.8.10)" "0"
check "and nothing is built" "$(grep -c 'docker build' "${WORK}/calls")" "0"

echo 5.8.9 > "${WORK}/installed"; touch "${WORK}/build-fails"
check "a failed build exits non-zero" "$( [[ $(run 5.8.10) -ne 0 ]] && echo yes )" "yes"
check "and restarts nothing" "$(restarts)" "0"
rm -f "${WORK}/build-fails"; echo 5.8.8 > "${WORK}/built"
check "an image reporting the wrong version exits non-zero" "$( [[ $(run 5.8.10) -ne 0 ]] && echo yes )" "yes"
check "and restarts nothing" "$(restarts)" "0"
check "builds on the release base, not on xl1:local" "$(grep -c 'BASE=xl1:release-base' "${WORK}/calls")" "1"
: > "${WORK}/calls"
check "too little free memory: refuses before building" "$(PATH="${WORK}/bin:${PATH}" XL1_BUILD_MIN_AVAILABLE_MB=999999 bash "${CTL}" update --build 5.8.10 >/dev/null 2>&1; echo $?; grep -c 'docker build' "${WORK}/calls")" "$(printf '1\n0')"
exit $(( FAILED > 0 ))
