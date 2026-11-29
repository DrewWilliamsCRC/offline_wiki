#!/bin/bash
# Runs the half of wiki.sh that talks to the e-reader (push, update, "verify device") against a
# stand-in for it, and checks what ends up where. Nothing here touches a real device, the real
# data/ folder or the network: the e-reader is a folder behind ci/fake-mtp.sh, wiki.sh works in a
# scratch folder (WIKI_DATA), and "Kiwix" is a web server on this machine (WIKI_ZIM_URL).
#
#   ci/device.sh <file.zim>
#
# <file.zim> is any small, real Wikipedia, such as the one ci/compare.sh uses: "update" builds a
# real index for it. Needs the indexer built first:
#   (cd reader && ./gradlew --no-daemon -q :indexer:installDist)
#
# Written for macOS's bash 3.2, like wiki.sh.
set -euo pipefail

source_zim="${1:-}"
[ -f "$source_zim" ] || { echo "usage: ci/device.sh <file.zim>" >&2; exit 2; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -x "$root/reader/indexer/build/install/indexer/bin/indexer" ] ||
  { echo "error: build the indexer first: (cd reader && ./gradlew :indexer:installDist)" >&2; exit 2; }

work="$(mktemp -d)"
server=""
trap '[ -z "$server" ] || { kill "$server" && wait "$server"; } 2> /dev/null || true; rm -rf "$work"' EXIT
book=wikipedia_en_test
zims="$work/data/zim"
device="$work/device"
kiwix="$work/kiwix/wikipedia" # "Kiwix" has a folder for each project, as Kiwix does
mkdir -p "$zims" "$work/data/app" "$device/Download" "$device/Wikipedia" "$device/Books" "$kiwix" "$work/bin" "$work/Downloads"
for tool in mtp-detect mtp-folders mtp-files mtp-delfile mtp-sendfile mtp-getfile; do
  ln -s "$root/ci/fake-mtp.sh" "$work/bin/$tool"
done

# "GitHub", for publish: a stand-in gh that keeps the release's files in a folder, answering only
# the calls wiki.sh makes. Every upload is logged.
github="$work/github"
cat > "$work/bin/gh" << EOF
#!/bin/bash
set -euo pipefail
case "\$1 \$2" in
  "release view") [ -d "$github/\$3" ] ;;
  "release create") mkdir -p "$github/\$3" ;;
  "release upload")
    tag="\$3"; shift 3
    for f in "\$@"; do
      case "\$f" in --*) continue ;; someone/*) continue ;; esac
      cp "\$f" "$github/\$tag/" && echo "upload \$(basename "\$f")" >> "$github/log"
    done ;;
  "api repos/someone/offline_wiki/releases/tags/"*)
    for f in "$github/\${2##*/}"/*; do
      [ -e "\$f" ] && echo "\$(basename "\$f") \$(stat -f %z "\$f") sha256:\$(shasum -a 256 "\$f" | cut -d' ' -f1)"
    done; true ;;
  *) echo "the stand-in gh does not know: \$*" >&2; exit 2 ;;
esac
EOF
chmod +x "$work/bin/gh"

# "Kiwix": a folder served over HTTP, with a folder for each project (wikipedia, wikivoyage, ...),
# whose listing links to each file as Kiwix's does.
publish() { # $1 = snapshot name; the file, its checksum and its metalink, in its project's folder
  local name="$1" dir="$work/kiwix/${1%%_*}" size hash
  mkdir -p "$dir"
  cp "$source_zim" "$dir/$name"
  size="$(stat -f %z "$dir/$name")"
  hash="$(shasum -a 256 "$dir/$name" | cut -d' ' -f1)"
  echo "$hash  $name" > "$dir/$name.sha256"
  cat > "$dir/$name.meta4" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<metalink xmlns="urn:ietf:params:xml:ns:metalink">
  <file name="$name">
    <size>$size</size>
    <hash type="sha-256">$hash</hash>
    <url>http://127.0.0.1:$port/${name%%_*}/$name</url>
  </file>
</metalink>
EOF
}
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$work/kiwix" > "$work/server.log" 2>&1 &
server=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -fs "http://127.0.0.1:$port/" > /dev/null 2>&1 && break
  sleep 1
done

