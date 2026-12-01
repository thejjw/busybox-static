#!/bin/sh
# Builds one static musl BusyBox binary from the official release tarball kept
# in this repository (sources/), generates its reference documentation from the
# same build, checks the hand-written docs page against the binary, and packs
# everything as dist/busybox-<version>-<arch>-linux-musl.tar.gz. Meant to run
# inside an Alpine container (see .github/workflows/build.yml): Alpine's libc
# is musl, so CONFIG_STATIC=y gives a fully static binary.
#
# usage: build.sh <version>               build
#        BOOTSTRAP=1 build.sh <version>   print the hand-fixed constants below
#                                         for this architecture, then exit 1
#
# Source checks before compiling, so nobody has to trust whoever committed the
# tarball: its SHA-256 equals the line pinned in ./sha256sums (the sum
# busybox.net publishes) and its PGP signature (./sigs/) verifies against the
# maintainer key in ./busybox-signing-key.asc. The signature is the gate: a
# swapped tarball cannot be signed with that key. Nothing talks to a keyserver.
set -eu

VERSION="${1:?usage: build.sh <version>}"
ARCH="$(uname -m)"
REPO="$(pwd)"                   # the repository root, mounted at /w
SRC="https://busybox.net/downloads"
TARBALL="busybox-$VERSION.tar.bz2"
# Denis Vlasenko <vda.linux@googlemail.com>, the key that signs the releases.
SIGNER="C9E9416F76E610DBD09D040F47B70C55ACC9965B"
BOOTSTRAP="${BOOTSTRAP:-0}"
COMMIT="${DOCS_COMMIT:-unknown}"            # commit this build comes from
BINARY_COMMIT="${DOCS_BINARY_COMMIT:-}"     # fallback path only: commit of the published binaries
ARCH_ID="$(printf '%s\n' "$ARCH" | tr 'a-z' 'A-Z' | tr -c 'A-Z0-9\n' '_')"

# ---- hand-fixed constants -------------------------------------------------
# Printed by `BOOTSTRAP=1 sh build.sh <version>` (see README.md, "Constants").
# NOUSAGE: applets that are in `busybox --list` but have no usage text, so no
# entry in the generated reference; they answer "No help available" to
# `busybox --help NAME`. `[` and `[[` have no entry either (upstream's
# generator only gives headings to names that start with a lowercase letter, and in
# 1.38.0 they share test's NOUSAGE entry, so they too answer "No help
# available"); the "No entry:" paragraph of docs/README.md lists them with the
# NOUSAGE names.
NOUSAGE="ascii dnsdomainname egrep false fgrep linux32 linux64 linuxrc lsscsi lsusb pipe_progress test tree true"
# =head1 sequence of the assembled busybox.pod, in order, joined with "|" so
# that a multi-word heading cannot be mistaken for two.
HEAD1="NAME|SYNTAX|DESCRIPTION|USAGE|COMMON OPTIONS|VERSION|COMMANDS|COMMAND DESCRIPTIONS|LIBC NSS|MAINTAINER|AUTHORS"
# Lower bound for the number of option lines (indent + "-") in BusyBox.txt
# (1533 observed); catches a reflow of the usage text.
MIN_OPTION_LINES=1500
# Link-map inventory per architecture: what the final link loaded from Alpine
# packages, as "owning-package-version:file" (the -rN revision stripped).
INVENTORY_LOADED_X86_64="libgcc-static-15.2.0:crtbeginS.o libgcc-static-15.2.0:crtendS.o musl-dev-1.2.6:crti.o musl-dev-1.2.6:crtn.o musl-dev-1.2.6:rcrt1.o"
INVENTORY_INCLUDED_X86_64="musl-dev-1.2.6:libc.a"
INVENTORY_LOADED_AARCH64="libgcc-static-15.2.0:crtbeginS.o libgcc-static-15.2.0:crtendS.o musl-dev-1.2.6:crti.o musl-dev-1.2.6:crtn.o musl-dev-1.2.6:rcrt1.o"
INVENTORY_INCLUDED_AARCH64="libgcc-static-15.2.0:libgcc.a musl-dev-1.2.6:libc.a"
INVENTORY_SEARCHED_X86_64="gcc-15.2.0:libgcc_eh.a libgcc-static-15.2.0:libgcc.a musl-dev-1.2.6:libc.a musl-dev-1.2.6:libssp_nonshared.a"
INVENTORY_SEARCHED_AARCH64="gcc-15.2.0:libgcc_eh.a libgcc-static-15.2.0:libgcc.a musl-dev-1.2.6:libc.a musl-dev-1.2.6:libssp_nonshared.a"
# ---------------------------------------------------------------------------

die() { echo "build.sh: $*" >&2; exit 1; }
# A bootstrap run (BOOTSTRAP=1) is expected to find the pages stale right
# after a version bump: it warns where a real build dies, so that it reaches
# the point where it prints the constants.
page_fail() { if [ "$BOOTSTRAP" = 1 ]; then echo "warning (bootstrap): $*"; else die "$*"; fi; }

eval "EXPECTED_LOADED=\"\${INVENTORY_LOADED_$ARCH_ID:-}\""
eval "EXPECTED_INCLUDED=\"\${INVENTORY_INCLUDED_$ARCH_ID:-}\""
eval "EXPECTED_SEARCHED=\"\${INVENTORY_SEARCHED_$ARCH_ID:-}\""

apk add --no-cache build-base gnupg xz linux-headers perl >/dev/null

WORK="$(mktemp -d)"
cd "$WORK"

