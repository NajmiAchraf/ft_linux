# ft_linux: LFS 13.1-systemd on VirtualBox (x86_64)

This README documents the single-file `setup.sh` workflow for the existing ft_linux build. The target is **Linux From Scratch 13.1-systemd, x86_64**, installed on a separate VirtualBox VDI with a **DOS/MBR partition table and legacy BIOS boot**.

The important project constraint is to continue from the already-working Chapters 5 and 6. Do not start over, clean `/lfs`, repartition the target VDI, or rebuild Chapters 5 and 6 unless you intentionally want to restart the project.

## 1. Project context and decisions

- Build environment: Ubuntu x86_64 VM.
- Target: separate VirtualBox virtual disk (VDI), not the Ubuntu system disk.
- LFS root: `/lfs`.
- LFS release/configuration: `13.1-systemd`.
- Disk layout: partition 1 is ext4 `/boot`, partition 2 is swap, partition 3 is ext4 `/`.
- Boot mode: legacy BIOS, GRUB target `i386-pc`, EFI disabled in VirtualBox.
- Temporary build account: host-side `lfs`, used only for Chapters 5 and 6. It is not a sudoer and is not the final LFS login.
- Final LFS login: `anajmi` by default, created inside the installed LFS system during Chapter 10.
- Hostname: `anajmi` by default.
- Kernel source expected: `linux-7.1.8.tar.xz` by default.

`setup.sh` is self-contained. The Chapter 5/6 worker and Chapter 8 instruction generator are embedded in it and written under `/lfs/.ft-linux-build-state/` when needed. You do not need a separate `scripts/` directory, helper download, Makefile, or ZIP extraction to run the build.

## 2. Important files from the earlier work

- `setup.sh` is the executable dispatcher and the only script you need to run.
- `setup(3).sh` is a reference/notes file containing LFS notes and command material. It is not the current executable dispatcher and must not be run as `./setup(3).sh`.
- `README_aceyzz.md` is an older ARM64/SysVinit-oriented guide. Its package recipes and kernel/boot configuration are not directly compatible with this x86_64/systemd target. Do not copy its recipes into this build.

The package versions and commands must remain aligned with LFS 13.1-systemd, not the older ARM64/SysVinit reference.

## 3. Script configuration

The defaults in `setup.sh` are:

| Variable | Default | Purpose |
|---|---|---|
| `LFS` | `/lfs` | Existing LFS root mount |
| `DISK_DEVICE` | `/dev/sdb` | Additional VirtualBox VDI. Verify it first. |
| `LOGIN` | `anajmi` | Permanent user inside the target LFS system |
| `HOSTNAME_LFS` | `anajmi` | Hostname of the installed system |
| `KVER` | `7.1.8` | Linux kernel source version |
| `JOBS` | `nproc` | Parallel build jobs |

Set the disk variable once in the root shell so every separate command uses the same VDI. Replace `/dev/sdX` with the actual whole-disk device identified using `lsblk`:

```bash
sudo -i
cd /path/to/ft_linux
export PATH=$PATH"/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games:/snap/bin"
export LFS=/lfs
export DISK_DEVICE=/dev/sdb
export LOGIN=anajmi
export HOSTNAME_LFS=anajmi
export KVER=7.1.8
export JOBS="$(nproc)"
```


Do not assume the target is `/dev/sdb`. Check the size, model, partitions, and mount points:

```bash
./setup.sh disk-list
lsblk -o NAME,PATH,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL
```

## 4. Continue from the existing Chapters 5 and 6

If Chapters 5 and 6 have already completed successfully, **do not** run any of the following again:

```bash
./setup.sh disk-prepare ...
./setup.sh prepare
./setup.sh build-chapter5
./setup.sh build-chapter6
```

`disk-prepare` is destructive. `prepare` recreates host-side build setup. Chapters 5 and 6 are already present in `/lfs` and should be preserved.

Mount the existing target partitions:

```bash
./setup.sh mount "$DISK_DEVICE"
./setup.sh check-toolchain
```