# A scenario can name another book, device folder or books to publish for one run: use_book=... run ...
wiki() {
  WIKI_DATA="$work/data" WIKI_BOOK="${use_book:-$book}" WIKI_DEVICE_FOLDER="${use_folder:-Wikipedia}" \
    WIKI_ZIM_URL="http://127.0.0.1:$port" WIKI_MTP_PAUSE=0 WIKI_DOWNLOADS="$work/Downloads" \
    WIKI_PUBLISH="${use_publish:-${book}_nopic ${book}_mini wikipedia_en_none_nopic wikivoyage_en_test_nopic wiktionary_en_test_nopic}" \
    WIKI_PUBLISH_REPO=someone/offline_wiki \
    FAKE_MTP_DIR="$device" PATH="$work/bin:$PATH" "$root/wiki.sh" "$@"
}

failures=0
checks=0
scenario() { echo; echo "== $1"; }
check() { # $1 = what should be true, the rest = a command that tests it
  local what="$1"
  shift
  checks=$((checks + 1))
  if "$@" > /dev/null 2>&1; then
    echo "ok: $what"
  else
    echo "FAILED: $what"
    failures=$((failures + 1))
  fi
}
# Runs wiki.sh, keeping what it printed in $work/out. $1 = the exit status expected (0, or "fail").
# Nobody is there to answer a question, unless a scenario types an answer: typed=y run ...
run() {
  local expected="$1" status=0
  shift
  if [ -n "${typed:-}" ]; then
    wiki "$@" > "$work/out" 2>&1 <<< "$typed" || status=$?
  else
    wiki "$@" > "$work/out" 2>&1 < /dev/null || status=$?
  fi
  checks=$((checks + 1))
  if { [ "$expected" = 0 ] && [ "$status" -eq 0 ]; } || { [ "$expected" = fail ] && [ "$status" -ne 0 ]; }; then
    echo "ok: wiki.sh $* exits $([ "$expected" = 0 ] && echo 0 || echo "with an error ($status)")"
  else
    echo "FAILED: wiki.sh $* exited $status"
    sed 's/^/    /' "$work/out" | tr '\r' '\n' | tail -15
    failures=$((failures + 1))
  fi
}
says() { tr '\r' '\n' < "$work/out" | grep -qF -- "$1"; }
same() { cmp -s "$1" "$2"; }
gone() { [ ! -e "$1" ]; }
log_lines() { wc -l < "$device/.log" | tr -d ' '; }
before_in_log() { # line $1 comes before line $2 in the device's log
  local a b
  a="$(grep -nxF -- "$1" "$device/.log" | head -1 | cut -d: -f1)"
  b="$(grep -nxF -- "$2" "$device/.log" | head -1 | cut -d: -f1)"
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}

old="${book}_nopic_2026-01.zim"
new="${book}_nopic_2026-02.zim"
app1="wiki-reader-11111111.apk"
app2="wiki-reader-22222222.apk"
publish "$old"
cp "$kiwix/$old" "$zims/$old"
cp "$kiwix/$old.sha256" "$zims/$old.sha256"
touch -t 202601010000 "$zims/$old"           # older than its index, as a downloaded file is
head -c 5000 /dev/urandom > "$zims/$old.idx" # push never looks inside an index
head -c 3000 /dev/urandom > "$zims/$old.words" # nor inside the words and places built with it
head -c 1000 /dev/urandom > "$zims/$old.places"
echo "first build" > "$work/data/app/$app1"
: > "$device/.log"
down="$device/Download"   # where the app goes, to be tapped
shelf="$device/Wikipedia" # where Wikipedia and its index go: the folder Wiki Reader was given

scenario "push to an e-reader that has nothing"
run 0 push
check "the app is in Download, the index and Wikipedia in the app's folder" \
  eval 'same "$work/data/app/$app1" "$down/$app1" && same "$zims/$old.idx" "$shelf/$old.idx" && same "$zims/$old" "$shelf/$old"'
check "and the words and places beside them" eval 'same "$zims/$old.words" "$shelf/$old.words" && same "$zims/$old.places" "$shelf/$old.places"'
check "nothing was put anywhere else" eval '[ -z "$(ls "$device/Books")" ] && [ "$(ls "$down")" = "$app1" ]'

scenario "push again"
sent="$(log_lines)"
run 0 push
check "nothing is sent or deleted a second time" eval '[ "$(log_lines)" = "$sent" ]'
check "it says each file is already there" eval '[ "$(grep -c "is on the e-reader" "$work/out")" = 5 ]'

