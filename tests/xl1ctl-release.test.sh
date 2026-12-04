#!/usr/bin/env bash
# `xl1ctl update --release`: where it downloads from. Releases come from the
# repository's canonical name (OxyonLLC/xl1-oxyonode); XL1_RELEASE_REPO overrides
# it. curl is stubbed: it records each URL and fails, so xl1ctl stops at
# "could not download" before it loads an image or restarts anything.
# Needs root (xl1ctl's need_root), as in CI and the Build-on-Dev container.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CTL="${HERE}/../scripts/xl1ctl"
WORK="$(mktemp -d)"; trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin"
FAILED=0
check() { if [[ "$2" == "$3" ]]; then printf '    ok   %s\n' "$1"; else printf '    FAIL %s\n         want: %s\n         got:  %s\n' "$1" "$3" "$2"; FAILED=$((FAILED+1)); fi; }
if [[ ${EUID} -ne 0 ]]; then printf '    skip xl1ctl release-source tests (need root)\n'; exit 0; fi

cat > "${WORK}/bin/curl" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in http*) echo "\$a" >> "${WORK}/urls" ;; esac; done
exit 22
STUB
chmod +x "${WORK}/bin/curl"
run() { : > "${WORK}/urls"; env PATH="${WORK}/bin:${PATH}" "$@" bash "${CTL}" update --release "${TAG}" >/dev/null 2>&1; echo $?; }

TAG=v2.6.0
check "a failed download stops xl1ctl (non-zero exit)" "$( [[ $(run) -ne 0 ]] && echo yes )" "yes"
check "by default it fetches from the canonical repository" "$(head -1 "${WORK}/urls")" \
  "https://github.com/OxyonLLC/xl1-oxyonode/releases/download/v2.6.0/xl1-local-arm64.tar.gz"
TAG=latest
run >/dev/null
check "'latest' uses the latest-release path" "$(head -1 "${WORK}/urls")" \
  "https://github.com/OxyonLLC/xl1-oxyonode/releases/latest/download/xl1-local-arm64.tar.gz"
TAG=v2.6.0
run XL1_RELEASE_REPO=LewSales/xl1-block-producer-pi >/dev/null
check "XL1_RELEASE_REPO still overrides (the old name keeps working through GitHub's redirect)" "$(head -1 "${WORK}/urls")" \
  "https://github.com/LewSales/xl1-block-producer-pi/releases/download/v2.6.0/xl1-local-arm64.tar.gz"
check "nothing else was fetched after the failure" "$(wc -l < "${WORK}/urls" | tr -d ' ')" "1"

exit $(( FAILED > 0 ))
