#!/usr/bin/env bash
# xl1-publish.sh working-copy recovery, against a throwaway local repository (no network):
#   1. a normal run publishes this node's file;
#   2. a run that finds files but no usable .git (an interrupted rebuild) rebuilds in place
#      and publishes, where a clone into a non-empty directory used to fail every run;
#   3. only the newest .git.broken-* copy is kept;
#   5. a .git that is present but CORRUPTED (empty HEAD, zero-byte objects: the 2026-12-01 WinLEW PC failure) is
#      rebuilt and publishes again, and a file someone left in the working directory survives;
#   5b. empty object files with HEAD still resolving (the 2026-12-15 WinLEW PC failure: every fetch said
#      "object file ... is empty" for ~13 h) are rebuilt and publish again;
#   6. a temporary failure (remote unreachable) is NOT treated as corruption: nothing set aside, the next run publishes;
#   7. a missing working copy is cloned fresh;
#   8. a run that finds another run holding the lock exits cleanly without touching anything.
#   ./tests/publish.test.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${HERE}/../scripts/xl1-publish.sh"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
FAILED=0
ok()  { printf '  ok  %s\n' "$*"; }
bad() { printf '  BAD %s\n' "$*"; FAILED=$((FAILED+1)); }

git init --quiet --bare -b main "${T}/remote.git"
git clone --quiet "${T}/remote.git" "${T}/seed" 2>/dev/null
( cd "${T}/seed" && git config user.name t && git config user.email t@t && echo seed > README && git add README && git commit --quiet -m seed && git push --quiet origin HEAD:main )

run() {
  printf '{"schema":"test","n":%s}' "$1" > "${T}/public.json"
  XL1_PUBLISH_ENV=/nonexistent XL1_PUBLISH_URL="file://${T}/public.json" XL1_PUBLISH_REPO="${T}/remote.git" \
  XL1_PUBLISH_BRANCH=main XL1_PUBLISH_PATH=xl1/test XL1_PUBLISH_WORKDIR="${T}/work" XL1_PUBLISH_PAGE='' \
  XL1_PUBLISH_LOCK="${T}/lock" bash "${SCRIPT}" >"${T}/out.$1" 2>&1
}
published() { git --git-dir="${T}/remote.git" show main:xl1/test/status.json 2>/dev/null | grep -q "\"n\":$1"; }

run 1; published 1 && ok "a normal run publishes" || { bad "a normal run did not publish"; cat "${T}/out.1"; }

# An interrupted rebuild: the files are there, .git is gone.
rm -rf "${T}/work/.git"
run 2; published 2 && ok "files without .git: rebuilt in place and published" || { bad "files without .git: not recovered"; cat "${T}/out.2"; }

# A half-built .git (initialised, no commit) is no better than none.
rm -rf "${T}/work/.git"; git init --quiet -b main "${T}/work"
run 3; published 3 && ok "an empty .git: rebuilt and published" || { bad "an empty .git: not recovered"; cat "${T}/out.3"; }

# Old broken copies: only the newest is kept.
for s in 20261001T000000Z 20261002T000000Z 20261003T000000Z; do mkdir -p "${T}/work/.git.broken-${s}"; done
run 4
left="$(cd "${T}/work" && ls -1d .git.broken-* 2>/dev/null | tr '\n' ' ')"
# (run 3 set its empty .git aside with today's stamp, so that newest one is the one kept)
[[ "$(cd "${T}/work" && ls -1d .git.broken-* | wc -l)" -eq 1 && "${left}" != *"2026100"* ]] \
  && ok "older broken copies pruned (kept ${left% })" || bad "broken copies not pruned: ${left}"
published 4 && ok "and it still publishes" || bad "run 4 did not publish"

