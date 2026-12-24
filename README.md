# ft_linux: LFS 13.1-systemd on VirtualBox (x86_64, legacy BIOS)

Builds a bootable Linux From Scratch system onto a **second VirtualBox disk (VDI)** from an Ubuntu/Debian build VM.
The project is exactly three files, kept in the same folder:

| File | Role |
|---|---|
| `setup.sh` | dispatcher: disk, sources, chapters 5-7, 9, 10, mounts, chroot. The chapter 5/6 worker is embedded. |
| `ft_linux_chapter8.sh` | Chapter 8 (final system packages). `setup.sh build-chapter8` copies it to `/root/.ft-linux-chapter8.sh` in the target and runs it in the chroot. |
| `README.md` | this guide |

Decisions: Ubuntu x86_64 build VM; LFS root `/lfs`; target disk layout p1 1 GiB ext4 `/boot`, p2 2 GiB swap, p3 rest ext4 `/`
(MBR, GRUB `i386-pc`, **EFI disabled** in VirtualBox); temporary host account `lfs` (chapters 5-6 only, not a sudoer);
final login `anajmi` and hostname `anajmi` (defaults), created **inside** the new system in chapter 10;
kernel `7.1.8` -> `/boot/vmlinuz-7.1.8-anajmi`, sources in `/usr/src/kernel-7.1.8`.

---

## 0. Golden rules

1. Work as **root** in one shell (`sudo -i`). Re-export the variables (section 2) in every new shell.
2. Run **one** `setup.sh` command at a time.
3. `disk-prepare` erases a whole disk. Never run it to "resume".
4. After `Ctrl+C`, a crash or before shutting down: `./setup.sh umount`.
5. Take backups after chapter 7 and after chapter 8 (section 9).
6. Never run an old notes file such as `setup(3).sh`.

---

## 1. VirtualBox preparation

1. Power off the Ubuntu build VM.
2. Settings -> Storage: add a **second** dynamically allocated VDI, 40-64 GB (keep the Ubuntu disk).
3. Give the build VM 4+ CPUs and 6+ GB RAM (chapter 8 takes hours; more cores = faster).
4. Boot Ubuntu, then:

```bash
sudo -i
cd /path/to/ft_linux/src          # folder with setup.sh and ft_linux_chapter8.sh
chmod +x setup.sh ft_linux_chapter8.sh
```

---

## 2. Variables (every new root shell)

```bash
export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export LFS=/lfs
export DISK_DEVICE=/dev/sdb        # WHOLE second disk: verify with lsblk, it may be sdc!
export LOGIN=anajmi                # final user; also kernel suffix
export HOSTNAME_LFS=anajmi         # hostname (subject: your 42 login)
export KVER=7.1.8
export JOBS="$(nproc)"
```

Check the disk before anything destructive:

```bash
./setup.sh disk-list
lsblk -o NAME,PATH,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL
```

---

## 3. Full build from scratch (new empty VDI)

```bash
./setup.sh host-check
./setup.sh host-deps
./setup.sh host-check                      # must be clean now
./setup.sh disk-prepare "$DISK_DEVICE"     # DESTRUCTIVE: type the ERASE /dev/... confirmation
./setup.sh sources                         # download + MD5 check into /lfs/sources (resumable)
./setup.sh prepare                         # layout + temporary 'lfs' user
./setup.sh build-chapter5                  # cross toolchain
./setup.sh build-chapter6                  # temporary tools
./setup.sh check-toolchain                 # must pass before chroot
./setup.sh build-chapter7                  # chroot tools
```

Backup now (section 9), then:

```bash
./setup.sh build-chapter8                  # the long one
./setup.sh check-final
```

Backup again, then:

```bash
./setup.sh build-chapter9                  # fstab, network, hostname, locale
./setup.sh build-chapter10                 # kernel, GRUB, user creation (asks passwords)
./setup.sh check-final
./setup.sh umount
```

`./setup.sh finalize` = chapter 9 then chapter 10.

**Continuing an existing build** (chapters 5-6 already done): do **not** run `disk-prepare`, `prepare`, `build-chapter5`
or `build-chapter6` again. Start with:

```bash
./setup.sh mount "$DISK_DEVICE"
./setup.sh check-toolchain
```

and continue with the next chapter.

---

## 4. What each stage does

| Stage | Result | Resume behaviour |
|---|---|---|
| `host-deps` / `host-check` | host packages and tool versions | idempotent |
| `disk-prepare` | MBR table, ext4 `/boot`, swap, ext4 `/`, mounted on `/lfs` | destructive, run once |
| `sources` | official 13.1-systemd list, `wget --continue`, MD5 verified | re-run fetches only what is missing |
| `prepare` | `$LFS` tree, user `lfs`, its `.bashrc` | idempotent, run once |
| `build-chapter5/6` | run as `lfs`; markers in `/lfs/.ft-linux-build-state/`, logs in `/lfs/logs/` | finished packages skipped |
| `build-chapter7` | chroot tree, essential files, `tester` user, gettext/bison/perl/python/texinfo/util-linux, cleanup, `/tools` removed | safe to re-run, rebuilds all of it (short) |
| `build-chapter8` | runs `ft_linux_chapter8.sh` in the chroot | per package, see below |
| `build-chapter9` | `/etc/fstab` (UUIDs), systemd-networkd DHCP, hostname, hosts, locale, tty1 getty, `/etc/shells`, resolver link | marker `chapter9.done` |
| `build-chapter10` | kernel built from `linux-$KVER.tar.xz`, moved to `/usr/src/kernel-$KVER`, installed as `/boot/vmlinuz-$KVER-$LOGIN`, `grub.cfg` (boot UUID + root PARTUUID), `grub-install --target=i386-pc` on the target disk, `tester` removed, user `$LOGIN` created, passwords asked | skips the kernel build if the kernel is already installed |
| `check-final` | verifies the final system and its pieces | read-only |
| `chroot` | interactive shell in the target; mounts removed on exit | - |

### Chapter 8 in detail

* Packages are built in book order, **without test suites** and without stripping.
* No versions are hard-coded: tarballs and patches are found by glob in `/lfs/sources` (Python's patch is applied with
  `patches Python`).
* Edition detection: a `sysvinit-*` tarball selects the SysV recipe set (udev only, Sysklogd, SysVinit); otherwise (13.1
  systemd list) full Systemd and D-Bus are built. Optional packages with no tarball are skipped with a warning.
* State inside the target: `/var/lib/ft-linux/chapter8.done` (one key per finished package).
  Logs: `/var/log/ft-linux-ch8/<package-key>.log`. From the host: `/lfs/var/lib/ft-linux/` and `/lfs/var/log/ft-linux-ch8/`.
* Manual run (optional, e.g. to watch it live): `./setup.sh chroot`, then `/root/.ft-linux-chapter8.sh`
  (copied there by `build-chapter8`; if it is missing, run `./setup.sh build-chapter8` once or copy the file yourself), then `exit`.

---

## 5. Stop now, continue later

* Between stages there is nothing to do: everything is on the VDI.
* Interrupted a stage: press `Ctrl+C` once, wait, then `./setup.sh umount`. The package that was running restarts from
  scratch next time; finished ones are skipped.
* New day / new shell / after reboot:

```bash
sudo -i
cd /path/to/ft_linux/src
# re-export the variables of section 2
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS      # disk letters can change when disks are added/removed
./setup.sh mount "$DISK_DEVICE"
./setup.sh build-chapterN                  # the stage you were in
```

* Before powering off the build VM: `./setup.sh umount` and `sync`.

---

## 6. A stage failed: diagnose and retry

1. Find the **first** error, not the last line:
   * chapters 5/6: `ls -t /lfs/logs | head`, then `less /lfs/logs/<newest>`
   * chapter 8: `ls -t /lfs/var/log/ft-linux-ch8 | head`, then `less` the newest log
2. Fix the cause. `./setup.sh umount`. Re-run the same command.

