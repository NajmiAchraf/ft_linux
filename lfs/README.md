# ft_linux: corrected LFS 13.1-systemd workflow (VirtualBox x86_64)

This package reorganizes the supplied `setup(3).sh` notes into a safe, repeatable host/disk/chroot workflow. It uses the supplied `README_aceyzz.md` as a reference for the overall VM + second-disk + mount + source-check approach, but does **not** copy its ARM64/SysV commands into this x86_64/systemd build.

## What this package does and does not do

`setup.sh` automates:

- host prerequisite installation/checking on Ubuntu or Debian;
- identifying and preparing a **second VirtualBox virtual disk**;
- an MBR/BIOS partition layout and mounting it at `/lfs`;
- downloading and MD5-checking the official LFS 13.1-systemd source set;
- creating the temporary host-side `lfs` account and its build environment;
- automatically building all official LFS 13.1-systemd Chapter 5 packages as `lfs` (Binutils pass 1, GCC pass 1, Linux API headers, Glibc, and Libstdc++);
- automatically building all official LFS 13.1-systemd Chapter 6 packages as `lfs` (M4 through GCC pass 2);
- recording per-package completion markers and build logs so a failed stage can be resumed without rebuilding packages already completed;
- checking the Chapter 6 toolchain before chroot;
- entering chroot with `/dev`, `/proc`, `/sys`, and `/run` mounted and reliably cleaning them up;
- checking that the final Chapter 8 system is installed;
- final `/etc/fstab`, network, hostname and locale setup, kernel compilation, GRUB installation, and creation of the permanent LFS login **inside the target LFS system**.

It automatically compiles Chapters 5 and 6 from the official LFS 13.1-systemd instructions. Chapters 7-9 remain book-guided: the supplied `setup(3).sh` contains incomplete material there, and Chapter 8 in that file is only a package list, not the package build instructions. Follow the matching official LFS book for those later chapters. The automation does not claim to build the complete OS by itself.

## Target layout

Use a second VDI, separate from the Ubuntu build VM's system disk. Recommended size: 40-64 GB.

| Partition | Size | Filesystem | Mount |
|---|---:|---|---|
| 1 | 1 GiB | ext4 | `/lfs/boot` |
| 2 | 2 GiB | swap | swap |
| 3 | remaining space | ext4 | `/lfs` |

The helper creates an MBR/DOS partition table and installs GRUB for **legacy BIOS**. In VirtualBox, leave **Enable EFI** disabled for this layout. Use a SATA controller with the new VDI attached. The common VirtualBox Intel PRO/1000 adapter is supported by the kernel configuration prepared by the finalizer.

## 1. Configure VirtualBox

1. Power off the Ubuntu build VM.
2. Open **Settings → Storage**.
3. Add a second virtual hard disk (VDI), dynamically allocated, 40-64 GB.
4. Keep the existing Ubuntu disk attached. Do not replace it.
5. Start Ubuntu and open a terminal.

Become root once for the host and disk operations:

```bash
sudo -i
```

Extract this package somewhere convenient, then `cd` into its directory. For example:

```bash
cd /path/to/ft-linux-corrected
```

## 2. Identify the second disk, do not guess

```bash
./setup.sh host-check
./setup.sh disk-list
```

Read the output carefully. Find the new disk by its size/model and confirm it is the additional VDI. It may be `/dev/sdb`, but that is not guaranteed. Do not pass a partition such as `/dev/sdb1`; pass the whole disk such as `/dev/sdb`.

Install host packages if required:

```bash
./setup.sh host-deps
./setup.sh host-check
```

## 3. Prepare the second disk

**DESTRUCTIVE:** this erases the selected disk completely. The script refuses to operate on the disk containing the running host root filesystem and requires you to type the exact confirmation string.

Example only, after verifying that `/dev/sdb` is the new empty VDI. Export the selected disk once so later commands use the same device:

```bash
export DISK_DEVICE=/dev/sdb
./setup.sh disk-prepare "$DISK_DEVICE"
```

The script partitions, formats, mounts root at `/lfs`, boot at `/lfs/boot`, and enables swap. Keep `DISK_DEVICE` exported in this root shell. The helper verifies that `/lfs` is really mounted from that selected disk before downloading or building anything. Verify:

```bash
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS
findmnt /lfs
findmnt /lfs/boot
swapon --show
```

Expected: `/lfs` is the root partition on the second VDI, and `/lfs/boot` is its first partition. **All LFS build output now goes onto the second VDI, not into the current Ubuntu filesystem.**