The toolchain check should find the cross compiler under `/lfs/tools/bin`, target `/usr/bin/env`, target Bash, and target Glibc. If it fails, stop and inspect the reported missing path. Do not continue into the chroot stages with an incomplete Chapter 6 toolchain.

If source archives are missing, the script can fetch the official LFS 13.1-systemd source list and checksums:

```bash
./setup.sh sources
```

This command needs network access and downloads into `/lfs/sources`. It uses `wget --continue` and verifies the archives with the official MD5 list. Do not remove the existing sources directory just to rerun it.

## 5. Chapter 7: entering chroot and building additional temporary tools

Run:

```bash
./setup.sh build-chapter7
```

This stage runs inside the target chroot. It performs the ownership transition away from the temporary host-side `lfs` account, creates the required filesystem directories and essential account files, creates the temporary `tester` account used by later package tests, builds the Chapter 7 temporary tools, removes temporary documentation/libtool files, and removes `/tools` after the temporary-tool phase.

The wrapper mounts the required virtual filesystems for the duration of the chroot command and unmounts them when the stage exits. It does not create the permanent `anajmi` login. That account is created inside the target during Chapter 10.

If Chapter 7 fails, read the first failing command and the missing archive/version carefully. Fix the cause, then rerun the stage. Do not delete `/lfs` or repeat Chapters 5 and 6 to work around a Chapter 7 failure.

## 6. Chapter 8: installing the basic system software

Run:

```bash
./setup.sh build-chapter8
```
It will copy `ft_linux_chapter8.sh` into `/root/.ft_linux_chapter8.sh` inside the target and then execute it. The script will download the Chapter 8 package pages from the official LFS 13.1-systemd book, extract the command blocks, and run them in order.

Enter the chroot with if not already done:
```bash
./setup.sh chroot
```

Go to /root and run:
```bash
cd /root
./.ft_linux_chapter8.sh
```

# Then exit the chroot.

Chapter 8 is the main installation of the final system packages. It is not a manual chroot session and it is not replaced by a package-name checklist.

The embedded Chapter 8 generator:

1. Retrieves the Chapter 8 index and package pages from the official LFS 13.1-systemd book. The first run therefore needs network access unless the pages are already cached.
2. Collects the book's command blocks in the package-page order.
3. Generates a shell runner and checks it with `bash -n` before execution.
4. Runs the generated commands as root inside the LFS chroot.
5. Records completed package pages in `/var/lib/ft-linux/chapter8.done` inside the target. Completed pages are skipped on a later run; the page that fails is not marked complete.

The downloaded book pages are cached in `/var/cache/ft-linux/chapter8-book` inside the target. The package source archives and patches must exist in `/lfs/sources`; use `./setup.sh sources` if the required source set has not been downloaded.

If a package page fails, fix the actual error and rerun:

```bash
./setup.sh build-chapter8
```

Do not remove the completion ledger unless you deliberately want to run all Chapter 8 pages again. Do not treat a successful generator syntax check as proof that all package builds or tests have succeeded.