# 1. The source: the tarball shipped in this repository, checked against the
#    published hash and the maintainer's signature before anything else.
[ -f "$REPO/sources/$TARBALL" ] || {
    echo "sources/$TARBALL is missing; add the upstream tarball first." >&2
    exit 1
}
cp "$REPO/sources/$TARBALL" .
grep -q -F "  $TARBALL" "$REPO/sha256sums" || {
    echo "$TARBALL is not pinned in sha256sums; add its published hash there first." >&2
    exit 1
}
grep -F "  $TARBALL" "$REPO/sha256sums" | sha256sum -c - || die "sources/$TARBALL does not match its line in sha256sums"
gpg --batch --import "$REPO/busybox-signing-key.asc" 2>/dev/null || die "cannot import busybox-signing-key.asc"
gpg --batch --status-fd 1 --verify "$REPO/sigs/$TARBALL.sig" "$TARBALL" 2>/dev/null \
    | grep -q "^\\[GNUPG:\\] VALIDSIG $SIGNER " || die "the tarball's signature does not verify against the pinned maintainer key"

tar -xjf "$TARBALL"
cd "busybox-$VERSION"

# 2. Default config (most applets), linked statically. tc is dropped: current
#    kernel headers no longer carry the CBQ definitions its code uses.
#    KCONFIG_NOTIMESTAMP is deliberately not set: it would also empty the
#    build date in the binary's banner.
make defconfig >/dev/null
sed -i -e 's/^# CONFIG_STATIC is not set$/CONFIG_STATIC=y/' \
       -e 's/^CONFIG_TC=y$/# CONFIG_TC is not set/' .config
grep -q '^CONFIG_STATIC=y$' .config || die "CONFIG_STATIC could not be enabled"
grep -q '^# CONFIG_TC is not set$' .config || die "CONFIG_TC could not be disabled"
# trylink writes the link map of the final link; it is deleted first so a stale
# one can never be mistaken for this build's (mtimes cannot tell: map and
# binary land in the same second).
rm -f busybox_unstripped.map
make -j"$(nproc)" >"$WORK/build.log" 2>&1 || {
    grep -n -B3 -A8 -E 'error:|[Ee]rror [0-9]' "$WORK/build.log" | tail -60
    tail -15 "$WORK/build.log"
    exit 1
}
strip -s busybox
[ -s busybox_unstripped.map ] && grep -q 'OUTPUT(busybox_unstripped' busybox_unstripped.map \
    || die "busybox_unstripped.map is missing or not from this link"

# 3. Smoke tests: banner (with its build date), applets, static linking.
VERSION_RE="$(printf '%s' "$VERSION" | sed 's/[.]/[.]/g')"   # the version as an ERE
./busybox | head -1 | grep -F -q "BusyBox v$VERSION (" || die "busybox's banner does not name v$VERSION"
./busybox | head -1 | grep -E -q '^BusyBox v'"$VERSION_RE"' \([0-9]{4}-' || die "busybox's banner carries no build date"
./busybox --list >"$WORK/list.txt"
for applet in tar unxz xz gzip gunzip ash sh wget less; do
    grep -F -q -x "$applet" "$WORK/list.txt" || { echo "applet missing: $applet" >&2; exit 1; }
done
# Static: Alpine links CONFIG_STATIC=y as a static PIE, so the binary has a
# dynamic section but must name no interpreter and need no shared library.
if readelf -d busybox | grep -q '(NEEDED)' || readelf -l busybox | grep -q INTERP; then
    echo "busybox is not fully static" >&2
    exit 1
fi

# 4. Reference documentation, generated from this build so it lists exactly
#    the applets and options this binary has.
[ -x applets/usage_pod ] || die "applets/usage_pod was not built"
applets/usage_pod >"$WORK/usage.pod"
[ -s "$WORK/usage.pod" ] || die "usage_pod printed nothing"
# The source date of the docs: the commit's date, or today without DOCS_DATE_EPOCH.
EPOCH="${DOCS_DATE_EPOCH:-$(date +%s)}"   # fixed once: the page and the man page share this date
DATE="$(date -u -d "@$EPOCH" +%Y-%m-%d)" || die "cannot format DOCS_DATE_EPOCH as a date"
[ "$(grep -c -x '=head1 COMMANDS' docs/busybox_header.pod)" -eq 1 ] || die "=head1 COMMANDS not found exactly once in busybox_header.pod"
awk '$0 == "=head1 COMMANDS" { f = 1 } { if (f) print > "header-tail.pod"; else print > "header-head.pod" }' docs/busybox_header.pod
{
    cat header-head.pod
    echo
    echo "=head1 VERSION"
    echo
    if [ -n "$BINARY_COMMIT" ]; then
        echo "This reference was generated by commit $COMMIT for the BusyBox $VERSION binaries built from commit $BINARY_COMMIT."
    else
        echo "This reference describes BusyBox $VERSION as built by thejjw/busybox-static from commit $COMMIT ($DATE): upstream defconfig, static musl, without tc."
    fi
    echo
    echo "BusyBox is licensed under GPL version 2; see LICENSE in the release archive or L<https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>."
    echo
    cat header-tail.pod
    echo
    # Single "$": the Makefile writes "$$" for make's sake. The newline keeps
    # "Options:" style lines from being reflowed into the paragraph below.
    sed 's/^[A-Za-z][A-Za-z ]*[a-z]:$/&\n/' "$WORK/usage.pod"
    echo
    cat docs/busybox_footer.pod
} >"$WORK/busybox.pod"
podchecker -warnings "$WORK/busybox.pod" || die "podchecker reported errors"
# POD errors are fatal for both converters that can make them so; outputs are
# written to temporary files and moved into place only on success. The date
# is fixed per command only, so make never sees SOURCE_DATE_EPOCH (it would
# also change the binary's banner).
SOURCE_DATE_EPOCH="$EPOCH" pod2text --quotes=none --errors=die "$WORK/busybox.pod" >"$WORK/BusyBox.txt.tmp"
SOURCE_DATE_EPOCH="$EPOCH" pod2man --quotes=none --name=BUSYBOX --section=1 --center=busybox \
    --release="version $VERSION" --errors=die "$WORK/busybox.pod" >"$WORK/busybox.1.tmp"
mkdir -p "$WORK/pod2html"
SOURCE_DATE_EPOCH="$EPOCH" pod2html --cachedir="$WORK/pod2html" --title="BusyBox $VERSION" \
    "$WORK/busybox.pod" >"$WORK/BusyBox.html.tmp" 2>"$WORK/pod2html.log" || {
    cat "$WORK/pod2html.log"; die "pod2html failed"; }