If you reboot the build VM, remount the same disk with:

```bash
./setup.sh mount
```

The exported `DISK_DEVICE` remains set in this root shell. If you open a new shell, export it again with the actual disk path you identified.

## 4. Download sources and prepare the temporary build account

```bash
./setup.sh sources
./setup.sh prepare
passwd lfs
```

The `lfs` account is a temporary, unprivileged **account on the Ubuntu build VM**. It is only for Chapters 5 and 6. It is not the final LFS login and it must not be given sudo privileges.

You do not need to enter the `lfs` shell manually for the automated build. The setup script launches the build worker as the unprivileged `lfs` account itself. You can still enter it with `./setup.sh enter-lfs` if you want to inspect the environment manually, but exit back to the root shell before starting the automated stages.

Check the environment manually if needed:

```bash
su - lfs
echo "$LFS"
echo "$LFS_TGT"
echo "$MAKEFLAGS"
exit
```

Expected values resemble `/lfs`, `x86_64-lfs-linux-gnu`, and `-jN`.

## 5. Automatically build Chapters 5 and 6

Run these commands from the same **root shell** where `DISK_DEVICE` is exported. Do not run them as `lfs` and do not use `sudo` from the `lfs` account:

```bash
./setup.sh build-chapter5
./setup.sh build-chapter6
./setup.sh check-toolchain
```

The script performs the official LFS 13.1-systemd package steps in order. It runs the compilers and installs as the unprivileged host-side `lfs` account, not as root. The build logs are saved under `/lfs/logs/`, and completed package markers are saved under `/lfs/.ft-linux-build-state/`. If a package fails, the stage stops and reports the log location. Fix the cause, then rerun the same command. Packages with completion markers are skipped.

The two automated stages cover:

- **Chapter 5:** Binutils pass 1, GCC pass 1, Linux API headers, Glibc and its toolchain sanity checks, and Libstdc++.
- **Chapter 6:** M4, Ncurses, Bash, Coreutils, Diffutils, File, Findutils, Gawk, Grep, Gzip, Make, Patch, Sed, Tar, Xz, Binutils pass 2, and GCC pass 2.

Official instructions used: <https://www.linuxfromscratch.org/lfs/view/13.1-systemd/chapter05/chapter05.html> and <https://www.linuxfromscratch.org/lfs/view/13.1-systemd/chapter06/chapter06.html>.

If this fails, do not proceed. In particular, `/lfs/usr/bin/env` is installed by the Chapter 6 Coreutils build. If it is absent, Chapter 6 is incomplete or was installed to a different `$LFS` path.

## 6. Enter the LFS chroot for Chapters 7 and 8

From the Ubuntu host root shell:

```bash
./setup.sh chroot
```

The prompt changes to `(lfs chroot)`. Commands entered at this prompt run inside the target LFS filesystem. Continue with the official book:

- Chapter 7: finish temporary tools and clean up `/tools` as instructed.
- Chapter 8: install **every** final base-system package, including Systemd, GRUB, Coreutils, Bash, GCC, Glibc, E2fsprogs, and the other listed packages.
- Chapter 9: perform the LFS configuration steps that apply to this system.

When done, leave the chroot with:

```bash
exit
```

The helper unmounts only the virtual filesystems it mounted (`dev`, `proc`, `sys`, `run`). It leaves `/lfs` and `/lfs/boot` mounted.

### Important correction to the old notes

Do **not** use `exec /usr/bin/bash --login` at the point where the old file creates the tester account. `exec` replaces the current chroot shell. When that shell exits, you are back on Ubuntu, so the subsequent Chapter 7 commands can accidentally run against the host. Use a normal nested shell (`/usr/bin/bash --login`) if you need to refresh the prompt, or simply continue in the existing chroot shell.

Also, the old Chapter 8 section contains only package names. A list is not a build. You must complete the official Chapter 8 package instructions before proceeding.

## 7. Check and finalize the bootable LFS disk

From the Ubuntu root shell:

```bash
./setup.sh check-final
```

This checks for the final systemd system, shell, env, GRUB installer, and kernel source archive. If anything is missing, return to chroot and complete the relevant official LFS chapter.

Then:

```bash
./setup.sh finalize
```

The finalizer:

1. Writes `/etc/fstab` using filesystem UUIDs.
2. Configures DHCP through `systemd-networkd` and `systemd-resolved`.
3. Sets hostname, hosts, locale and a persistent tty1 prompt.
4. Builds a kernel from `/sources/linux-7.1.8.tar.xz` with built-in support for ext4, VirtualBox's common SATA/AHCI storage path and Intel e1000 networking.
5. Installs the kernel and GRUB **inside `/lfs`**, targeting the second VDI only.
6. Removes the temporary `tester` account if it exists.
7. Creates the permanent user (default `anajmi`) inside LFS, then prompts for that user's password and the LFS root password.

The permanent user is not created on Ubuntu. The temporary host-side `lfs` account remains on Ubuntu for build work.

## 8. Shut down and boot the new distribution

```bash
sync
./setup.sh umount
```

In VirtualBox, create a **new VM** (or clone the build VM configuration) and attach the VDI you built as its boot disk. Do not attach the Ubuntu build disk as the first boot disk.

Suggested settings:

- Type: Linux, 64-bit.
- System → Motherboard: EFI disabled; Hard Disk first.
- Storage: attach the LFS VDI to SATA.
- Network: Intel PRO/1000 MT Desktop (82540EM), NAT initially.
- RAM: 2-4 GB minimum for a basic console boot.

Start the VM. GRUB should load the LFS kernel and present a login prompt. Log in with the permanent user and password you created in the finalization step.

## 9. Troubleshooting

### `lfs is not a sudoer`

Expected. `lfs` is intentionally unprivileged. Exit to the Ubuntu administrator account and use `sudo -i` there. Do not add `lfs` to sudoers.

### `chroot: command not found`

Run `./setup.sh host-deps` from Ubuntu root. The host `chroot` comes from Ubuntu's `coreutils`; the LFS `chroot` utility is not used to enter LFS.

### `chroot: /usr/bin/env: not a directory` or `No such file or directory`

The command must have the root directory between `chroot` and the command:

```bash
chroot /lfs /usr/bin/env -i ...
```

Use `./setup.sh chroot`, which builds the correct command. If it reports missing `/lfs/usr/bin/env`, complete Chapter 6 Coreutils first. Do not create a fake symlink to the host's `env`.

### `/lfs/usr/bin` is empty or nearly empty

The cross-toolchain build is not the final operating system. Verify that Chapters 5 and 6 were built with `LFS=/lfs`, then complete Chapter 6 Coreutils and Bash. Do not restore `lfs-temp-tools-13.1-systemd.tar.xz` and treat it as a completed Chapter 8 system.

### No boot / kernel cannot find root filesystem

Check that VirtualBox EFI is disabled, the LFS VDI is first in boot order, the VDI is connected to SATA/AHCI, and the kernel has `ATA`, `ATA_PIIX`, `SATA_AHCI`, `SCSI`, `BLK_DEV_SD`, and `EXT4_FS` built in (`=y`, not modules). Check `grub.cfg` uses the root partition's PARTUUID and the boot filesystem UUID.

### No network after boot

Use an Intel PRO/1000 adapter in VirtualBox. The helper enables `systemd-networkd` and `systemd-resolved` and installs a DHCP `.network` file. Check `ip link`, `networkctl`, and `journalctl -u systemd-networkd` from the LFS console.

## 10. GUI / GNOME

The base system produced here is intentionally console-only. GNOME is a desktop environment, not an X server. A graphical desktop needs the BLFS stack (graphics libraries, Mesa, Xorg or Wayland components, D-Bus/session integration, audio, fonts, a display manager, and GNOME itself). Do not bolt an unverified GNOME command onto the base finalizer.

After the first successful boot, follow the matching BLFS 13.1-systemd book: <https://www.linuxfromscratch.org/blfs/view/13.1-systemd/>. Start with Xorg or Wayland and a lightweight desktop if you want to validate graphics before attempting GNOME.

## Source alignment

- Main build: **LFS 13.1-systemd**, x86_64, matching the versions in the supplied `setup(3).sh` notes.
- Reference README: **ARM64 and SysV**, based on an older ARM64 book and UTM/virtio. Its ideas about a second disk, mount persistence, source checksums and separating host/root work are useful, but its architecture, package versions, wget list, init system and device names are not directly interchangeable with this VirtualBox x86_64/systemd build.
- Official LFS book: <https://www.linuxfromscratch.org/lfs/view/13.1-systemd/index.html>
- Official BLFS book: <https://www.linuxfromscratch.org/blfs/view/13.1-systemd/>
