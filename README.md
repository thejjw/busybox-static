# busybox-static

Static musl builds of [BusyBox](https://busybox.net/) for Linux x86_64 and
aarch64, built on GitHub Actions from the official release tarball.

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

The tarball is downloaded from busybox.net, or from Debian's pool, which
carries the same pristine upstream file, when busybox.net does not answer.
Before compiling, `build.sh` checks it against two pins kept in this
repository, so the source of the download does not matter:

1. its SHA-256 equals the line in `sha256sums` (the sum busybox.net
   publishes beside the tarball, copied when the version was added);
2. its PGP signature, `sigs/busybox-<version>.tar.bz2.sig` (the one
   published on busybox.net), verifies against the maintainer key in
   `busybox-signing-key.asc` (Denis Vlasenko, fingerprint
   `C9E9416F76E610DBD09D040F47B70C55ACC9965B`), taken from
   keyserver.ubuntu.com; no keyserver is contacted during the build.

It then builds with `make defconfig` plus `CONFIG_STATIC=y` in an Alpine
container, with the `tc` applet turned off because current kernel headers
no longer carry the CBQ definitions it uses, and smoke-tests the result:
the version banner, the applets listed in `build.sh`, static linking
(no interpreter and no shared-library dependency; the binary is a static
PIE), and a `tar.xz` round trip through `tar -xJf`, `tar -xf`, and
`unxz | tar`. Each architecture is built and tested on a native runner.

## Build a new BusyBox release

Nothing runs on a schedule.

1. From <https://busybox.net/downloads/>, take the hash published beside
   the new tarball and add one line to `sha256sums`:
   `<sha256>  busybox-<version>.tar.bz2`
2. Save the published signature as `sigs/busybox-<version>.tar.bz2.sig`.
3. Commit and push.
4. Tag and push the tag: `git tag v<version> && git push origin v<version>`

The workflow builds both architectures and publishes the release with the
archives and `SHA256SUMS`. `gh workflow run build.yml -f version=<version>`
builds without publishing unless `-f publish=true` is given.

## Verify a download

```
sha256sum -c SHA256SUMS
```

The hashes are computed in the release job over the finished archives. The
build log of the tagged run shows the source checks and smoke tests.

## License

BusyBox is GPLv2; see `LICENSE` inside each archive. The binaries are
built from the unmodified upstream release source, linked statically;
the corresponding source is the upstream tarball named in
`build-info.txt`. The scripts in this repository are MIT-licensed
(`LICENSE`).
