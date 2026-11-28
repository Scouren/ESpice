#!/usr/bin/env bash
# The goldens of binding and planning: prepdump (tools/prepdump.zig) over a
# set of decks, one process per deck, so a deck that crashes the front end
# costs its own row and no other.
#   tools/golden.sh decks [DIR [EXT]]  every *.EXT (sp) under DIR, in byte order
#   tools/golden.sh run [--jobs N] [--zig ZIG] [--lang] PREPDUMP DECKS BOUND PLAN REPORT ROWS
#                                      DECKS: a directory, or a file of deck paths;
#                                      the other four: the .tsv files to write;
#                                      --lang: decks in the ESPice language (prepdump --lang)
#   tools/golden.sh diff OLD.tsv NEW.tsv
#                                      one reader before and after a change:
#                                      IDENTICAL, or the decks that differ and exit 1
#   tools/golden.sh pairs LEGACY.tsv LANG.tsv
#                                      two input texts for one circuit, by the semantic hash
#   tools/golden.sh --self-test
# A row is path<TAB>full sha256<TAB>semantic sha256<TAB>status<TAB>markers.
# status: ok, the front end's error.Name, or CRASH:<exit status> (124 is the
# timeout) with `-` for the hashes. markers: the constructs of the deck's
# text that leave the language (vec, pat, poly, rcl), or `-`. Rows are in
# byte order of the path at every --jobs. Run it from the build root;
# GOLDEN_TIMEOUT is the seconds one deck may take (900).
#
# pairs matches a deck of LEGACY.tsv with the deck of LANG.tsv that has the
# same last directory and the same file name less its extension
# (ac/foo.sp, ac/foo.esp). A pair must agree in status and semantic hash,
# unless the legacy deck carries a marker: its translation is another
# structure, and the deck's own numeric expectation is its oracle. Every
# exempt deck is printed on every run (`EXEMPT path markers`), then
# IDENTICAL, or `DIFFER path` and `UNPAIRED path` lines and exit 1.
set -uo pipefail
usage() { sed -n '2,29s/^# \{0,1\}//p' "$0" >&2; exit 2; }

decks() { find "${1:-tests/conformance/tests/netlist}" -name "*.${2:-sp}" | LC_ALL=C sort; }

# One deck: prepdump's row, or a CRASH row when it wrote none.
one() {
  local row rc
  row=$(timeout "$limit" "$exe" ${zig:+--zig "$zig"} ${lang:+--lang} "$1")
  rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$row" ]; then
    printf '%s\n' "$row"
  else
    printf '%s\tCRASH:%s\t?\t-\t-\t-\t-\t-\t-\t-\t-\n' "$1" "$rc"
  fi
}

run() {
  local jobs=1
  zig=
  lang=
  while [ $# -gt 0 ]; do
    case $1 in
      --jobs) jobs=$2; shift 2 ;;
      --zig) zig=$2; shift 2 ;;
      --lang) lang=1; shift ;;
      *) break ;;
    esac
  done
  [ $# -eq 6 ] || usage
  exe=$1
  limit=${GOLDEN_TIMEOUT:-900}
  export exe zig limit lang
  export -f one
  work=$(mktemp -d) # Not local: the trap reads it after `run` returns.
  trap 'rm -rf "$work"' EXIT
  if [ -d "$2" ]; then decks "$2" >"$work/decks"; else LC_ALL=C sort "$2" >"$work/decks"; fi
  xargs -P "$jobs" -I{} bash -c 'one "$1"' _ {} <"$work/decks" | LC_ALL=C sort >"$work/rows"
  # Name lists, never counts: every deck has its row, and a capture with
  # zero names means the capture broke.
  if [ ! -s "$work/decks" ] || ! cut -f1 "$work/rows" | cmp -s - "$work/decks"; then
    echo "golden: the rows do not name the decks of $2" >&2
    exit 1
  fi
  # prepdump's row: path, status, markers, then full and semantic per dump.
  awk -F'\t' -v OFS='\t' '{ print $1, $4, $5, $2, $3 }' "$work/rows" >"$3"
  awk -F'\t' -v OFS='\t' '{ print $1, $6, $7, $2, $3 }' "$work/rows" >"$4"
  awk -F'\t' -v OFS='\t' '{ print $1, $8, $9, $2, $3 }' "$work/rows" >"$5"
  awk -F'\t' -v OFS='\t' '{ print $1, $10, $11, $2, $3 }' "$work/rows" >"$6"
  echo "golden: $(wc -l <"$work/decks") decks, $(cut -f2 "$work/rows" | grep -c '^error\.') error, $(cut -f2 "$work/rows" | grep -c '^CRASH:') crash, $(cut -f3 "$work/rows" | grep -vc '^[-?]$') marked" >&2
}

