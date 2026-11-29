#!/bin/bash
# Checks that the Kotlin code in reader/ and its Swift port in ios/ read a Wikipedia file the same
# way: the same search results in the same order, byte-identical articles, the same sections, the
# same normalized titles, and the same articles found by their words and by where they are. CI runs
# this on a small Wikipedia; it works on any file.
#
#   ci/compare.sh <file.zim>
#
# Needs both tools built first:
#   (cd reader && ./gradlew --no-daemon -q :indexer:installDist)
#   (cd ios && swift build -c release)
# The title index, and the words and places indexes, are built beside the file if they are not there yet.
#
# ALLOWED_NORMALIZE_DIFFERENCES (default 0) is how many titles may normalize differently. On full
# Wikipedia ten do: letters newer than the Unicode version the indexer's JVM knows.
#
# Written for macOS's bash 3.2, like wiki.sh.
set -euo pipefail

zim="${1:-}"
[ -f "$zim" ] || { echo "usage: ci/compare.sh <file.zim>" >&2; exit 2; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
kotlin="$root/reader/indexer/build/install/indexer/bin/indexer"
swift="$root/ios/.build/release/wikicheck"
[ -x "$kotlin" ] || { echo "error: build the indexer first: (cd reader && ./gradlew :indexer:installDist)" >&2; exit 2; }
[ -x "$swift" ] || { echo "error: build wikicheck first: (cd ios && swift build -c release)" >&2; exit 2; }
[ -f "$zim.idx" ] || "$kotlin" build "$zim" > /dev/null
[ -f "$zim.words" ] && [ -f "$zim.places" ] || "$kotlin" articles "$zim" > /dev/null

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
differ() {
  echo "DIFFERENT: $1"
  failures=$((failures + 1))
}

# Search, one query per line below, by title and then by the articles' words. The indexer's last line is its timing, which wikicheck does
# not print. The misspelled ones at the end find what they find through near misses.
searches=0
: > "$work/titles"
: > "$work/words"
while IFS= read -r query; do
  # Words are passed as separate arguments, as a person would type them.
  # shellcheck disable=SC2086
  "$kotlin" search "$zim" $query | sed '$d' > "$work/k"
  # shellcheck disable=SC2086
  "$swift" search "$zim" $query > "$work/s"
  searches=$((searches + 1))
  if ! cmp -s "$work/k" "$work/s"; then
    differ "search for \"$query\""
    diff "$work/k" "$work/s" | head -6 || true
  fi
  cat "$work/k" >> "$work/titles"
  # shellcheck disable=SC2086
  "$kotlin" words "$zim" $query | sed '$d' > "$work/k"
  # shellcheck disable=SC2086
  "$swift" words "$zim" $query > "$work/s"
  if ! cmp -s "$work/k" "$work/s"; then
    differ "words search for \"$query\""
    diff "$work/k" "$work/s" | head -6 || true
  fi
  cat "$work/k" >> "$work/words"
done << 'QUERIES'
a
b
c
e
i
m
r
s
t
ra
ray
charles
blues
soul
the
of
new
geo
what
singer
pianist
american singer
1
19
ray charles
charles ray
the of
new york
united states
rya charles
ray charls
ray charlesx
charels
georiga
hit the raod jack
the geniuss
what'd i sya
rayc
QUERIES
found="$(wc -l < "$work/titles" | tr -d ' ')"
worded="$(wc -l < "$work/words" | tr -d ' ')"

# The articles nearest places around the world, by distance: cities, both poles, the date line,
# and the middle of an ocean.
nearby=0
placed=0
# How many places the index holds, from the indexer's last line: "(... index has N places)".
held="$("$kotlin" nearby "$zim" 0 0 | tail -1 | sed -E 's/.* has ([0-9]+) places\)$/\1/')"
while read -r lat lon; do
  "$kotlin" nearby "$zim" "$lat" "$lon" | sed '$d' > "$work/k"
  "$swift" nearby "$zim" "$lat" "$lon" > "$work/s"
  nearby=$((nearby + 1))
  placed=$((placed + $(wc -l < "$work/k" | tr -d ' ')))
  if ! cmp -s "$work/k" "$work/s"; then
    differ "the places nearest $lat $lon"
    diff "$work/k" "$work/s" | head -6 || true
  fi
done << 'PLACES'
31.5785 -84.1557
33.749 -84.388
40.7128 -74.006
34.0522 -118.2437
47.6062 -122.3321
51.5072 -0.1276
48.8567 2.3522
35.6764 139.65
-33.8688 151.2093
0 0
89.9 0
-89.9 135
0 179.99
0 -179.99
30 -40
PLACES

# Articles and their sections, for the articles those searches found. A result reads "Title" or
# "Other name  ->  Title", and an article's path is its title with underscores for spaces.
sed -E 's/^.*  ->  //' "$work/titles" | sort -u | head -60 | tr ' ' '_' > "$work/paths"
articles=0
sections=0
while IFS= read -r path; do
  "$kotlin" cat "$zim" "$path" > "$work/k" 2> /dev/null || continue # not every title maps to a path
  "$swift" cat "$zim" "$path" > "$work/s" 2> /dev/null || true
  articles=$((articles + 1))
  cmp -s "$work/k" "$work/s" || differ "the bytes of $path"
  "$kotlin" sections "$zim" "$path" > "$work/k"
  "$swift" sections "$zim" "$path" > "$work/s"
  sections=$((sections + $(wc -l < "$work/k" | tr -d ' ')))
  if ! cmp -s "$work/k" "$work/s"; then
    differ "the sections of $path"
    diff "$work/k" "$work/s" | head -6 || true
  fi
done < "$work/paths"

# Every title, normalized in Swift and compared with what the Kotlin indexer stored in the index.
normalized="$("$swift" normalize "$zim" | tail -1)"
different="$(echo "$normalized" | sed -E 's/^.* ([0-9]+) normalized differently$/\1/')"
allowed="${ALLOWED_NORMALIZE_DIFFERENCES:-0}"
case "$different" in
  '' | *[!0-9]*) differ "normalize printed something unexpected: $normalized" ;;
  *) [ "$different" -le "$allowed" ] || differ "$different titles normalize differently (allowed: $allowed)" ;;
esac

echo "$searches searches ($found results, $worded by words), $articles articles, $sections sections, $nearby places searches ($placed results); $normalized"
# A run that found nothing to compare proves nothing.
[ "$found" -ge 20 ] || differ "only $found search results to compare"
[ "$articles" -ge 10 ] || differ "only $articles articles to compare"
[ "$sections" -ge 10 ] || differ "only $sections sections to compare"
[ "$worded" -ge 20 ] || differ "only $worded search results by words to compare"
# A Wikipedia about one musician has no places; Wikivoyage, which CI compares too, has thousands.
[ "$held" = 0 ] || [ "$placed" -ge 20 ] || differ "only $placed places to compare"
if [ "$failures" -gt 0 ]; then
  echo "FAILED: $failures difference(s) between the Kotlin and Swift implementations"
  exit 1
fi
echo "the Kotlin and Swift implementations agree"