# pod2html inserts the builder's configured perladmin address; drop it.
grep -v '<link rev="made"' "$WORK/BusyBox.html.tmp" >"$WORK/BusyBox.html"
grep -q 'rev="made"' "$WORK/BusyBox.html" && die "BusyBox.html still carries a rev=made link"
mv "$WORK/BusyBox.txt.tmp" "$WORK/BusyBox.txt"
mv "$WORK/busybox.1.tmp" "$WORK/busybox.1"

for f in BusyBox.txt busybox.1 BusyBox.html; do
    [ -s "$WORK/$f" ] || die "$f is empty"
    grep -F -q 'POD ERRORS' "$WORK/$f" && die "$f contains POD ERRORS"
    [ "$(LC_ALL=C tr -d '\000-\177' <"$WORK/$f" | wc -c)" -eq 0 ] || die "$f is not ASCII"
    [ "$(tr -dc '\r' <"$WORK/$f" | wc -c)" -eq 0 ] || die "$f contains CR"
done
if [ "$BOOTSTRAP" = 1 ]; then
    echo "HEAD1=\"$(sed -n 's/^=head1 //p' "$WORK/busybox.pod" | tr '\n' '|' | sed 's/|$//')\""
    echo "MIN_OPTION_LINES observed: $(grep -c -E '^ +-' "$WORK/BusyBox.txt") (set a lower bound)"
else
    [ -n "$HEAD1" ] || die "HEAD1 constant is empty; run BOOTSTRAP=1"
    [ "$(sed -n 's/^=head1 //p' "$WORK/busybox.pod" | tr '\n' '|' | sed 's/|$//')" = "$HEAD1" ] \
        || die "=head1 sequence differs from the HEAD1 constant"
    [ "$MIN_OPTION_LINES" -gt 0 ] || die "MIN_OPTION_LINES constant is unset; run BOOTSTRAP=1"
    [ "$(grep -c -E '^ +-' "$WORK/BusyBox.txt")" -ge "$MIN_OPTION_LINES" ] \
        || die "BusyBox.txt has fewer option lines than MIN_OPTION_LINES (reflowed?)"
fi
grep -E '^\.TH BUSYBOX 1 ' "$WORK/busybox.1" | grep -F -q "\"version $VERSION\"" \
    || die "busybox.1's .TH line lacks the version"
grep -q -x 'VERSION' "$WORK/BusyBox.txt" || die "BusyBox.txt has no VERSION heading"
# The header pod ends with the "Currently available applets include:" sentence
# and the assembled pod keeps a blank line before the applet list; in the text
# the sentence must therefore stand alone (a reflow merges it with the list).
grep -E -q '^ *Currently available applets include:$' "$WORK/BusyBox.txt" \
    || die "BusyBox.txt: the applet list is reflowed into the 'Currently available applets include:' sentence"
grep -F -q "$VERSION" "$WORK/BusyBox.txt" || die "BusyBox.txt does not name the version"
[ "$(tr -dc '\010' <"$WORK/BusyBox.txt" | wc -c)" -eq 0 ] || die "BusyBox.txt contains overstrike bytes"
# The VERSION section sits before COMMANDS: the "Currently available applets
# include:" sentence must be followed by the applet list, never by VERSION.
awk '/^ *Currently available applets include:$/ { getline; getline; if ($0 ~ /^ *VERSION$/) exit 1 }' "$WORK/BusyBox.txt" \
    || die "the VERSION section landed inside COMMANDS, before the applet list"
grep -F -q "<title>BusyBox $VERSION</title>" "$WORK/BusyBox.html" || die "BusyBox.html title lacks the version"
grep -q -E '<h[1-6][^>]*>VERSION' "$WORK/BusyBox.html" || die "BusyBox.html has no VERSION heading"

# 5. The reference must list exactly the applets the binary has.
sed -n 's/^=head2 //p' "$WORK/usage.pod" >"$WORK/headings.txt"
[ -s "$WORK/headings.txt" ] || die "usage_pod printed no =head2 headings"
[ -z "$(awk 'NR==FNR { l[$0] = 1; next } !($0 in l)' "$WORK/list.txt" "$WORK/headings.txt")" ] \
    || die "usage_pod headings name applets that are not in --list"
# Entries of --list without a heading, excluding those whose first character
# is not a lowercase letter (`[`, `[[`): these are the NOUSAGE applets.
awk 'NR==FNR { h[$0] = 1; next } !($0 in h) && /^[a-z]/' "$WORK/headings.txt" "$WORK/list.txt" >"$WORK/missing.txt"
N_LIST="$(wc -l <"$WORK/list.txt")"
N_HEAD="$(wc -l <"$WORK/headings.txt")"
N_NONAZ="$(grep -v -c '^[a-z]' "$WORK/list.txt" || true)"
if [ "$BOOTSTRAP" = 1 ]; then
    echo "NOUSAGE=\"$(tr '\n' ' ' <"$WORK/missing.txt" | sed 's/ $//')\""
else
    [ -n "$NOUSAGE" ] || die "NOUSAGE constant is empty; run BOOTSTRAP=1"
    [ "$(sort "$WORK/missing.txt" | tr '\n' ' ' | sed 's/ $//')" = "$(printf '%s\n' $NOUSAGE | sort | tr '\n' ' ' | sed 's/ $//')" ] \
        || { echo "applets in --list without a reference entry differ from NOUSAGE:"; \
             echo "  missing.txt: $(tr '\n' ' ' <"$WORK/missing.txt")"; \
             echo "  NOUSAGE:     $(printf '%s\n' $NOUSAGE | sort | tr '\n' ' ')"; exit 1; }
    [ "$N_HEAD" -eq $((N_LIST - N_NONAZ - $(printf '%s\n' $NOUSAGE | wc -l))) ] \
        || die "heading count $N_HEAD != $N_LIST - $N_NONAZ - allowlist"