| Symptom | Fix |
|---|---|
| `No space left on device` | `df -h /lfs`; free space or enlarge the VDI (section 10) |
| missing archive / `no tarball for ...` | `./setup.sh mount "$DISK_DEVICE"`, `./setup.sh sources` |
| `... is already mounted` / `target is busy` | `./setup.sh umount`; if still busy `fuser -vm /lfs`, leave chroot shells |
| VM froze or was powered off mid-build | `e2fsck` (section 8), mount, re-run the stage |
| `Syntax error in ...chapter8.sh` | `bash -n ft_linux_chapter8.sh`, fix the edit |
| package fails only on the 13.1 sources | compare its `pkg_*` function in `ft_linux_chapter8.sh` with the LFS 13.1 page, fix, re-run |
| `lfs is not a sudoer` | expected: `lfs` is intentionally unprivileged; use root for `setup.sh` |
| `chroot: command not found` | `./setup.sh host-deps` |
| `/lfs/usr/bin/env` missing | chapter 6 Coreutils incomplete: re-run `build-chapter6`, do not fake the file |

Inspect the target at any time: `./setup.sh chroot` ... `exit`.

---

## 7. Redo something on purpose

**One package, chapters 5/6** (delete its marker, then re-run the chapter):

```bash
ls /lfs/.ft-linux-build-state/
rm /lfs/.ft-linux-build-state/<marker>.done
./setup.sh build-chapter6
```

If later packages depend on it, delete their markers too.

**One package, chapter 8:**

```bash
cat /lfs/var/lib/ft-linux/chapter8.done            # keys look like gcc-_0-9__
sed -i '/^gcc-_0-9__$/d' /lfs/var/lib/ft-linux/chapter8.done
./setup.sh build-chapter8
```

**All of chapter 8** (best after restoring the chapter-7 backup):

```bash
rm -f /lfs/var/lib/ft-linux/chapter8.done
./setup.sh build-chapter8
```

**Chapters 9 and 10:**

```bash
rm -f /lfs/var/lib/ft-linux/chapter9.done /lfs/var/lib/ft-linux/chapter10.done
./setup.sh build-chapter9 && ./setup.sh build-chapter10
```

To rebuild only the kernel: remove `/lfs/boot/vmlinuz-$KVER-$LOGIN`, then `./setup.sh build-chapter10`.

**Everything from zero:** `./setup.sh umount`, then section 3 from `disk-prepare`. This destroys the VDI contents; copy
`/lfs/sources` somewhere first if you want to keep the downloads.

---

## 8. Corruption handling

* **Bad / truncated source archive** (MD5 error, `tar: unexpected end of file`):
  `rm /lfs/sources/<file>; ./setup.sh sources`.
* **Filesystem errors on the LFS disk** (after a crash): never repair while mounted.

```bash
./setup.sh umount
e2fsck -f ${DISK_DEVICE}3      # root
e2fsck -f ${DISK_DEVICE}1      # /boot
./setup.sh mount "$DISK_DEVICE"
```

* **Disk letter changed** (`sdb` -> `sdc`): check `lsblk`, then `export DISK_DEVICE=/dev/sdc`.
* **Suspicious or half-installed system** (chapter 7 or 8): restore the backup of section 9 and re-run the chapter.
* **Stale mounts**: `./setup.sh umount`, then `findmnt | grep /lfs` must show only `/lfs` and `/lfs/boot`.

---

## 9. Backups

With no chroot open:

```bash
./setup.sh umount; ./setup.sh mount "$DISK_DEVICE"
cd /lfs
tar --exclude=./sources -cJpf ~/lfs-after-ch7.tar.xz .      # same idea after chapter 8: lfs-after-ch8.tar.xz
```

Restore:

```bash
./setup.sh mount "$DISK_DEVICE"
cd /lfs && rm -rf ./* ./.[!.]*
tar -xpf ~/lfs-after-ch7.tar.xz
./setup.sh sources                      # the backup excluded /lfs/sources
```

Whole-disk backup (fastest rollback): power off the VM and clone the VDI
(`VBoxManage clonemedium disk lfs.vdi lfs-backup.vdi`).
Submission checksum required by the subject: `shasum < disk.vdi`. Keep the VDI for the defense.

