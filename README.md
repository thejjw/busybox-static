# busybox-static

Static musl builds of [BusyBox](https://busybox.net/) for Linux x86_64 and
aarch64, built on GitHub Actions from the official release tarball, which
this repository ships in `sources/`.

Releases carry one `.tar.gz` per architecture, so a plain `tar -xzf` opens
them with no xz anywhere:

```
busybox-<version>-x86_64-linux-musl.tar.gz
busybox-<version>-aarch64-linux-musl.tar.gz
SHA256SUMS
```

Each archive holds one directory with `busybox` (mode 755), the `config`
it was built with, `build-info.txt` (source URL, source hash, signer,
toolchain, build time), and the BusyBox license.

## Use

```
tar -xzf busybox-1.38.0-x86_64-linux-musl.tar.gz
cd busybox-1.38.0-x86_64-linux-musl
./busybox | head -1
./busybox tar -xf some.tar.xz
```

The binary is fully static (musl) and needs no install. On exFAT or FAT the
executable bit cannot be set, so copy it to a Linux filesystem first.

## How a build is verified

`sources/` holds the pristine upstream tarball, the exact bytes busybox.net
publishes, so a build downloads no source at all. Two checks run on every
push, pull request, and manual run, and again inside the build:

1. the tarball's SHA-256 equals the line in `sha256sums`, the sum busybox.net
   publishes beside it (catches a corrupted file);
2. its PGP signature, `sigs/busybox-<version>.tar.bz2.sig`, verifies against
   the maintainer key pinned in `busybox-signing-key.asc` (Denis Vlasenko,
   fingerprint `C9E9416F76E610DBD09D040F47B70C55ACC9965B`, taken from
   keyserver.ubuntu.com; no keyserver is contacted during a build).

The second check is the gate: whoever can change the tarball can change the
hash line next to it, but cannot sign with that key.

The tarball is then built with `make defconfig` plus `CONFIG_STATIC=y` in
an Alpine container, with the `tc` applet turned off because current kernel
headers no longer carry the CBQ definitions it uses, and the result is
smoke-tested: the version banner, the applets listed in `build.sh`, static
linking (no interpreter and no shared-library dependency; the binary is a
static PIE), and a `tar.xz` round trip through `tar -xJf`, `tar -xf`, and
`unxz | tar`. Each architecture is built and tested on a native runner.

## Build a new BusyBox release

Nothing runs on a schedule. Only the current version's tarball is kept in
the tree; earlier tags keep theirs, so earlier releases stay buildable.

1. From <https://busybox.net/downloads/>, take the new tarball, the `.sig`
   published beside it, and the hash published beside it.
2. Replace the file in `sources/` with the tarball, the file in `sigs/`
   with its signature, and the line in `sha256sums` with
   `<sha256>  busybox-<version>.tar.bz2`.
3. Commit and push; the `source` job checks the new pins on the push.
4. Tag and push the tag: `git tag v<version> && git push origin v<version>`

The workflow then builds both architectures and publishes the release with
the archives and `SHA256SUMS`. `gh workflow run build.yml -f version=<version>`
builds the version in `sources/` without publishing unless
`-f publish=true` is given; an older version is built from its own tag.

## Verify a download

```
sha256sum -c SHA256SUMS
```

The hashes are computed in the release job over the finished archives. The
build log of the tagged run shows the source checks and smoke tests.

## License

BusyBox is GPLv2. `sources/` is the unmodified upstream release tarball,
redistributed under that license; it is the corresponding source for the
binaries, and each archive carries the license text. The scripts in this
repository are MIT-licensed (`LICENSE`).
