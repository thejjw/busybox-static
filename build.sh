#!/bin/sh
# Builds one static musl BusyBox binary from the official release tarball,
# smoke-tests it, and packs it as dist/busybox-<version>-<arch>-linux-musl.tar.gz.
# Meant to run inside an Alpine container (see .github/workflows/build.yml):
# Alpine's libc is musl, so CONFIG_STATIC=y gives a fully static binary.
#
# usage: build.sh <version>
#
# Before compiling, the tarball must pass two checks kept in this repository:
# its SHA-256 equals the line pinned in ./sha256sums, and its PGP signature
# (./sigs/) verifies against the maintainer key in ./busybox-signing-key.asc.
# Nothing here talks to a keyserver.
set -eu

VERSION="${1:?usage: build.sh <version>}"
ARCH="$(uname -m)"
TOP="$(pwd)"
SRC="https://busybox.net/downloads"
DEBIAN="https://deb.debian.org/debian/pool/main/b/busybox"
TARBALL="busybox-$VERSION.tar.bz2"
# Denis Vlasenko <vda.linux@googlemail.com>, the key that signs the releases.
SIGNER="C9E9416F76E610DBD09D040F47B70C55ACC9965B"

apk add --no-cache build-base gnupg xz linux-headers >/dev/null

WORK="$(mktemp -d)"
cd "$WORK"

# The tarball from busybox.net, or Debian's copy of the same pristine
# upstream file when busybox.net does not answer. The pinned hash and
# signature below hold whichever source served it.
wget -q -T 30 "$SRC/$TARBALL" 2>/dev/null \
    || wget -q -T 30 -O "$TARBALL" "$DEBIAN/busybox_$VERSION.orig.tar.bz2"

# 1. The hash pinned in ./sha256sums, the sum busybox.net publishes beside
#    the tarball: a new version is built only after it is listed there.
grep -q -F "  $TARBALL" "$TOP/sha256sums" || {
    echo "$TARBALL is not pinned in sha256sums; add its published hash there first." >&2
    exit 1
}
grep -F "  $TARBALL" "$TOP/sha256sums" | sha256sum -c -
# 2. The maintainer's signature, pinned beside the hash in ./sigs/.
gpg --batch --import "$TOP/busybox-signing-key.asc" 2>/dev/null
gpg --batch --status-fd 1 --verify "$TOP/sigs/$TARBALL.sig" "$TARBALL" 2>/dev/null \
    | grep -q "^\\[GNUPG:\\] VALIDSIG $SIGNER "

tar -xjf "$TARBALL"
cd "busybox-$VERSION"

# Default config (most applets), linked statically. tc is dropped: current
# kernel headers no longer carry the CBQ definitions its code uses.
make defconfig >/dev/null
sed -i -e 's/^# CONFIG_STATIC is not set$/CONFIG_STATIC=y/' \
       -e 's/^CONFIG_TC=y$/# CONFIG_TC is not set/' .config
grep -q '^CONFIG_STATIC=y$' .config
grep -q '^# CONFIG_TC is not set$' .config
make -j"$(nproc)" >"$WORK/build.log" 2>&1 || {
    grep -n -B3 -A8 -E 'error:|[Ee]rror [0-9]' "$WORK/build.log" | tail -60
    tail -15 "$WORK/build.log"
    exit 1
}
strip -s busybox

# Smoke tests: version, the applets the extraction guides rely on, static
# linking, and a tar.xz round trip through every form those guides use.
./busybox | head -1 | grep -q "v$VERSION"
APPLETS="$(./busybox --list)"
for applet in tar unxz xz gzip gunzip ash sh wget; do
    echo "$APPLETS" | grep -qx "$applet" || { echo "applet missing: $applet" >&2; exit 1; }
done
# Static: Alpine links CONFIG_STATIC=y as a static PIE, so the binary has a
# dynamic section but must name no interpreter and need no shared library.
if readelf -d busybox | grep -q '(NEEDED)' || readelf -l busybox | grep -q INTERP; then
    echo "busybox is not fully static" >&2
    exit 1
fi
mkdir -p sample/src sample/out-j sample/out-f sample/out-p
echo "busybox $VERSION $ARCH" >sample/src/hello.txt
head -c 300000 /dev/urandom >sample/src/random.bin
tar -C sample/src -cf sample/sample.tar .
xz -k sample/sample.tar
./busybox tar -xJf sample/sample.tar.xz -C sample/out-j
./busybox tar -xf sample/sample.tar.xz -C sample/out-f
./busybox unxz -c sample/sample.tar.xz | ./busybox tar -x -C sample/out-p
for d in out-j out-f out-p; do
    cmp sample/src/hello.txt "sample/$d/hello.txt"
    cmp sample/src/random.bin "sample/$d/random.bin"
done

# The artifact: one directory holding the binary, its config, the build
# facts, and the BusyBox license, packed as .tar.gz so a plain tar opens it.
NAME="busybox-$VERSION-$ARCH-linux-musl"
mkdir -p "$WORK/$NAME"
install -m 755 busybox "$WORK/$NAME/busybox"
install -m 644 .config "$WORK/$NAME/config"
install -m 644 LICENSE "$WORK/$NAME/LICENSE"
{
    echo "BusyBox $VERSION, static musl build for Linux $ARCH"
    echo "source: $SRC/$TARBALL"
    echo "source sha256: $(sha256sum "$WORK/$TARBALL" | cut -d' ' -f1)"
    echo "source signature: $SIGNER (Denis Vlasenko)"
    echo "config: defconfig with CONFIG_STATIC=y, tc off; see config"
    echo "applets: $(echo "$APPLETS" | wc -l)"
    echo "musl: $(apk list --installed 2>/dev/null | awk '$1 ~ /^musl-[0-9]/ {print $1; exit}') (Alpine $(cat /etc/alpine-release))"
    echo "gcc: $(gcc -dumpfullversion)"
    echo "built (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "builder: ${GITHUB_SERVER_URL:-local}/${GITHUB_REPOSITORY:-} ${GITHUB_RUN_ID:+run $GITHUB_RUN_ID}"
} >"$WORK/$NAME/build-info.txt"
mkdir -p "$TOP/dist"
tar -czf "$TOP/dist/$NAME.tar.gz" -C "$WORK" "$NAME"
if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then chown -R "$HOST_UID:$HOST_GID" "$TOP/dist"; fi
echo "built dist/$NAME.tar.gz"