# 5. The 2026-12-01 failure: .git present but corrupted ("could not parse HEAD", empty objects).
echo "owner notes" > "${T}/work/notes-not-ours.txt"
: > "${T}/work/.git/HEAD"
find "${T}/work/.git/objects" -type f -name '[0-9a-f]*' 2>/dev/null | head -5 | while read -r f; do chmod u+w "$f"; : > "$f"; done
run 5; published 5 && ok "a corrupted .git (empty HEAD, empty objects): rebuilt and published" || { bad "a corrupted .git was not recovered"; cat "${T}/out.5"; }
[[ -f "${T}/work/notes-not-ours.txt" ]] && ok "an unrelated file in the working directory survived the rebuild" || bad "the rebuild removed an unrelated file"
[[ "$(cd "${T}/work" && ls -1d .git.broken-* 2>/dev/null | wc -l)" -ge 1 ]] && ok "the corrupted .git was kept aside for diagnosis" || bad "the corrupted .git was not kept"

# 5b. The 2026-12-15 failure: HEAD resolves, but loose objects are zero bytes (unclean shutdown).
run 50
find "${T}/work/.git/objects" -type f -path '*/objects/[0-9a-f][0-9a-f]/*' 2>/dev/null | while read -r f; do chmod u+w "$f"; : > "$f"; done
if git -C "${T}/work" rev-parse --verify --quiet HEAD >/dev/null && [[ -n "$(find "${T}/work/.git/objects" -type f -empty -print -quit)" ]]; then
  run 51; published 51 && ok "empty objects with a resolving HEAD: rebuilt and published" || { bad "empty objects with a resolving HEAD were not recovered"; cat "${T}/out.51"; }
  grep -q "empty object files" "${T}/out.51" && ok "and the reason was logged" || bad "the rebuild reason was not logged"
else
  bad "test setup: could not produce empty objects with a resolving HEAD"
fi

# 6. A temporary failure is not corruption: an unreachable remote must not set the working copy aside.
before="$(cd "${T}/work" && ls -1d .git.broken-* 2>/dev/null | tr '\n' ' ')"
# (the working copy pushes to its own origin, so make the remote itself unreachable, as a real outage would)
mv "${T}/remote.git" "${T}/remote.git.offline"
run 6
mv "${T}/remote.git.offline" "${T}/remote.git"
after="$(cd "${T}/work" && ls -1d .git.broken-* 2>/dev/null | tr '\n' ' ')"
published 6 && bad "run 6 published although the remote was unreachable" || ok "an unreachable remote: nothing published (as expected)"
if [[ "${before}" == "${after}" ]] && git -C "${T}/work" rev-parse --verify --quiet HEAD >/dev/null; then
  ok "an unreachable remote did not trigger a rebuild (working copy intact)"
else bad "an unreachable remote was treated as corruption"; cat "${T}/out.6"; fi
run 7; published 7 && ok "the next run with the remote back publishes" || { bad "no recovery after the temporary failure"; cat "${T}/out.7"; }

# 7. No working copy at all: clone fresh.
rm -rf "${T}/work"
run 8; published 8 && ok "a missing working copy: cloned and published" || { bad "a missing working copy was not cloned"; cat "${T}/out.8"; }

# 8. Overlap: another run holds the lock, so this one skips without changing anything.
if command -v flock >/dev/null; then
  ( exec 9>"${T}/lock"; flock 9; sleep 5 ) & holder=$!; sleep 1
  head_before="$(git -C "${T}/work" rev-parse HEAD)"
  run 9; rc9=$?
  if [[ ${rc9} -eq 0 ]] && ! published 9 && [[ "$(git -C "${T}/work" rev-parse HEAD)" == "${head_before}" ]]; then
    ok "a run blocked by the lock exits cleanly and changes nothing"
  else bad "a locked run did not skip cleanly (rc ${rc9})"; cat "${T}/out.9"; fi
  wait "${holder}"
else
  ok "flock not available on this host: overlap test skipped (the script then runs without a lock)"
fi

exit "${FAILED}"
