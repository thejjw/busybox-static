# BusyBox (static musl) for recovery use

This is a Linux program. It does not run on Windows or Windows PE; it does run
under WSL 2. On Windows PE, read BusyBox.txt in Notepad (it has LF line
endings, which Notepad before Windows 10 1809, older PE images included,
shows as one line): it ships inside the release archive, and online it is
https://github.com/thejjw/busybox-static/releases/download/v1.38.0/BusyBox.txt
(online release files download rather than display in the browser). To check a
download on Windows PE, run "certutil -hashfile FILE SHA256" if that command
is present on the image; it is not on every PE build.

This page explains what the binary can do and how to use it in a recovery
situation. The build checks the applet names in "Useful applets for recovery"
and in the Limits section, the "No entry:" and "Not included:" lists, the
example below, the version strings and hashes, and a few statements that
depend on the configuration or on how the binary answers; everything else is
prose that no check covers.

## What BusyBox is

One executable that acts as several hundred small Unix tools. Each tool is an
applet; you pick it by name after "./busybox", or by calling a symlink named
after it. The applets cover the everyday jobs (files, text, archives, disks,
networking, processes) with the common options, not every option of the
full-size tools. Nothing is installed and nothing is configured: copy the
file, make it executable, run it.

## Running applets

Unpack the release archive and change into its directory:

    tar -xzf busybox-1.38.0-x86_64-linux-musl.tar.gz
    cd busybox-1.38.0-x86_64-linux-musl

The rest of this page assumes you are in the directory that holds the binary,
so every BusyBox applet on this page is called as "./busybox APPLET"; host
commands (cp, cd, chmod, grep, less, man) appear only where a host normally
has them. Try the binary where it is first:
exFAT mounts often show 0755 and it simply runs. Otherwise copy it to a
filesystem that allows execution, $HOME first (on a live system the home
directory is usually executable), then /dev/shm, and change there:

    cp /media/usb/busybox-1.38.0-x86_64-linux-musl/busybox "$HOME/"
    cd "$HOME" && chmod 755 ./busybox

List the applets of this build:

    ./busybox --list

Troubleshooting: "Exec format error" means the wrong architecture for this
machine; check the output of "uname -m" (x86_64 or aarch64) against the archive
name. 32-bit systems are unsupported. "Permission denied" when running means
either that the mount forbids execution (noexec) or that the mount shows the
file without an execute bit (some exFAT and FAT mounts; chmod cannot change
that there): copy it to $HOME or, if that fails, to /dev/shm, and chmod 755
there.

Help for one applet, piped into a pager:

    ./busybox --help APPLET 2>&1 | less

If the system has no less, use the one inside BusyBox:

    ./busybox --help tar 2>&1 | ./busybox less

"--help APPLET" never runs the applet, so it is safe for every applet, including
reboot and poweroff. Never run an applet bare just to see its usage. It answers
"No help available" for the applets on the "No entry:" line below.

To run applets by their plain names, create symlinks in a directory of yours
and put that directory on PATH. Always pass the directory, append it to PATH
(never prepend, or the host's own tools get shadowed for the rest of the
session), and note that the install needs /proc mounted:

    ./busybox mkdir -p "$HOME/bb" && ./busybox --install -s "$HOME/bb"
    PATH="$PATH:$HOME/bb"