fi
./busybox --list-full >"$WORK/applets.txt"

# 6. The example in docs/README.md is the tar.xz smoke test: it is extracted
#    from the page and run three times (as written, then once per alternative),
#    each in a fresh fixture directory holding busybox, the archive, the files
#    it was made from and the extracted script, with PATH set to an empty
#    directory (a bare applet name then fails).
PAGE="$REPO/docs/README.md"
[ -s "$PAGE" ] || die "docs/README.md is missing"
[ "$(grep -c '^```' "$PAGE")" -eq 2 ] || die "docs/README.md must hold exactly one fenced block"
awk '/^## Example: unpacking a \.tar\.xz$/ { f = 1; next } /^## / { f = 0 } f' "$PAGE" >"$WORK/example-section.md"
awk '/^```sh$/ { f = 1; next } /^```$/ { f = 0 } f' "$WORK/example-section.md" >"$WORK/example.sh"
[ -s "$WORK/example.sh" ] || die "the fenced block is not under '## Example: unpacking a .tar.xz'"
[ "$(grep -c '^# alt: ' "$WORK/example.sh")" -eq 2 ] || die "the example must hold exactly two '# alt: ' lines"
# Every command of every pipeline, in the example as written and in each
# alternative after substitution, starts with ./busybox, as the page promises.
check_prefix() {   # $1 script
    bad="$(grep -v '^#' "$1" | tr '|' '\n' | sed 's/^ *//' | { grep -v '^[.]/busybox ' || [ $? -eq 1 ]; })"
    [ -z "$bad" ] || die "$1: a command does not start with ./busybox: $bad"
}
check_prefix "$WORK/example.sh"
for form in 'tar -xJf' 'tar -xf' 'unxz -c' '| ./busybox tar -x' 'mkdir -p out' '-C out'; do
    grep -F -q -- "$form" "$WORK/example.sh" || die "the example lacks: $form"
done
PRIMARY_LINE="$(grep -n -v '^#' "$WORK/example.sh" | grep -F 'tar -xJf' | cut -d: -f1)"
[ -n "$PRIMARY_LINE" ] && [ "$(printf '%s\n' "$PRIMARY_LINE" | wc -l)" -eq 1 ] || die "the example needs exactly one primary tar -xJf line"
mkdir -p "$WORK/empty"
for d in /sbin /sbin/fs.d /sbin/fs /etc/fs /etc; do
    [ -z "$(ls "$d"/fsck.* 2>/dev/null)" ] || die "an fsck.TYPE helper is present in $d; the fsck probe would not be the no-helper case"