# The decks whose rows differ, a deck on one side only among them.
differ() {
  [ $# -eq 2 ] || usage
  if cmp -s "$1" "$2"; then
    echo IDENTICAL
    return 0
  fi
  awk -F'\t' 'NR == FNR { old[$1] = $0; next }
    { seen[$1] = 1; if (old[$1] != $0) print $1 }
    END { for (d in old) if (!(d in seen)) print d }' "$1" "$2" | LC_ALL=C sort
  return 1
}

# A legacy deck against its translation: see the header.
pairs() {
  [ $# -eq 2 ] || usage
  [ -s "$1" ] && [ -s "$2" ] || { echo "golden: pairs needs two non-empty files" >&2; exit 1; }
  awk -F'\t' '
    function key(path,   n, parts, stem) {
      n = split(path, parts, "/"); stem = parts[n]; sub(/\.[^.]*$/, "", stem)
      return (n > 1 ? parts[n - 1] : ".") "/" stem
    }
    NR == FNR { k = key($1); path[k] = $1; sem[k] = $3; status[k] = $4; marks[k] = $5; next }
    { k = key($1); seen[k] = 1
      if (!(k in path)) { print "UNPAIRED " $1; bad = 1 }
      else if (marks[k] != "-") print "EXEMPT " path[k] " " marks[k]
      else if (sem[k] != $3 || status[k] != $4) { print "DIFFER " path[k]; bad = 1 } }
    END { for (k in path) if (!(k in seen)) { print "UNPAIRED " path[k]; bad = 1 }
      exit bad }' "$1" "$2" >"${TMPDIR:-/tmp}/golden-pairs.$$"
  local rc=$?
  LC_ALL=C sort "${TMPDIR:-/tmp}/golden-pairs.$$"
  rm -f "${TMPDIR:-/tmp}/golden-pairs.$$"
  [ "$rc" -eq 0 ] && echo IDENTICAL
  return "$rc"
}

# A stub prepdump (a crash for a deck named crash*) through 1 and 3 jobs,
# and with --lang, which reaches it;
# `diff` on equal files, a changed row and a missing deck; `pairs` on an
# equal pair, an exempt one, a differing one and an unpaired deck.
self_test() {
  local t want out
  t=$(mktemp -d)
  mkdir "$t/c"
  for d in a b crash; do printf 't\n' >"$t/c/$d.sp"; done
  printf '%s\n' '#!/usr/bin/env bash' 'd=${*: -1}' 'case $d in */crash.sp) exit 134 ;; esac' 'case " $* " in *" --lang "*) GOLDEN_STUB=L ;; esac' \
    'printf "%s\tok\t-\tbf%s\tbs%s\tpf\tps\trf\trs\twf\tws\n" "$d" "$GOLDEN_STUB" "$GOLDEN_STUB"' >"$t/stub"
  chmod +x "$t/stub"
  export GOLDEN_STUB=1
  ("$0" run "$t/stub" "$t/c" "$t/b1" "$t/p1" "$t/r1" "$t/w1" && "$0" run --jobs 3 --zig z "$t/stub" "$t/c" "$t/b3" "$t/p3" "$t/r3" "$t/w3") 2>/dev/null || { echo "self-test: run failed"; exit 1; }
  for f in b p r w; do
    [ "$("$0" diff "$t/${f}1" "$t/${f}3")" = IDENTICAL ] || { echo "self-test: 1 and 3 jobs differ in $f"; exit 1; }
  done
  want=$(printf '%s\tbf1\tbs1\tok\t-\n%s\tbf1\tbs1\tok\t-\n%s\t-\t-\tCRASH:134\t?\n' "$t/c/a.sp" "$t/c/b.sp" "$t/c/crash.sp")
  [ "$(cat "$t/b1")" = "$want" ] || { echo "self-test: bound rows"; cat "$t/b1"; exit 1; }
  [ "$(head -1 "$t/w1")" = "$(printf '%s\twf\tws\tok\t-' "$t/c/a.sp")" ] || { echo "self-test: rows rows"; cat "$t/w1"; exit 1; }
  "$0" run "$t/stub" "$t/none" "$t/b2" "$t/p2" "$t/r2" "$t/w2" 2>/dev/null && { echo "self-test: a missing deck list ran"; exit 1; }
  "$0" run --lang "$t/stub" "$t/c" "$t/bl" "$t/pl" "$t/rl" "$t/wl" 2>/dev/null || { echo "self-test: --lang run failed"; exit 1; }
  [ "$(head -1 "$t/bl")" = "$(printf '%s\tbfL\tbsL\tok\t-' "$t/c/a.sp")" ] || { echo "self-test: --lang did not reach prepdump"; cat "$t/bl"; exit 1; }
  printf '%s\n' "$t/c/a.sp" >"$t/list"
  GOLDEN_STUB=2 "$0" run "$t/stub" "$t/list" "$t/b2" "$t/p2" "$t/r2" "$t/w2" 2>/dev/null || { echo "self-test: list run failed"; exit 1; }
  out=$("$0" diff "$t/b1" "$t/b2")
  [ $? -eq 1 ] && [ "$out" = "$(printf '%s\n%s\n%s' "$t/c/a.sp" "$t/c/b.sp" "$t/c/crash.sp")" ] || { echo "self-test: diff named '$out'"; exit 1; }
  # pairs: same/x agrees, same/v is exempt, same/d differs, old/u and new/n have no partner.
  printf 'l/same/x.sp\tF1\tS1\tok\t-\nl/same/v.sp\tF2\tS2\tok\tvec,pat\nl/same/d.sp\tF3\tS3\tok\t-\nl/old/u.sp\tF4\tS4\tok\t-\n' >"$t/legacy"
  printf 'n/same/x.esp\tG1\tS1\tok\t-\nn/same/v.esp\tG2\tT2\tok\t-\nn/same/d.esp\tG3\tT3\tok\t-\nn/new/n.esp\tG5\tS5\tok\t-\n' >"$t/lang"
  out=$("$0" pairs "$t/legacy" "$t/lang")
  [ $? -eq 1 ] && [ "$out" = "$(printf 'DIFFER l/same/d.sp\nEXEMPT l/same/v.sp vec,pat\nUNPAIRED l/old/u.sp\nUNPAIRED n/new/n.esp')" ] || { echo "self-test: pairs printed '$out'"; exit 1; }
  head -2 "$t/legacy" >"$t/legacy2"
  head -2 "$t/lang" >"$t/lang2"
  out=$("$0" pairs "$t/legacy2" "$t/lang2")
  [ $? -eq 0 ] && [ "$out" = "$(printf 'EXEMPT l/same/v.sp vec,pat\nIDENTICAL')" ] || { echo "self-test: pairs on the agreeing files printed '$out'"; exit 1; }
  rm -rf "$t"
  echo ok
}

case ${1:-} in
  decks) shift; decks "$@" ;;
  run) shift; run "$@" ;;
  diff) shift; differ "$@" ;;
  pairs) shift; pairs "$@" ;;
  --self-test) self_test ;;
  *) usage ;;
esac