scenario "an index rebuilt to the same size"
head -c 5000 /dev/urandom > "$zims/$old.idx"
run 0 push
check "the new index replaced the old one" same "$zims/$old.idx" "$shelf/$old.idx"
check "Wikipedia itself was not sent again" eval '[ "$(grep -cxF "send $old" "$device/.log")" = 1 ]'

scenario "a copy that was interrupted earlier"
head -c 1000 "$zims/$old" > "$shelf/$old"
run 0 push
check "the partial file was replaced by the whole one" same "$zims/$old" "$shelf/$old"

scenario "a transfer that stops half-way"
rm -f "$shelf/$old"
echo 1 > "$device/.cut"
run 0 push
check "it was sent again and arrived whole" same "$zims/$old" "$shelf/$old"

scenario "a newer build of the app"
rm -f "$work/data/app/$app1"
echo "second build" > "$work/data/app/$app2"
run 0 push
check "the new app is there" same "$work/data/app/$app2" "$down/$app2"
check "the old one was removed" gone "$down/$app1"

scenario "an e-reader with thousands of other files"
# Enough listing after the files wiki.sh looks for that stopping at the first match breaks the pipe.
mkdir -p "$device/Notes"
for i in $(seq 1000 2499); do : > "$device/Notes/note-$i.txt"; : > "$down/zz-other-$i.txt"; done
rm -f "$shelf/$old.idx"
run 0 push
check "the missing index was sent" same "$zims/$old.idx" "$shelf/$old.idx"
rm -rf "$device/Notes"
find "$down" -name 'zz-other-*' -delete

scenario "sessions that fail the way back-to-back ones do"
rm -f "$shelf/$old.idx"
echo 4 > "$device/.flaky"
run 0 push
check "the index still arrived" same "$zims/$old.idx" "$shelf/$old.idx"

scenario "too little room on the e-reader"
rm -f "$shelf/$old"
echo 1000 > "$device/.free"
run fail push
check "it says how much room there is and what could be holding it" eval 'says "free;" && says "home button"'
check "nothing was sent" gone "$shelf/$old"
rm -f "$device/.free"
run 0 push

scenario "an e-reader without the folder"
use_folder=Nowhere run fail push
check "it names the missing folder" says 'no "Nowhere" folder'
check "and says how to make it" says "Open Wiki Reader on it and choose a folder"

scenario "a Wikipedia left in Download by an earlier push"
# Before 1.0 the app read Wikipedia from Download, so that is where an e-reader already has it.
mv "$shelf/$old" "$down/$old"
mv "$shelf/$old.idx" "$down/$old.idx"
sent="$(log_lines)"
run fail push
check "it asks for it to be moved on the e-reader, rather than sending it again" \
  eval 'says "Move it and its .idx into the Wikipedia folder" && [ "$(log_lines)" = "$sent" ]'
mv "$down/$old" "$shelf/$old"
mv "$down/$old.idx" "$shelf/$old.idx"
run 0 push
check "once it is moved, nothing needs sending" eval '[ "$(log_lines)" = "$sent" ]'

scenario "an e-reader that is charging but not sharing files"
: > "$device/.unplugged"
run fail push
check "it says how to connect" says "File transfer"
check "nothing is put in the Mac's Downloads folder unasked" eval '[ -z "$(ls "$work/Downloads")" ]'

scenario "no e-reader, and the app is wanted in the Mac's Downloads folder"
typed=n run fail push
check "a no leaves the folder alone" eval '[ -z "$(ls "$work/Downloads")" ]'
typed=y run 0 push
check "a yes puts the app there, and only the app" \
  eval 'same "$work/data/app/$app2" "$work/Downloads/$app2" && [ "$(ls "$work/Downloads")" = "$app2" ]'
check "it still says that the e-reader did not answer" says "File transfer"
check "it says where the app is and what is left to do" eval 'says "copied: $work/Downloads/$app2" && says "./wiki.sh push"'
typed=yes run 0 push
check "asked again, the same file is simply written again" eval '[ "$(ls "$work/Downloads")" = "$app2" ]'
mkdir -p "$work/data/apk"
echo "kiwix" > "$work/data/apk/kiwix-1.apk"
typed=y run fail push kiwix
check "the offer is for Wiki Reader, not for Kiwix" eval '[ "$(ls "$work/Downloads")" = "$app2" ]'
rm -rf "$work/data/apk"
rm -f "$device/.unplugged" "$work/Downloads/$app2"
sent="$(log_lines)"
typed=y run 0 push
check "with the e-reader there, nothing is asked or copied to the Mac" \
  eval '[ -z "$(ls "$work/Downloads")" ] && [ "$(log_lines)" = "$sent" ]'