done
run_example() {   # $1 script, $2 fresh fixture directory
    fix="$2"
    mkdir -p "$fix/payload/sub" "$fix/bin"
    echo "hello" >"$fix/payload/a.txt"
    echo "world" >"$fix/payload/sub/b.txt"
    # Created with the container's tar and xz (not this binary: its xz only decompresses).
    (cd "$fix" && tar -cf archive.tar payload && xz -f archive.tar)
    install -m 755 busybox "$fix/busybox"
    cp "$1" "$fix/example.sh"
    # An empty PATH: a bare applet name in the example fails here, as it would
    # for a reader whose system has the GNU tool.
    (
        cd "$fix" && PATH="$fix/bin" ./busybox sh -e example.sh </dev/null
    ) || die "the example failed in $fix"
    diff -r "$fix/payload" "$fix/out/payload" >/dev/null && [ "$(ls "$fix/out")" = payload ] \
        || die "the example did not restore exactly the archive contents"
}
run_example "$WORK/example.sh" "$WORK/fix0"
grep -n '^# alt: ' "$WORK/example.sh" | cut -d: -f1 >"$WORK/alt-lines.txt"
i=1
while read -r ln; do
    awk -v alt="$ln" -v primary="$PRIMARY_LINE" '
        NR == alt      { sub(/^# alt: /, ""); print; next }
        NR == primary  { print "# primary: " $0; next }
        { print }' "$WORK/example.sh" >"$WORK/example-$i.sh"
    [ "$(grep -c '^# primary: ' "$WORK/example-$i.sh")" -eq 1 ] && [ "$(grep -c '^# alt: ' "$WORK/example-$i.sh")" -eq 1 ] \
        && ! grep -v '^#' "$WORK/example-$i.sh" | grep -F -q 'tar -xJf' || die "alternative $i was not substituted into the example"
    check_prefix "$WORK/example-$i.sh"
    run_example "$WORK/example-$i.sh" "$WORK/fix$i"
    i=$((i + 1))
done <"$WORK/alt-lines.txt"
[ "$i" -eq 3 ] || die "only $((i - 1)) alternatives were run"
if [ "$BOOTSTRAP" = 1 ]; then NOUSAGE="$(tr '\n' ' ' <"$WORK/missing.txt" | sed 's/ $//')"; fi

# 7. Factual claims of the page, checked against this binary and config.
help_out() {   # sets out and rc for `busybox --help NAME`
    out="$(./busybox --help "$1" 2>&1)" && rc=0 || rc=$?
}
for name in $NOUSAGE; do
    grep -F -q -x "$name" "$WORK/list.txt" || page_fail "NOUSAGE entry $name is not in --list"
    grep -F -q -x "$name" "$WORK/headings.txt" && page_fail "NOUSAGE entry $name has a =head2 after all"
    help_out "$name"
    [ "$rc" -eq 0 ] || page_fail "busybox --help $name exited $rc"
    printf '%s\n' "$out" | grep -F -q 'No help available' || page_fail "busybox --help $name does not say No help available"
done
help_out echo
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -F -q 'echo [-neE]' || page_fail "busybox --help echo does not print echo's usage"
grep -q -x 'echo' "$WORK/headings.txt" || page_fail "echo has no =head2"
for name in '[' '[['; do
    help_out "$name"
    [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -F -q 'No help available' || page_fail "busybox --help $name does not say No help available"
    grep -F -q -x "$name" "$WORK/headings.txt" && page_fail "$name has a =head2 after all"
done
help_out tar
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -F -q 'Usage: tar ' || page_fail "busybox --help tar does not print tar's usage"
# fsck is only a front end. With no fsck.TYPE helper it reports the missing
# helper, checks nothing, and still exits 0 (asserted below, since the page
# tells readers not to rely on its exit status). This is the no-helper case
# only; a system that has fsck.TYPE programs is documented, not tested.
: >"$WORK/probe.txt"
PATH="$WORK/empty" ./busybox fsck "$WORK/probe.txt" >"$WORK/fsck1.out" 2>&1 && rc=0 || rc=$?
[ "$rc" -eq 0 ] || die "busybox fsck exited $rc without a helper; the page says 0"
grep -E -q 'fsck\.[a-z0-9]+' "$WORK/fsck1.out" && grep -F -q 'No such file or directory' "$WORK/fsck1.out" \
    || { cat "$WORK/fsck1.out"; die "busybox fsck did not report a missing fsck.TYPE helper"; }
PATH="$WORK/empty" ./busybox fsck -t ext4 "$WORK/probe.txt" >"$WORK/fsck2.out" 2>&1 && rc=0 || rc=$?
[ "$rc" -eq 0 ] || die "busybox fsck -t ext4 exited $rc without a helper; the page says 0"
grep -F -q 'fsck.ext4' "$WORK/fsck2.out" && grep -F -q 'No such file or directory' "$WORK/fsck2.out" \
    || { cat "$WORK/fsck2.out"; die "busybox fsck -t ext4 did not report the missing helper"; }
[ "$(grep -E -x '(fsck\..+|e2fsck|dosfsck|fsck\.vfat)' "$WORK/list.txt")" = fsck.minix ] || die "fsck.minix is not the only checker built in; the page says it is"
readelf -h busybox | grep -q 'Type:.*DYN' || die "busybox is not a PIE; the page says static PIE"
./busybox xz -c </dev/null >/dev/null 2>"$WORK/xz.err" && die "busybox xz compresses; the page says it only decompresses"
grep -q -i 'usage' "$WORK/xz.err" || die "busybox xz -c failed for another reason: $(cat "$WORK/xz.err")"
# Config values the page's sentences rest on.
for sym in CONFIG_USE_BB_PWD_GRP CONFIG_USE_BB_SHADOW CONFIG_FEATURE_WGET_HTTPS CONFIG_FEATURE_WGET_OPENSSL CONFIG_ASH_ECHO CONFIG_ASH_PRINTF CONFIG_ASH_TEST CONFIG_ASH_BASH_COMPAT CONFIG_FEATURE_INSTALLER; do
    grep -q -x "$sym=y" .config || die "$sym is not set; the docs page assumes it"
done
for sym in CONFIG_FEATURE_SH_STANDALONE CONFIG_FEATURE_PREFER_APPLETS CONFIG_FEATURE_GPT_LABEL; do
    grep -q -x "# $sym is not set" .config || die "$sym is set; the docs page assumes it is off"
done

# Paragraphs of the page that the build reads: a paragraph starts at a line
# matching a prefix and ends at the next blank line; a section runs from its
# heading to the next heading of the given level or higher.
paragraph() {   # $1 prefix, $2 file
    awk -v p="$1" 'index($0, p) == 1 { f = 1 } f && /^$/ { exit } f' "$2"
}
section() {     # $1 heading regex, $2 file, $3 next-heading regex
    awk -v h="$1" -v n="$3" '$0 ~ h { f = 1; next } f && $0 ~ n { exit } f' "$2"
}
spans() { grep -o '`[^`]*`' | tr -d '`'; }
section '^## Useful applets for recovery$' "$PAGE" '^## ' >"$WORK/curated.md"
paragraph 'No entry:' "$PAGE" >"$WORK/noentry.txt"
section '^### Limits for recovery use$' "$PAGE" '^#{1,6} ' >"$WORK/limits.md"
paragraph 'Not included:' "$WORK/limits.md" >"$WORK/notincluded.txt"
[ "$(grep -c '^## Useful applets for recovery$' "$PAGE")" -eq 1 ] || die "'## Useful applets for recovery' must appear exactly once"
[ "$(grep -c '^### Limits for recovery use$' "$PAGE")" -eq 1 ] || die "'### Limits for recovery use' must appear exactly once"
[ "$(grep -c '^No entry:' "$PAGE")" -eq 1 ] || die "'No entry:' must start exactly one paragraph"
[ "$(grep -c '^Not included:' "$PAGE")" -eq 1 ] || die "'Not included:' must start exactly one paragraph"
spans <"$WORK/curated.md" >"$WORK/curated-spans.txt"
spans <"$WORK/noentry.txt" >"$WORK/noentry-spans.txt"
spans <"$WORK/notincluded.txt" >"$WORK/notincluded-spans.txt"
spans <"$WORK/limits.md" >"$WORK/limits-spans.txt"
for f in curated noentry notincluded limits; do
    [ -s "$WORK/$f-spans.txt" ] || die "the $f region of docs/README.md holds no code span"
    grep -v -E -x -e '[a-z0-9_.-]+' -e '\[' -e '\[\[' "$WORK/$f-spans.txt" >/dev/null \
        && { echo "code spans that are not applet names in the $f region:"; grep -v -E -x -e '[a-z0-9_.-]+' -e '\[' -e '\[\[' "$WORK/$f-spans.txt"; page_fail "fix the $f region"; }
done
# Every code span of the curated list is an applet of this build.
awk 'NR==FNR { l[$0] = 1; next } !($0 in l) { print }' "$WORK/list.txt" "$WORK/curated-spans.txt" >"$WORK/curated-bad.txt"
[ ! -s "$WORK/curated-bad.txt" ] || { echo "not applets of this build, in 'Useful applets for recovery':"; cat "$WORK/curated-bad.txt"; page_fail "fix the curated list"; }
# "No entry:" names exactly the NOUSAGE applets plus [ and [[ (both ways).
if [ "$BOOTSTRAP" != 1 ]; then
    printf '%s\n' $NOUSAGE '[' '[[' | sort >"$WORK/noentry-want.txt"
    sort "$WORK/noentry-spans.txt" >"$WORK/noentry-have.txt"
    cmp -s "$WORK/noentry-want.txt" "$WORK/noentry-have.txt" || {
        echo "'No entry:' code spans differ from NOUSAGE plus [ and [[:"; echo "  page:   $(tr '\n' ' ' <"$WORK/noentry-have.txt")"; echo "  expected: $(tr '\n' ' ' <"$WORK/noentry-want.txt")"; exit 1; }
    # The paragraph after "No entry:" tells readers to use grep -E / grep -F if
    # and only if egrep or fgrep are among the NOUSAGE applets.
    awk 'index($0, "No entry:") == 1 { s = 1; next } s == 1 && /^$/ { s = 2; next } s == 2 && /^$/ { exit } s == 2' "$PAGE" >"$WORK/after-noentry.txt"
    case " $NOUSAGE " in *" egrep "*) WANT_E=1 ;; *) WANT_E=0 ;; esac
    case " $NOUSAGE " in *" fgrep "*) WANT_F=1 ;; *) WANT_F=0 ;; esac
    HAVE_E=0; grep -F -q 'grep -E' "$WORK/after-noentry.txt" && HAVE_E=1
    HAVE_F=0; grep -F -q 'grep -F' "$WORK/after-noentry.txt" && HAVE_F=1
    [ "$HAVE_E" -eq "$WANT_E" ] && [ "$HAVE_F" -eq "$WANT_F" ] || die "the paragraph after 'No entry:' must mention grep -E (resp. grep -F) if and only if egrep (resp. fgrep) is NOUSAGE (want $WANT_E$WANT_F, have $HAVE_E$HAVE_F)"
