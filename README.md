# tinycore-autoinstall

A Tiny Core Linux 17.0 (TinyCorePure64, x86_64) ISO that installs itself to a computer's internal disk. Boot the
stick, pick **Install Tiny Core to this computer's disk**, type the disk's name, restart.

This is an unofficial build, not made or endorsed by the [Tiny Core Linux](http://tinycorelinux.net) project.
`build.sh` downloads their official `TinyCorePure64-17.0.iso` and extensions, checks each against the md5 the
mirror publishes, and adds an installer. Nothing in Tiny Core itself is patched.

## What you get

A hybrid ISO that boots from a CD or a USB stick, in UEFI or legacy BIOS mode, with:

- a boot menu entry that starts the desktop and opens the guided installer in a terminal
- `tc-install-disk`, the installer, on the PATH (from one small extension, `tc-auto-install.tcz`)
- the tools the installer needs (gdisk, util-linux, dosfstools, efibootmgr, syslinux and their dependencies),
  on the ISO but loaded only when the installer runs
- Wi-Fi and Bluetooth, loaded at boot on the stick and on the installed disk: the kernel modules, every Wi-Fi
  and Bluetooth firmware package in the 17.x repository (Intel, Atheros/Qualcomm, Realtek, Broadcom, MediaTek,
  Marvell, Ralink, TI and more, about 250 MB), `wifi.sh` with wpa_supplicant, and BlueZ

The installed disk gets a GPT with two partitions:

| partition | contents |
|---|---|
| 1, 256 MiB FAT32 (ESP) | `\EFI\BOOT\BOOTX64.EFI` (GRUB 2) and `\EFI\BOOT\grub.cfg` |
| 2, ext4, the rest | `/boot/vmlinuz64`, `/boot/corepure64.gz`, `/tce/optional/*.tcz`, `/tce/onboot.lst` |

That is Tiny Core's normal frugal layout: the system still runs from RAM, and extensions persist in `/tce`.
The installer adds a "Tiny Core" UEFI boot entry, and with `--bios` (automatic when the stick was booted in
BIOS mode) extlinux as well.

## Quick start

1. Build the ISO on Linux or WSL (Debian/Ubuntu package names):

   ```sh
   sudo apt install xorriso grub-efi-amd64-bin grub-common squashfs-tools dosfstools mtools python3
   ./build.sh            # writes out/TinyCorePure64-17.0-autoinstall.iso
   ```

2. Write it to a USB stick with Rufus (ISO or DD mode), balenaEtcher or `dd`. Everything on the stick is replaced.
3. On the target computer, turn Secure Boot off (this GRUB is not signed) and boot the stick in UEFI mode.
4. Pick **Install Tiny Core to this computer's disk**. When the desktop is up, a terminal shows the machine, every
   disk, the one it picked, what is on it now, and the plan. Type the device name it shows (for example
   `/dev/sda`). If the disk holds any filesystem or encrypted volume, type `ERASE` as well.
5. When it says `Installed.`, remove the stick and press Enter. On the first boot from the disk a window checks
   that Tiny Core really runs from it and ends with `VERIFIED: Tiny Core is running from /dev/sda2 ...`.

## Command line

The menu entry runs `sudo tc-install-disk --guided --install`. From any terminal on the stick:

| command | what it does |
|---|---|
| `sudo tc-install-disk --check` | machine (UEFI or BIOS, memory) and every disk with its partitions; writes nothing |
| `sudo tc-install-disk` | the same plus the target and the full plan, every command printed (dry run) |
| `sudo tc-install-disk --install` | the install, after the confirmation |
| `sudo tc-install-disk --verify` | on the installed system: proves it booted from the disk |
| `--disk /dev/nvme0n1` | choose the target yourself; needed when there is more than one internal disk |
| `--home` | also keep `/home` and `/opt` on the disk (`home=` `opt=`), so files survive without Backup |
| `--bios` | also install extlinux so the disk boots on legacy BIOS |

The same script is on the stick as `tc-install/tc-auto-install.sh` (`sudo sh /mnt/sdb1/tc-install/tc-auto-install.sh`).

## Safety rules

The installer erases the whole target disk. There is no dual boot and no resizing. What stands between a
wrong guess and a wiped disk:

- It picks a disk by itself only when exactly one qualifies: not the disk it booted from, 2 GB or more, not on
  USB, not removable. With two internal disks it lists both and stops until you name one.
- It refuses the boot stick and anything under 2 GB even when named with `--disk`, and refuses partitions.
- Before writing it shows every partition on the target with its size, filesystem and label, names encrypted
  volumes (LUKS, BitLocker) and says plainly that they cannot be recovered after the wipe.
- You type the device name. If the disk holds any filesystem or encrypted volume, you also type `ERASE`.
- Without `--install` nothing is written; every command is printed instead.
- After the confirmation, closing the terminal does not stop the install halfway (SIGHUP and SIGPIPE are
  ignored from that point; the log records every step).
- Every run is logged to `tc-install/logs/` on the stick (or `/tmp/tc-install-logs` on a read-only medium), and
  the install's log is copied to the disk as `/tce/tc-auto-install.log`.
- Typos get the corrected command back: `--disk/dev/sda` answers "Did you mean: --disk /dev/sda (with a space)?".

## Wi-Fi and Bluetooth

Nothing to download or install: the firmware is already in the ISO. At boot Tiny Core loads the extensions and
the driver for each Wi-Fi or Bluetooth device, which asks for its firmware. When the desktop starts,
`tc-wireless` (from `tc-auto-install.tcz`, log in `/tmp/tc-wireless.log`):

- lifts rfkill soft blocks
- starts bluetoothd, so `bluetoothctl` can scan, pair and connect (`power on`, `scan on`, `pair <MAC>`,
  `trust <MAC>`, `connect <MAC>`); pairings are kept in `/var/lib/bluetooth`, which it adds to the Backup list
- waits up to 20 s for a Wi-Fi device; if the machine is not online already, it reconnects to the saved network
  (`wifi.sh -a`), and if there is none, or it is out of range, it opens a **Wi-Fi setup** window (`wifi.sh`)
  where you pick a network and type its password

A network you join in that window goes into `/home/tc/wifi.db` (password in plain text, as Tiny Core's
`wifi.sh` keeps it). On an installed disk it is saved at once with `filetool.sh -b`, so the next boot
reconnects by itself. `wifi.sh -a` reconnects to the first network in that file only. Nothing here runs on
the installer's own boot.

Not covered: QEMU has no Wi-Fi or Bluetooth device, so the tests prove the drivers load and the firmware files
are in place, not that a given card connects. There is no Bluetooth tray applet; `bluetoothctl` is the tool.

## Saving your files

Extensions you install persist in `/tce`. Files in `/home/tc` are kept only when you pick **Backup** at
shutdown (Tiny Core saves them to `/tce/mydata.tgz` and restores them at boot), unless you installed with
`--home`, which keeps `/home` and `/opt` on the disk directly.

## How the boot works

- The ISO's UEFI GRUB (`EFI/BOOT/BOOTX64.EFI`) finds its own medium by a marker file and loads
  `/boot/grub/grub.cfg`. The BIOS path is Tiny Core's ISOLINUX with one extra menu entry.
- The installed disk's GRUB loads only the `grub.cfg` next to it (`$cmdpath`), and that file finds the ext4
  partition by the filesystem UUID mkfs gave it, so a USB stick left in the machine can never take over the boot.
- The kernel gets `tce=UUID=<that uuid>`, so Tiny Core uses the disk's `/tce` and not one on another device.
- The "Tiny Core" firmware entry points at the ESP's partition GUID. Entries that point at partitions that no
  longer exist on any disk (the old system's boot manager) are deleted.
- The boot code `tcinstall` and a marker file `/tce/tc-auto-install.verify-pending` drive the two windows. Tiny
  Core's `~/.xsession` sources every file in `/usr/local/etc/X.d` at desktop start; `tc-auto-install.tcz` puts
  one there.

Things learned the hard way, in case you change the build:

- Tiny Core's ISOLINUX 4.05 looks files up by their full ISO 9660 names. Build with `xorriso -l -J`; with the
  default 8.3 names the BIOS boot hangs after the menu.
- `grub-mkstandalone` embeds an 800 KB Unicode font unless given `--fonts=`.
- OVMF boots the El Torito image of a USB stick too, so "UEFI boot from USB works in QEMU" does not prove the ESP
  path works. Real firmware is stricter.
- Do not add a `tce/` folder to the stick. When Tiny Core finds its tce dir on the same partition as `cde/`,
  `tce-setup` cannot mount that partition a second time for `cde` (`process_CD`), so no `cde` extension loads:
  no desktop and no installer. Put extra extensions in `cde/optional` instead.
- Tiny Core 17 has no `/opt/.tce_dir`; `/etc/sysconfig/tcedir` is the symlink to the tce dir in use, and
  `/etc/sysconfig/cde` names the medium's `cde/optional`.

## Tests

`tests/` boots the real ISO in QEMU (OVMF and SeaBIOS) and drives each session without typing: a QA hook in the
test image reads its phase from a small results disk, runs the installer with the answers piped to stdin, writes
the output there and powers off. `tests/qa_auto.py` then prints every check as got vs expected.

```sh
./build.sh
tests/make_fixtures.sh
tests/qa_auto.py            # about 15 minutes without KVM; ISO=<path> if you built with another OUT
```

Each session boots QEMU once. Later sessions boot the disk an earlier one installed, so run them in order
(`tests/qa_auto.py B C D` runs one chain).

| session | boots | what it checks | checks |
|---|---|---|---|
| A | stick, UEFI; a LUKS "old laptop" disk and a 1 GB disk | `--check`, the dry run, typo hints, wrong answers at both prompts, refusals (boot stick, 1 GB disk, a partition), `--verify` on the stick, a normal boot opens no window, both disks unchanged (sha256) | 22 |
| M | stick, the Install menu entry | the desktop opens the guided installer, which picks the disk and waits at the confirmation | 5 |
| B | stick, UEFI, the LUKS disk | a real install; the terminal's process group gets SIGHUP during the wipe and the install still finishes; the old firmware entry is deleted, Tiny Core is first in BootOrder, GPT is ESP + ext4, the LUKS signature is gone | 13 |
| C | that disk alone, first boot | the firmware starts the Tiny Core entry, the tce dir is on the disk, desktop up, the check window opens by itself and says VERIFIED | 12 |
| D | that disk with the stick attached | it still boots from the disk, no window on later boots, `--verify` passes | 11 |
| F | stick, a blank disk | `--disk --install --bios --home`: no ERASE asked on a blank disk, `home=` and `opt=` in both boot configs | 5 |
| G | that disk under SeaBIOS (extlinux) | BIOS boot, `/home` on the disk, VERIFIED | 11 |
| G2 | that disk again | a file written to `/home/tc` in G is still there without Backup | 2 |
| H | stick, a blank NVMe disk and a SATA disk with ext4 data | with two internal disks it will not pick alone, `--check` lists both, guided mode asks and installs to the NVMe disk; the data disk's GPT, ext4 UUID, label and file are unchanged | 6 |
| I | the NVMe disk | first boot from NVMe, VERIFIED | 12 |
| K | the ISO as a CD under SeaBIOS | read-only medium: logs go to `/tmp`, `--bios` turns on by itself, the install works | 4 |
| L | that disk | first boot, VERIFIED | 10 |
| W | stick, UEFI, normal boot | every onboot extension loads, 13 Wi-Fi/Bluetooth drivers load, firmware for 17 chip families is in place, bluetoothd answers `bluetoothctl`, no Wi-Fi window without a Wi-Fi device | 12 |

Last full run, 2026-12-25 (with Wi-Fi and Bluetooth): 125 checks, 125 passed. The installed-disk sessions
also check that `tc-wireless` started bluetoothd and opened no Wi-Fi window. QEMU 10.2.1 without KVM in WSL2
Ubuntu, OVMF 2025.11, SeaBIOS 1.17.0. Sessions took 99 to 285 seconds each.

On real hardware, the previous version of this installer (the same partition layout, boot loader and install
steps, run by hand from a terminal on the stick) installed Tiny Core on an HP laptop with a 512 GB SATA SSD that
held an encrypted Linux. Its log runs from 05:07:59 to 05:10:26, typing included. This version, with the menu
entry and the check window, has run only in QEMU so far.

## License

The scripts in this repository are GPL-2.0 (see `LICENSE`). Tiny Core Linux, its extensions, the firmware
files (redistributable, many of them not open source; each package's licence is in `/usr/local/share/doc`) and
GRUB keep their own licenses; `build.sh` downloads them and puts them in the ISO. If you pass a built ISO on to others,
you take on the GPL's source-code obligations for what is inside it.