---

## 10. VDI too small

Power off, `VBoxManage modifymedium disk lfs.vdi --resize 61440`, then from the build VM with the LFS disk unmounted
grow partition 3 (`parted`/`growpart`) and `resize2fs ${DISK_DEVICE}3`. Back up first.

---

## 11. Boot the new distribution

Shut the build VM down. Create a **new** VM: Linux 64-bit, 2-4 GB RAM, **EFI disabled**, SATA controller with the LFS
VDI as the first/only disk, network Intel PRO/1000 MT Desktop (82540EM), NAT. Start it, wait for GRUB, log in as
`anajmi` (or root) with the passwords entered in chapter 10.

Offline fixes (wrong password, bad grub.cfg): boot the Ubuntu build VM with the LFS VDI as a second disk,
`./setup.sh mount "$DISK_DEVICE"`, `./setup.sh chroot`, fix, `exit`, `./setup.sh umount`.

| Symptom | Cause / fix |
|---|---|
| "No bootable medium" | EFI enabled in the VM, or the LFS VDI not first in boot order |
| `rescue>` prompt | GRUB not installed: rerun `build-chapter10` from the build VM |
| kernel panic, root not found | `ATA`, `SATA_AHCI`, `SCSI`, `BLK_DEV_SD`, `EXT4_FS` must be `=y`; check PARTUUID/UUID in `/boot/grub/grub.cfg` with `blkid` |
| no network | use the Intel PRO/1000 adapter; `networkctl`, `journalctl -u systemd-networkd` |
| `tester` or unexpected users | chapter 10 removes `tester`; check `getent passwd` |

---

## 12. Final checklist (subject)

Run inside the booted system:

```bash
uname -r                      # 7.1.8-anajmi  (kernel version contains your login)
hostname                      # your 42 login
ls -l /boot                   # vmlinuz-7.1.8-anajmi (name: vmlinuz-<version>-<login>)
ls /usr/src                   # kernel-7.1.8
lsblk -f                      # >= 3 partitions: /, /boot, swap
systemctl status systemd-udevd   # kernel module loader (udev)
systemctl --version           # central init/management (systemd)
ip a; ping -c1 linuxfromscratch.org   # internet
```

Optional package presence tests (from the repo): copy `ft_linux_basic.sh` / `ft_linux_others.sh` into the VM and run
them. `ft_linux_others.sh` also greps for tools that the 13.1-systemd package list does not contain (see section 13).

For the defense: `shasum < disk.vdi`, keep the VDI.

---

## 13. Known gaps (read before the defense)

* The subject lists **Check, Intltool, XML::Parser, Sysklogd, Sysvinit** and requires **curl or wget** to download sources.
  The 13.1-systemd list has no Sysvinit/Sysklogd (systemd is the central manager), and no Check/Intltool/XML::Parser.
  Put their tarballs into `/lfs/sources` *before* `build-chapter8` and the script builds XML::Parser and Intltool by itself;
  Check and curl/wget are built after the first boot (BLFS):

  1. download the tarballs on the build VM into `/lfs/sources` (or with `wget` inside LFS once available);
  2. `./setup.sh chroot` and build in this order: libunistring, libidn2, libpsl, libtasn1, p11-kit, make-ca, wget, curl
     (BLFS pages for 13.1-systemd give the exact commands; they depend on OpenSSL, which is 4.x in 13.1: if a package
     fails on removed OpenSSL APIs, look for a BLFS patch/flag as done for Python).
* **GUI / GNOME**: not part of this build. GNOME is BLFS (Xorg or Wayland, Mesa, fonts, D-Bus session, display manager,
  GNOME itself: hundreds of packages). After the first successful boot and a VDI backup, follow the BLFS 13.1-systemd
  book; validate Xorg with a light window manager before attempting GNOME.
* `bash -n` and `help` checks are syntax checks only: the full build must be validated on your VM.

References: LFS 13.1-systemd <https://www.linuxfromscratch.org/lfs/view/13.1-systemd/> ,
BLFS <https://www.linuxfromscratch.org/blfs/view/13.1-systemd/>