Inside "./busybox sh", plain command names run the host's tools, or nothing on a
minimal system, for every command that is not a shell built-in (echo, printf,
test, cd and the like always run BusyBox's own code): this build's shell does
not prefer BusyBox's own applets. So either put the directory on PATH as above,
or call "./busybox APPLET".

The same usage text is in BusyBox.txt in the extracted directory; read it with
less or, on Windows, Notepad. busybox.1 there is the same reference as a man
page (after the copy above, give its path into the extracted directory):

    man -l busybox.1

That needs man-db or mandoc. BusyBox's own man applet needs groff, which a
minimal system rarely has; on such a system use BusyBox.txt instead.

## What this build includes

The binary is fully static (musl), so it runs on any Linux of its architecture
with no libraries at all, and it is a static PIE. It was built from upstream's
default configuration with two changes: static linking, and the tc applet
(traffic control) left out. The applets have fewer options than the GNU tools,
and BusyBox's xz only decompresses, so making a .tar.xz needs another xz.

User and group names come only from /etc/passwd, /etc/group and /etc/shadow,
never from LDAP or sssd. Hostnames resolve only through /etc/hosts and
/etc/resolv.conf, no mDNS and no NSS modules. "sh" is BusyBox ash, not bash:
"[[" exists, arrays do not, so bash snippets may fail. The "LIBC NSS" section
of the generated reference is about glibc and does not apply here.

wget over HTTPS uses the "openssl" command when one is installed and then
checks that the server's certificate chains to a trusted CA and was issued for
that host name (a system without CA certificates fails; "--no-check-certificate"
turns the checks off); without openssl it encrypts but does not check the
server. Verify checksums either way.

No entry: `ascii`, `dnsdomainname`, `egrep`, `false`, `fgrep`, `linux32`,
`linux64`, `linuxrc`, `lsscsi`, `lsusb`, `pipe_progress`, `test`, `tree`,
`true`, `[` and `[[` have no entry in the generated reference because they
carry no usage text of their own, and none in upstream's page either, which
is generated the same way.

egrep and fgrep still work despite having no entry; their options are those of
grep (egrep is grep -E, fgrep is grep -F).

The common test operators, for test and the brackets, are summarized below.

    -e -f -d -x           exists, plain file, directory, executable
    -s -z -n              non-empty file, empty string, non-empty string
    = !=                  strings equal, strings differ
    -eq -ne -lt -gt       numbers equal, not equal, less, greater
    ! -a -o               not, and, or

### Limits for recovery use

`mke2fs` and `mkfs.ext2` create only ext2 file systems, without a journal.
`fsck` contains no checker of its own: it runs an external "fsck.TYPE" program
if the system has one, in which case that program, not BusyBox, does the work
(most live systems ship e2fsprogs); otherwise it reports that it cannot find
the helper and checks nothing, and still exits 0, so do not rely on its exit
status (the exact message varies by host).

Not included: `e2fsck`, `mkfs.exfat`, `mkfs.ntfs`, `cryptsetup`, or any LVM
tools; an ext4 root therefore needs e2fsck from elsewhere.

This build cannot create or repair NTFS or exFAT volumes; whether such volumes
mount read-write depends on the running kernel's drivers (exfat, ntfs3), not on
this binary. `fsck.minix` is the only checker built in (Minix only). `fdisk`
does not read GPT partition tables (it shows the protective "ee EFI GPT" entry
of the first sector) and writing with it overwrites that protective MBR and
leaves the GPT inconsistent: on a GPT disk use it to look ("fdisk -l"), never
to write.

## Useful applets for recovery

The build checks that every name here is an applet of this build. applets.txt
next to the binary is the full list with install paths.

Archives and compression: `tar`, `gzip`, `bzip2`, `xz`, `unzip`, `cpio`, `zcat`.

Files: `ls`, `cp`, `mv`, `rm`, `mkdir`, `ln`, `find`, `grep`, `sed`, `awk`,
`sort`, `diff`, `wc`, `dd`, `chmod`, `chown`, `du`, `df`, `stat`, `vi`, `less`.

Disks and mounts: `fdisk`, `blkid`, `mount`, `umount`, `mkfs.ext2`, `losetup`,
`fsck.minix`.

Networking: `ip`, `ifconfig`, `route`, `ping`, `wget`, `nslookup`, `nc`,
`tftp`, `httpd`, `telnet`, `udhcpc`.

Processes and memory: `ps`, `top`, `kill`, `free`, `uptime`, `watch`.

System: `dmesg`, `mdev`, `insmod`, `rmmod`, `switch_root`, `reboot`,
`poweroff`, `hwclock`.

Users: `passwd`, `su`, `login`, `whoami`, `id`.

## Reading the full reference

Inside the release archive, next to the binary: BusyBox.txt (the whole
reference as plain text), busybox.1 (the same as a man page), BusyBox.html
(the same for a browser) and applets.txt (every applet with its install path).
They are generated by the same build as the binary, so the reference files
describe exactly the applets and options this binary has, except that the
applets under "No entry:" above have no description; applets.txt lists every
applet.

Online, the same files are attached to the release page (with DOCS-SHA256SUMS
over the four standalone files):
https://github.com/thejjw/busybox-static/releases/tag/v1.38.0
for example https://github.com/thejjw/busybox-static/releases/download/v1.38.0/BusyBox.txt
and, for the current release whatever it is,
https://github.com/thejjw/busybox-static/releases/latest/download/BusyBox.txt
Upstream's reference, https://busybox.net/BusyBox.html, may list applets and
options not in this build and may describe a different BusyBox version.

To verify a download, use the host's checker first: "sha256sum -c
--ignore-missing SHA256SUMS" on a Linux system with GNU coreutils, or certutil
on Windows PE. A BusyBox binary cannot vouch for the archive it came from,
but a BusyBox you already have and trust (for example an earlier one on your
kit, never the one inside the archive being checked) can check a download.
In the directory that holds the archive and SHA256SUMS, select the line
first, because its sha256sum has no --ignore-missing:

    grep x86_64 SHA256SUMS | ./busybox sha256sum -c

(aarch64 for the other archive; "./busybox" is the trusted one you already
have, so give its path if it is not in that directory.)

## Example: unpacking a .tar.xz

With the binary in the current directory, extract archive.tar.xz into out/.
The tar -xJf line is the usual form. The first alternative relies on tar
recognising the format by itself; the second works even when tar has no xz
support of its own, as long as the unxz applet is present (all three work
here).

```sh
./busybox mkdir -p out
./busybox tar -xJf archive.tar.xz -C out
# alt: ./busybox tar -xf archive.tar.xz -C out
# alt: ./busybox unxz -c archive.tar.xz | ./busybox tar -x -C out
```

The build extracts this block from the page and runs all three forms, so it
stays true to the binary.

## License, source and redistribution

The generated reference (BusyBox.txt, busybox.1, BusyBox.html) is BusyBox's own
documentation, licensed under GPL version 2. BusyBox's own source for the
binary is the unmodified upstream release tarball, sources/busybox-1.38.0.tar.bz2
at tag v1.38.0 of https://github.com/thejjw/busybox-static, also attached to
the release next to the binaries with its signature and hash; upstream
publishes it at https://busybox.net/downloads/ and its sha256 is
34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2.
The signature is by the BusyBox maintainer's key, fingerprint
C9E9416F76E610DBD09D040F47B70C55ACC9965B, which the build checks before
compiling.

Anyone who copies the binary onward, such as a recovery kit, is a distributor
under GPL section 3 and should keep the BusyBox source tarball together with
config, build.sh, build.yml, LICENSE and LICENSE.musl from the archive.

Not in the release: the source of the runtime code that the binary statically
links from Alpine packages. build-info.txt lists, from the link map, the object
files loaded and the archives searched, marking the archives whose members
were actually included, each with the Alpine package that owns it, plus the
fortify-headers package (header-only inline code, 0BSD, so it has no archive
in the map). Among them are musl (MIT, notice in LICENSE.musl) and GCC runtime
objects (crtbegin and crtend always, libgcc members where the map shows them;
GPLv3 with the GCC Runtime Library Exception,
https://www.gnu.org/licenses/gcc-exception-3.1.html). Their source is the
upstream release tarball named in Alpine's aports recipe for each owning
package recorded in build-info.txt (musl in main/musl, gcc in main/gcc), plus
the patches kept beside that recipe; recipe and patches for each package
version-release (the -rN revisions are on build-info.txt's "toolchain
packages" line) are in the aports git history at
https://gitlab.alpinelinux.org/alpine/aports, and the tarballs come from
upstream. A redistributor who wants to accompany the binary with the complete
corresponding source must add it; this page does not claim the release alone
is sufficient.

build.sh, build.yml and this page are MIT-licensed:

    Copyright (c) 2026 @thejjw

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