Official reference: [LFS 13.1-systemd, Chapter 8: Installing Basic System Software](https://www.linuxfromscratch.org/lfs/view/13.1-systemd/chapter08/chapter08.html).

## 7. Chapter 9: configuring the system

After Chapter 8 completes, run:

```bash
./setup.sh check-final
./setup.sh build-chapter9
```

Chapter 9 writes the target's configuration using the actual partition UUIDs:

- `/etc/fstab` for root, `/boot`, and swap;
- systemd-networkd DHCP configuration for the VirtualBox network interface;
- hostname and `/etc/hosts`;
- locale configuration;
- the tty1 getty no-clear override;
- `/etc/shells` and the systemd-resolved resolver symlink;
- offline enablement of `systemd-networkd` and `systemd-resolved`.

The stage creates `/var/lib/ft-linux/chapter9.done` only after the configuration has been written. It does not build the kernel or install GRUB.

## 8. Chapter 10: building the kernel and installing the bootloader

Run:

```bash
./setup.sh build-chapter10
```

This stage requires Chapter 9's completion marker, a mounted target `/boot`, the Chapter 8 system, and `/lfs/sources/linux-$KVER.tar.xz`. It:

- extracts the configured Linux kernel source into `/usr/src` inside the target;
- configures a kernel for the x86_64 VirtualBox target, including ext4, disk, and network support;
- compiles and installs the kernel and modules;
- writes the kernel files and GRUB configuration under `/boot`;
- installs GRUB to the selected target VDI using `--target=i386-pc`;
- removes the temporary `tester` account;
- creates the permanent `$LOGIN` account inside the target and prompts for its password and the root password.

The script checks that the target disk is not the running Ubuntu system disk before installing GRUB. It does not repartition or format the disk during Chapters 9 or 10.

VirtualBox must boot this target VDI in **legacy BIOS mode**. Disable EFI in the VM settings for this MBR/`i386-pc` configuration.

## 9. Complete continuation command sequence

For the already-built Chapters 5 and 6, the continuation is:

```bash
# Run from the root shell with DISK_DEVICE exported as shown above.
./setup.sh mount "$DISK_DEVICE"
./setup.sh check-toolchain
./setup.sh build-chapter7
./setup.sh build-chapter8
./setup.sh check-final
./setup.sh build-chapter9
./setup.sh build-chapter10
./setup.sh check-final
./setup.sh umount
```

`./setup.sh finalize` is also available as a convenience command. It runs Chapter 9 and then Chapter 10. Use the separate commands above when you want to stop, inspect, or retry between chapters.

After `umount`, shut down the Ubuntu build VM, set the LFS VDI as the boot disk in VirtualBox, and start the VM. The Ubuntu VDI should not be the first boot disk if you intend to boot directly into the new LFS system.

## 10. Starting from a completely new target disk (not the current continuation path)

This section is only for a genuinely new, empty target VDI. It is **not** part of the continuation workflow for your existing Chapters 5 and 6.

```bash
./setup.sh host-check
./setup.sh host-deps
./setup.sh disk-list
./setup.sh disk-prepare "$DISK_DEVICE"
./setup.sh sources
./setup.sh prepare
./setup.sh build-chapter5
./setup.sh build-chapter6
```

`disk-prepare` erases every partition and all data on the selected disk. The script prints the disk size/model and requires typing the exact confirmation string `ERASE /dev/...`. Never use it against the Ubuntu system disk or an existing LFS disk.

The temporary host-side `lfs` account is not a sudoer. The script does not add it to sudo or grant it administrative privileges.

## 11. Command reference

```text
./setup.sh help
./setup.sh host-check
./setup.sh host-deps
./setup.sh disk-list
./setup.sh disk-prepare /dev/sdX   # destructive, only for a new target VDI
./setup.sh mount /dev/sdX
./setup.sh umount
./setup.sh sources
./setup.sh prepare                # initial setup only, before Chapters 5 and 6
./setup.sh enter-lfs              # manual host-side lfs shell, if needed
./setup.sh build-chapter5         # initial build only
./setup.sh build-chapter6         # initial build only
./setup.sh check-toolchain
./setup.sh build-chapter7
./setup.sh build-chapter8
./setup.sh build-chapter9
./setup.sh build-chapter10
./setup.sh check-final
./setup.sh chroot                 # manual chroot shell, optional
./setup.sh finalize               # Chapter 9 then Chapter 10
```

## 12. Safety and validation notes

- Keep the existing `/lfs` root and source tree. Do not clean or reformat them as part of this continuation.
- Verify `DISK_DEVICE` with `lsblk` before any disk operation.
- The safety guard that rejects a non-empty `$LFS` in `disk_prepare` remains commented out as requested. The separate whole-disk, host-root-disk, and mounted-device checks remain active. The explicit destructive confirmation remains active.
- The script mounts and unmounts `/dev`, `/proc`, `/sys`, and `/run` around chroot work. If a command is interrupted, check mountpoints before retrying.
- `bash -n setup.sh` and `setup.sh help` are syntax/interface checks only. The complete package build, live Chapter 8 extraction against the online book, and VirtualBox boot have not been executed in this environment. A full build must be validated on the Ubuntu build VM.