fi
# Limits: the "Not included:" paragraph names tools this build lacks (and they
# must be absent), every other code span of the region names one it has.
awk 'NR==FNR { l[$0] = 1; next } ($0 in l) { print }' "$WORK/list.txt" "$WORK/notincluded-spans.txt" >"$WORK/notincluded-bad.txt"
[ ! -s "$WORK/notincluded-bad.txt" ] || { echo "'Not included:' names applets that ARE in this build:"; cat "$WORK/notincluded-bad.txt"; page_fail "fix the Not included paragraph"; }
awk 'index($0, "Not included:") == 1 { skip = 1; next } skip && /^$/ { skip = 0; next } !skip' "$WORK/limits.md" | spans >"$WORK/limits-present.txt"
awk 'NR==FNR { l[$0] = 1; next } !($0 in l) { print }' "$WORK/list.txt" "$WORK/limits-present.txt" >"$WORK/limits-bad.txt"
[ ! -s "$WORK/limits-bad.txt" ] || { echo "code spans in the Limits region that are not applets of this build (outside 'Not included:'):"; cat "$WORK/limits-bad.txt"; page_fail "fix the Limits region"; }
# The wget sentence keeps "openssl" and "--no-check-certificate" out of backticks.
awk 'tolower($0) ~ /wget over https/ { f = 1 } f && /^$/ { exit } f' "$PAGE" >"$WORK/wget-para.txt"
[ -s "$WORK/wget-para.txt" ] || die "no paragraph starting with a 'wget over HTTPS' sentence"
grep -q '`' "$WORK/wget-para.txt" && die "the wget paragraph must not use backticks"
# The page says wget checks that the certificate chains to a trusted CA and was
# issued for the host name: those are s_client's -verify_return_error and
# -verify_hostname, which the source must still pass.
grep -F -q '"-verify_return_error"' "$WORK/busybox-$VERSION/networking/wget.c" || die "wget.c no longer passes -verify_return_error; re-check the page's wget paragraph"
grep -F -q '"-verify_hostname"' "$WORK/busybox-$VERSION/networking/wget.c" || die "wget.c no longer passes -verify_hostname; re-check the page's wget paragraph"
# The MIT notice at the end of the page (an indented block) is LICENSE from its
# copyright line on, four spaces indented.
sed -n '/^    Copyright/,$ { s/^    //; p; }' "$PAGE" >"$WORK/mit-page.txt"
[ -s "$WORK/mit-page.txt" ] || die "the page has no indented MIT notice"
sed -n '/^Copyright/,$p' "$REPO/LICENSE" | cmp -s - "$WORK/mit-page.txt" || die "the page's MIT notice differs from LICENSE from the copyright line on"

# 8. The READMEs: versions, hashes, encodings, and the Markdown rules that keep
#    the page rendering as written on GitHub.
KEY_FPR="$(gpg --show-keys --with-colons "$REPO/busybox-signing-key.asc" 2>/dev/null | awk -F: '$1 == "fpr" { print tolower($10); exit }')"
[ -n "$KEY_FPR" ] || die "cannot read the fingerprint of busybox-signing-key.asc"
for f in "$PAGE" "$REPO/README.md"; do
    [ "$(LC_ALL=C tr -d '\000-\177' <"$f" | wc -c)" -eq 0 ] || die "$f is not ASCII"
    [ "$(tr -dc '\r' <"$f" | wc -c)" -eq 0 ] || die "$f contains CR"
    [ "$(tr -dc '\t' <"$f" | wc -c)" -eq 0 ] || die "$f contains TAB"
    # A bootstrap run is expected to see stale version strings, counts and
    # hashes in the pages (the version was just bumped); it warns where a
    # build dies.
    tr '\n' ' ' <"$f" | grep -E -q "(^|[^0-9])$N_LIST applets" && page_fail "$f states the applet count $N_LIST"
    bad="$(grep -E -o '(v|busybox-|BusyBox )[0-9]+\.[0-9]+\.[0-9]+' "$f" | grep -v -x -F -e "v$VERSION" -e "busybox-$VERSION" -e "BusyBox $VERSION" || true)"
    [ -z "$bad" ] || page_fail "$f names other versions: $(printf '%s ' $bad)"
    grep -E -q '([0-9A-Fa-f]{4} +){9}[0-9A-Fa-f]{4}' "$f" && die "$f: the key fingerprint is written with spaces; write it unspaced"
    for hex in $(grep -E -o '[0-9A-Fa-f]{40,}' "$f"); do
        case "${#hex}" in
            64) grep -q -F -- "$hex" "$REPO/sha256sums" || page_fail "$f: unknown sha256 $hex" ;;
            40) [ "$(printf '%s' "$hex" | tr 'A-F' 'a-f')" = "$KEY_FPR" ] || page_fail "$f: unknown fingerprint $hex" ;;
            *) die "$f: odd hex run $hex" ;;
        esac
    done