scenario "verify device"
run 0 verify device
check "the copy matches" says "checksum OK"
echo 1 > "$device/.cut"
run 0 verify device
check "a read that was cut short is tried again" says "trying again"
size="$(stat -f %z "$shelf/$old")"
head -c "$size" /dev/urandom > "$shelf/$old"
run fail verify device
check "a damaged copy is reported" says "does not match"
cp "$zims/$old" "$shelf/$old"

scenario "update when nothing newer is published"
sent="$(log_lines)"
run 0 update
check "the e-reader is left alone" eval '[ "$(log_lines)" = "$sent" ]'
check "the Mac still has its snapshot" eval '[ -f "$zims/$old" ] && [ -f "$zims/$old.idx" ]'

scenario "update to a newer snapshot, without the e-reader"
publish "$new"
# The index ranks by Kiwix's top-articles build, and would download it if it were not there.
cp "$source_zim" "$zims/wikipedia_en_top_nopic_2000-01.zim"
: > "$device/.unplugged"
run 0 update
check "the new snapshot is downloaded and indexed" eval '[ -f "$zims/$new" ] && [ -s "$zims/$new.idx" ]'
check "the download matches what was published" same "$kiwix/$new" "$zims/$new"
check "the old one is kept until the e-reader has the new one" eval '[ -f "$zims/$old" ]'
check "it asks for the e-reader" says "Plug in the e-reader"
check "the e-reader was not touched" eval '[ "$(log_lines)" = "$sent" ]'

scenario "update again, with the e-reader"
rm -f "$device/.unplugged"
# A newer date on the old file: the snapshot to send is chosen by name, never by date.
touch "$zims/$old" "$zims/$old.idx"
run 0 update
check "the e-reader has the new snapshot and its index" \
  eval 'same "$zims/$new" "$shelf/$new" && same "$zims/$new.idx" "$shelf/$new.idx"'
check "and the words and places built with the index" \
  eval 'same "$zims/$new.words" "$shelf/$new.words" && same "$zims/$new.places" "$shelf/$new.places"'
check "the old snapshot and its index are gone from the e-reader" eval 'gone "$shelf/$old" && gone "$shelf/$old.idx"'
check "and its words and places" eval 'gone "$shelf/$old.words" && gone "$shelf/$old.places"'
check "the old one was removed before the new one was sent" before_in_log "delete $old" "send $new"
check "the app is still there" same "$work/data/app/$app2" "$down/$app2"
check "the old snapshot is gone from the Mac" eval 'gone "$zims/$old" && gone "$zims/$old.idx" && gone "$zims/$old.sha256"'
check "with its words and places" eval 'gone "$zims/$old.words" && gone "$zims/$old.places"'
check "the top-articles build is not touched" eval '[ -f "$zims/wikipedia_en_top_nopic_2000-01.zim" ]'

scenario "update once more"
sent="$(log_lines)"
run 0 update
check "nothing is left to do" eval '[ "$(log_lines)" = "$sent" ]'

scenario "publish what the apps can download"
release="$github/downloads"
mini="${book}_mini_2026-02.zim" # a second size, which this Mac has not downloaded
voyage="wikivoyage_en_test_nopic_2026-02.zim" # a travel guide and a dictionary, from Kiwix's other folders
dictionary="wiktionary_en_test_nopic_2026-02.zim"
publish "$mini"
publish "$voyage"
publish "$dictionary"
run 0 publish
check "it skips a book Kiwix does not publish" says "skipping wikipedia_en_none_nopic"
check "the index built here is uploaded" same "$zims/$new.idx" "$release/$new.idx"
check "a size with no index yet is downloaded, indexed and let go again" \
  eval 'says "to build its index" && [ -s "$zims/$mini.idx" ] && gone "$zims/$mini" && same "$zims/$mini.idx" "$release/$mini.idx"'