done
# Markdown rules for docs/README.md, outside indented and fenced blocks: no
# list/heading/quote/setext/thematic-break/link-definition starts (a hard
# wrapped prose line must stay prose), no raw tag-like text, no asterisks, no
# hard line breaks, no entities, and every indented block after a blank line,
# a heading or a fence (it cannot interrupt a paragraph).
awk '
    function fail(m) { printf "docs/README.md line %d: %s\n", NR, m; bad = 1 }
    /^```/ { if (fence) prev = "F"; fence = !fence; next }
    fence { next }
    /^    / {
        if (prev != "B" && prev != "H" && prev != "I" && prev != "F") fail("indented block not preceded by a blank line, heading or fence")
        prev = "I"; next }
    /^$/ { prev = "B"; next }
    {
        if ($0 ~ /^ {0,3}([-+*]|[0-9]{1,9}[.)])( |$)/) fail("prose line starts like a list item")
        if ($0 ~ /<[A-Za-z\/!?]/) fail("angle-bracket tag-like text outside code (GitHub deletes it)")
        if ($0 ~ /\*/) fail("asterisk outside code")
        if ($0 ~ /&[A-Za-z]+;/) fail("HTML entity outside code")
        if ($0 ~ /^ {0,3}#{1,6}( |$)/) { prev = "H"; next }
        if ($0 ~ /^ {0,3}>/) fail("prose line starts like a blockquote")
        if ($0 ~ /^ {0,3}(-+|=+) *$/) fail("prose line looks like a setext heading")
        if ($0 ~ /^ {0,3}(_{3,}|(_ *){3,})$/ || $0 ~ /^ {0,3}~{3,}/) fail("prose line looks like a thematic break or fence")
        if ($0 ~ /^ {0,3}\[[^]]*\]:/) fail("prose line looks like a link reference definition")
        if ($0 ~ /(  |\\)$/) fail("hard line break at end of prose line")
        prev = "P"
    }
    END { exit bad }
' "$PAGE" || die "docs/README.md breaks the Markdown rules"

# 9. What actually went into the binary, from the link map: the Alpine-owned
#    objects that were loaded, the archives that were searched, and which of
#    them contributed members. Two lists, because searched is not linked in.
loaded_list() {
    grep -E '^LOAD /' "$1" | sed 's/^LOAD //' | grep -v '\.a$' | while read -r p; do readlink -f "$p"; done | sort -u
}
searched_list() { grep -E '^LOAD /.*\.a$' "$1" | sed 's/^LOAD //' | sort -u; }
included_list() {
    awk '/^Archive member included/ { f = 1; next } f && /^\/[^ \t]*\.a\(/ { sub(/\(.*/, ""); print }' "$1" | sort -u
}
owner() {   # owning Alpine package, without the -rN revision
    apk info --who-owns "$1" 2>/dev/null | sed -n 's/.* is owned by //p' | sed 's/-r[0-9]*$//'
}
tagged() {   # "owner:basename" for each path
    while read -r p; do p="$(readlink -f "$p")"; printf '%s:%s\n' "$(owner "$p")" "$(basename "$p")"; done | sort
}
loaded_list busybox_unstripped.map | tagged >"$WORK/loaded.txt"
searched_list busybox_unstripped.map | tagged >"$WORK/searched.txt"
included_list busybox_unstripped.map | tagged >"$WORK/included.txt"
[ -s "$WORK/loaded.txt" ] && [ -s "$WORK/included.txt" ] || die "the link map inventory is empty"
musl_pkg="$(apk list --installed 2>/dev/null | awk '$1 ~ /^musl-[0-9]/ { print $1; exit }')"
musl_ver="$(printf '%s' "$musl_pkg" | sed 's/^musl-//; s/-r[0-9]*$//')"
[ -s "$REPO/licenses/musl-version" ] || die "licenses/musl-version is missing"
MUSL_PIN="$(cat "$REPO/licenses/musl-version")"
for l in loaded searched included; do
    grep -q '^:' "$WORK/$l.txt" && die "a file in the $l inventory has no owning Alpine package: $(grep '^:' "$WORK/$l.txt" | head -3 | tr '\n' ' ')"
done
if [ "$BOOTSTRAP" = 1 ]; then
    echo "MUSL_PIN observed: $musl_ver (licenses/musl-version says $MUSL_PIN)"
    echo "INVENTORY_LOADED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/loaded.txt" | sed 's/ $//')\""
    echo "INVENTORY_INCLUDED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/included.txt" | sed 's/ $//')\""
    echo "INVENTORY_SEARCHED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/searched.txt" | sed 's/ $//')\""
    echo "archives searched without members included: $(comm -23 "$WORK/searched.txt" "$WORK/included.txt" | tr '\n' ' ')"
    echo "BOOTSTRAP: constants printed; not a real build"
    exit 1
fi
grep -E -q '^libgcc-static-[0-9.]+:crtbeginS\.o$' "$WORK/loaded.txt" && grep -E -q '^libgcc-static-[0-9.]+:crtendS\.o$' "$WORK/loaded.txt" \
    || die "the loaded list lacks GCC's crtbeginS.o and crtendS.o (package libgcc-static)"
grep -E -q '^musl-dev-[0-9.]+:libc\.a$' "$WORK/included.txt" || die "the included list lacks musl-dev's libc.a"
if [ -z "$EXPECTED_LOADED" ] || [ -z "$EXPECTED_INCLUDED" ] || [ -z "$EXPECTED_SEARCHED" ]; then
    # A normal build with the constants still unset prints what it observed,
    # so a PR run on a new architecture yields them without a bootstrap run.
    echo "INVENTORY_LOADED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/loaded.txt" | sed 's/ $//')\""
    echo "INVENTORY_INCLUDED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/included.txt" | sed 's/ $//')\""
    echo "INVENTORY_SEARCHED_$ARCH_ID=\"$(tr '\n' ' ' <"$WORK/searched.txt" | sed 's/ $//')\""
    die "link-map inventory constants for $ARCH are empty; copy the lines above into build.sh"
fi
printf '%s\n' $EXPECTED_LOADED | sort >"$WORK/expected-loaded.txt"
printf '%s\n' $EXPECTED_INCLUDED | sort >"$WORK/expected-included.txt"
printf '%s\n' $EXPECTED_SEARCHED | sort >"$WORK/expected-searched.txt"
cmp -s "$WORK/loaded.txt" "$WORK/expected-loaded.txt" || die "loaded inventory differs from the constant: $(tr '\n' ' ' <"$WORK/loaded.txt")"
cmp -s "$WORK/included.txt" "$WORK/expected-included.txt" || die "included inventory differs from the constant: $(tr '\n' ' ' <"$WORK/included.txt")"
cmp -s "$WORK/searched.txt" "$WORK/expected-searched.txt" || die "searched archives differ from the constant: $(tr '\n' ' ' <"$WORK/searched.txt")"
[ "$musl_ver" = "$MUSL_PIN" ] || die "musl $musl_ver differs from the licenses/musl-version pin $MUSL_PIN; re-check LICENSE.musl"
[ -s "$REPO/licenses/musl-COPYRIGHT" ] || die "licenses/musl-COPYRIGHT is missing"

# 10. The artifact: one directory, twelve entries flat next to the binary.
NAME="busybox-$VERSION-$ARCH-linux-musl"
mkdir -p "$WORK/$NAME"
install -m 755 busybox "$WORK/$NAME/busybox"
# The kconfig timestamp line is dropped from this copy so configs compare
# byte for byte across builds and architectures.
grep -v -E '^# [A-Z][a-z][a-z] [A-Z][a-z][a-z] +[0-9]{1,2} [0-9]{2}:[0-9]{2}:[0-9]{2} [0-9]{4}$' \
    .config >"$WORK/$NAME/config"
[ "$(wc -l <.config)" -eq $(( $(wc -l <"$WORK/$NAME/config") + 1 )) ] \
    || die "the kconfig timestamp line was not found in .config"
grep -q '^CONFIG_STATIC=y$' "$WORK/$NAME/config" || die "the packaged config lost CONFIG_STATIC=y"
install -m 644 LICENSE "$WORK/$NAME/LICENSE"
install -m 644 "$REPO/licenses/musl-COPYRIGHT" "$WORK/$NAME/LICENSE.musl" || die "cannot install LICENSE.musl"
install -m 644 "$REPO/build.sh" "$WORK/$NAME/build.sh"
install -m 644 "$REPO/.github/workflows/build.yml" "$WORK/$NAME/build.yml"
install -m 644 "$PAGE" "$WORK/$NAME/README.md"
install -m 644 "$WORK/BusyBox.txt" "$WORK/busybox.1" "$WORK/BusyBox.html" "$WORK/applets.txt" "$WORK/$NAME/"
pkg_version() { apk list --installed 2>/dev/null | awk -v p="$1" '$1 ~ "^" p "-[0-9]" { print $1; exit }'; }
{
    echo "BusyBox $VERSION, static musl build for Linux $ARCH"
    echo "source: $SRC/$TARBALL"
    echo "source sha256: $(sha256sum "$WORK/$TARBALL" | cut -d' ' -f1)"
    echo "source signature: $SIGNER (Denis Vlasenko)"
    echo "config: defconfig with CONFIG_STATIC=y, tc off; see config"
    echo "applets: $N_LIST"
    echo "docs: generated from this build with pod2text/pod2man/pod2html, commit $COMMIT, source date $DATE"
    echo "musl: $musl_pkg (Alpine $(cat /etc/alpine-release))"
    echo "gcc: $(gcc -dumpfullversion)"
    echo "toolchain packages: $(for p in musl musl-dev gcc libgcc-static binutils linux-headers fortify-headers perl; do pkg_version "$p"; done | tr '\n' ' ' | sed 's/ $//')"
    echo "alpine image: ${ALPINE_IMAGE:-unknown}"
    echo "linked objects (from busybox_unstripped.map, with the Alpine package that owns them):"
    while read -r e; do
        printf '  %s\n' "$e"
    done <"$WORK/loaded.txt"
    echo "archives whose members were linked in:"
    while read -r e; do
        printf '  %s\n' "$e"
    done <"$WORK/included.txt"
    echo "archives searched without any member linked in:"
    comm -23 "$WORK/searched.txt" "$WORK/included.txt" | sed 's/^/  /'
    echo "fortify-headers: header-only inline code (0BSD), no archive in the map; package $(pkg_version fortify-headers)"
    echo "built (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "builder: ${GITHUB_SERVER_URL:-local}/${GITHUB_REPOSITORY:-} ${GITHUB_RUN_ID:+run $GITHUB_RUN_ID}"
} >"$WORK/$NAME/build-info.txt"
mkdir -p "$REPO/dist"
[ -d "$REPO/dist" ] && rm -f "$REPO/dist/$NAME.tar.gz"
[ "$(ls -A "$WORK/$NAME" | wc -l)" -eq 12 ] || die "the artifact directory has $(ls -A "$WORK/$NAME" | wc -l) entries, not twelve"
tar -czf "$REPO/dist/$NAME.tar.gz" -C "$WORK" "$NAME"
if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then chown -R "$HOST_UID:$HOST_GID" "$REPO/dist"; fi
echo "built dist/$NAME.tar.gz"