# Each book in the order asked for, its index first, then the book from its folder at "Kiwix",
# with sizes and checksums that match what is there. Wikipedia goes under "books", which every
# version of the apps reads; the others under "more_books", which the versions from before them
# do not.
catalog_matches() {
  python3 -I - "$release" "$work/kiwix" "http://127.0.0.1:$port" "$new" "$mini" -- "$voyage" "$dictionary" << 'EOF'
import hashlib, json, os, sys
release, kiwix, url = sys.argv[1:4]
rest = sys.argv[4:]
lists = {"books": rest[:rest.index("--")], "more_books": rest[rest.index("--") + 1:]}
c = json.load(open(os.path.join(release, "catalog.json")))
assert c["format"] == 1 and sorted(c) == ["books", "format", "more_books"], c
for key, names in lists.items():
    assert len(c[key]) == len(names), (key, c[key])
    for book, name in zip(c[key], names):
        project = name.split("_")[0]
        assert book["id"] == name.rsplit("_", 1)[0] and book["title"] and book["about"], book
        idx, z = book["files"]
        held = open(os.path.join(release, name + ".idx"), "rb").read()
        assert idx["name"] == name + ".idx" and idx["size"] == len(held), idx
        assert idx["sha256"] == hashlib.sha256(held).hexdigest(), idx
        assert idx["url"] == "https://github.com/someone/offline_wiki/releases/download/downloads/" + name + ".idx", idx
        assert z["name"] == name and z["size"] == os.path.getsize(os.path.join(kiwix, project, name)), z
        assert z["url"] == url + "/" + project + "/" + name, z
        assert z["sha256"] == open(os.path.join(kiwix, project, name + ".sha256")).read().split()[0], z
        # Its words and places, for searching inside articles and for Nearby, which the apps from
        # before them do not read.
        assert [f["name"] for f in book["extras"]] == [name + ".words", name + ".places"], book
        for f in book["extras"]:
            held = open(os.path.join(release, f["name"]), "rb").read()
            assert f["size"] == len(held) and f["sha256"] == hashlib.sha256(held).hexdigest(), f
            assert f["url"] == "https://github.com/someone/offline_wiki/releases/download/downloads/" + f["name"], f
EOF
}
check "the catalog lists each size: its index, then the book, then its words and places, with sizes, checksums and addresses" catalog_matches
check "Wikivoyage and Wiktionary are fetched from their own folders, indexed and let go again" \
  eval 'says "downloading $voyage" && says "downloading $dictionary" && [ -s "$zims/$voyage.idx" ] && gone "$zims/$voyage" && gone "$zims/$dictionary"'
check "the catalog goes up after the indexes" eval '[ "$(tail -1 "$github/log")" = "upload catalog.json" ]'

run 0 publish
check "an index GitHub already has is not sent again" \
  eval '[ "$(grep -c "upload $new.idx" "$github/log")" = 1 ] && [ "$(grep -c "upload $mini.idx" "$github/log")" = 1 ]'
check "it says so" says "already uploaded"
check "a size indexed before is not downloaded again" eval '! says "to build its index"'

rm -f "${zims:?}/${mini:?}.idx"
run 0 publish
check "an index only GitHub has is used as it is" eval '! says "to build its index" && gone "$zims/$mini"'
check "and the catalog still matches" catalog_matches

head -c 3000 /dev/urandom > "$zims/$new.idx"
run 0 publish
check "a changed index is sent again" eval '[ "$(grep -c "upload $new.idx" "$github/log")" = 2 ] && same "$zims/$new.idx" "$release/$new.idx"'

sent="$(grep -c . "$github/log")"
use_publish=wikipedia_en_nothing_nopic run fail publish
check "with nothing to offer, it says so and uploads nothing" eval 'says "nothing to publish" && [ "$(grep -c . "$github/log")" = "$sent" ]'

scenario "a Wikipedia that Kiwix does not publish"
use_book=wikipedia_en_nothing run fail fetch nopic
check "it says so" says "no nopic build of wikipedia_en_nothing"

scenario "a checksum that cannot be had"
bad="wikipedia_en_broken_nopic_2026-03.zim"
cp "$source_zim" "$kiwix/$bad"
echo "<html>503 Service Unavailable</html>" > "$kiwix/$bad.sha256"
use_book=wikipedia_en_broken run fail fetch nopic
check "it stops before downloading anything" eval 'says "checksum for $bad" && gone "$zims/partial/$bad"'
check "the bad answer is not kept" gone "$zims/$bad.sha256"

echo
if [ "$failures" -gt 0 ]; then
  echo "FAILED: $failures of $checks checks"
  exit 1
fi
echo "all $checks checks passed"
