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
- `tc-net`, which says in plain words why the computer is offline and what to do; a **Network check** window
  runs it by itself when the desktop is still offline after start-up

The installed disk gets a GPT with two partitions:

| partition | contents |
|---|---|
| 1, 256 MiB FAT32 (ESP) | `\EFI\BOOT\BOOTX64.EFI` (GRUB 2) and `\EFI\BOOT\grub.cfg` |
| 2, ext4, the rest | `/boot/vmlinuz64`, `/boot/corepure64.gz`, `/tce/optional/*.tcz`, `/tce/onboot.lst` |

That is Tiny Core's normal frugal layout: the system still runs from RAM, and extensions persist in `/tce`.
The installer adds a "Tiny Core" UEFI boot entry, and with `--bios` (automatic when the stick was booted in
BIOS mode) extlinux as well.

## Build the ISO

On Linux or WSL (Debian/Ubuntu package names):

```sh
sudo apt install xorriso grub-efi-amd64-bin grub-common squashfs-tools dosfstools mtools python3
./build.sh            # writes out/TinyCorePure64-17.0-autoinstall.iso
```

## Install, step by step

Everything on the computer's internal disk is erased: the old system, its files, every partition. Copy off
anything you want to keep first. Reinstalling over an older Tiny Core works the same way.

1. Write the ISO to a USB stick of 1 GB or more. In Rufus: pick the stick, pick the ISO, Partition scheme
   **GPT**, Target system **UEFI**, Start, and choose **ISO Image mode** if it asks. Everything on the stick is
   replaced.
2. Plug the stick into the computer and switch it on. Right away, tap the one-time boot menu key:

   | maker | key |
   |---|---|
   | HP | F9 (Esc opens a menu that lists it) |
   | Dell, Lenovo, Acer, Toshiba | F12 |
   | ASUS | F8 or Esc |
   | MSI | F11 |

   Pick the entry that names the USB stick (often "USB" or its brand), preferably one marked UEFI. If the computer
   starts its old system instead, switch it off and try again, tapping sooner. If the stick is not listed or will
   not start, open the firmware setup (F10 on HP, F2 or Del on most others) and turn **Secure Boot** off; this
   GRUB is not signed.
3. A menu appears. Pick **Install Tiny Core to this computer's disk (asks before erasing)** with the arrow keys
   and Enter. Without a key press it boots the plain desktop after 60 s; then switch off and start again.
4. The desktop starts and a terminal titled **Install Tiny Core** opens by itself. It lists every disk and the one
   it picked, marked `<- can be the target`, with what is on it now. Check the size and model: that is the disk
   that will be erased.
5. Type the device name exactly as shown, for example `/dev/sda`, and press Enter. If the disk holds data it asks
   once more: type `ERASE` in capitals and press Enter. Anything else stops with nothing written.
6. Wait for `Installed. Remove the USB stick and restart`, about 3 minutes. Pull the stick out and press Enter.
7. The computer starts Tiny Core from its own disk. A window titled **Tiny Core install check** ends with
   `VERIFIED: Tiny Core is running from /dev/sda2`. Close it.
8. Get online. With an Ethernet cable from a router there is nothing to do. With Wi-Fi, a **Wi-Fi setup** window
   opens: type the number of your network, then its password. If the computer is still offline a minute after
   the desktop starts, a **Network check** window says why and what to do (see [No internet](#no-internet)).
9. Install apps from the Apps icon, or in a terminal: `tce-load -wi firefox-ESR` (Firefox) or
   `tce-load -wi brave-browser` (Chrome-like). Names are case-sensitive. There is no Google Chrome package and no
   plain `firefox` in the 17.x repository. Apps you install load at every boot.

## No internet

Open a terminal and run `tc-net`. It lists the network devices with their drivers, whether a cable is plugged
in, the address, the Wi-Fi hardware it can see, and whether the internet answers, then says what to do. What it
tells you, and what was behind it on a real install:

- No Wi-Fi hardware found. Many desktops have no Wi-Fi card at all (an HP EliteDesk 800 G3 SFF has none unless
  one was added). Use Ethernet, or plug in a USB Wi-Fi adapter with one of these chips, whose drivers and
  firmware are on the ISO: MediaTek MT7612U, MT7610U, MT7601U, Realtek RTL8188EU, RTL8192EU, RTL8188FU. Avoid
  MT7921AU: its driver is there, its firmware is not. Then run `sudo wifi.sh`.
- No cable on eth0. Plug the cable in; the lights by the port come on at both ends.
- The cable is connected but nothing gave it an address (`sudo udhcpc -i eth0` repeats "broadcasting discover").
  The other end hands out no addresses. A router port does. A cable straight to a Windows PC works only with
  Internet Connection Sharing on that PC: Win+R, `ncpa.cpl`, right-click the adapter that is online (Wi-Fi),
  Properties, Sharing tab, tick "Allow other network users to connect through this computer's Internet
  connection", pick **Ethernet** under "Home networking connection", OK. Then on Tiny Core:
  `sudo udhcpc -i eth0`, which should report a `192.168.137.x` lease.
- Wi-Fi is switched off by a hardware switch or key. Turn it on (often an airplane key such as F12), then run
  `sudo tc-wireless`.

## Troubleshooting the install

- The computer starts the old system, not the stick. Use the boot menu key (step 2). After an install, the
  firmware lists "Tiny Core" first with no delay, so the key is the way back to the stick.
- `<- this boot loaded extensions from it`, or `ABORT` naming the disk's tce dir. The session was started with
  boot codes that let Tiny Core use a tce dir on the computer's disk. Restart from the stick's menu: its entries
  all boot with `tce=/tce norestore`, which loads nothing from the computer's disks. A stick written from an ISO
  before this change does not do that; write the current ISO.
- `no internal disk of 2 GB or more`. The disk is on USB, under 2 GB, or not seen at all. For a USB disk, name
  it: `sudo tc-install-disk --disk /dev/sdX --install`.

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
- It refuses a disk the running system loaded its extensions from (a tce dir found there), and says to restart
  from the stick's menu, which never loads anything from the computer's disks.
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
reconnects by itself. `wifi.sh -a` reconnects to the first network in that file only. A network joined by
running `sudo wifi.sh` yourself needs `filetool.sh -b` afterwards. Nothing here runs on the installer's own boot.

If there is still no default route 15 s after `tc-wireless` finishes, the desktop opens a **Network check**
window running `tc-net` (see [No internet](#no-internet)). With a network cable and a DHCP server it never
appears.

Not covered: QEMU has no Wi-Fi or Bluetooth device, so the tests prove the drivers load and the firmware files
are in place, not that a given card connects, and the Wi-Fi setup window's save step has not run on real Wi-Fi.
There is no Bluetooth tray applet; `bluetoothctl` is the tool.

## Saving your files

Extensions you install persist in `/tce`. Files in `/home/tc` are kept only when you pick **Backup** at
shutdown (Tiny Core saves them to `/tce/mydata.tgz` and restores them at boot), unless you installed with
`--home`, which keeps `/home` and `/opt` on the disk directly.

## How the boot works

- The ISO's UEFI GRUB (`EFI/BOOT/BOOTX64.EFI`) finds its own medium by a marker file and loads
  `/boot/grub/grub.cfg`. The BIOS path is Tiny Core's ISOLINUX with one extra menu entry.
- Every stick entry, UEFI and BIOS, boots with `tce=/tce norestore`. Without them Tiny Core scans the computer's
  disks for a tce dir and a `mydata.tgz`; on a computer that already runs Tiny Core it finds the old install's,
  loads its older extensions ahead of the stick's (the old installer included), restores its home folder and
  keeps that disk mounted. `tce=/tce` makes `tce-setup` use `/tmp/tce` in RAM, exactly as when no tce dir
  exists; `norestore` skips the backup.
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
- `tce-setup` loads the tce dir's extensions before the `cde` ones, and an extension already loaded is skipped,
  so a tce dir found on another disk wins over the stick. That is what `tce=/tce` prevents.
- `/tmp/tc-wireless.log` is created by root (under sudo); the desktop hook runs as `tc` and must append through
  `sudo tee -a`. A plain `>>` fails, and the command it belongs to never runs.

## Tests

`tests/` boots the real ISO in QEMU (OVMF and SeaBIOS) and drives each session without typing: a QA hook in the
test image reads its phase from a small results disk, runs the installer with the answers piped to stdin, writes
the output there and powers off. `tests/qa_auto.py` then prints every check as got vs expected. On the test
stick and the test ISO the hook is one more extension in `cde/` (`qa-hook.tcz`); on an installed disk it is that
disk's `mydata.tgz`.

```sh
./build.sh
tests/make_fixtures.sh      # ISO=<path> if you built with another OUT
tests/qa_auto.py            # about 40 minutes without KVM
```

Each session boots QEMU once. Later sessions boot the disk an earlier one installed, so run them in order
(`tests/qa_auto.py B C D` runs one chain).

| session | boots | what it checks | checks |
|---|---|---|---|
| A | stick, UEFI; a LUKS "old laptop" disk and a 1 GB disk | `--check`, the dry run, typo hints, wrong answers at both prompts, refusals (boot stick, 1 GB disk, a partition), `--verify` on the stick, a normal boot opens no window, both disks unchanged (sha256) | 22 |
| M | stick, the Install menu entry | the desktop opens the guided installer, which picks the disk and waits at the confirmation | 5 |
| B | stick, UEFI, the LUKS disk | a real install; the terminal's process group gets SIGHUP during the wipe and the install still finishes; the old firmware entry is deleted, Tiny Core is first in BootOrder, GPT is ESP + ext4, the LUKS signature is gone | 13 |
| C | that disk alone, first boot | the firmware starts the Tiny Core entry, the tce dir is on the disk, desktop up, the check window opens by itself and says VERIFIED, `tc-net` sees eth0 with its address and no Network check window opens | 14 |
| D | that disk with the stick attached | it still boots from the disk, no window on later boots, `--verify` passes | 13 |
| R | a copy of that disk (an existing install, its `mydata.tgz` swapped for a marker), the stick's Install entry | a reinstall: the boot codes are there, the tce dir is `/tmp/tce`, no partition of the old disk is mounted, its backup is not restored, `tc-auto-install.tcz` comes from the stick, the installer offers the old disk and waits at the confirmation, the disk is unchanged (sha256) | 9 |
| F | stick, a blank disk | `--disk --install --bios --home`: no ERASE asked on a blank disk, `home=` and `opt=` in both boot configs | 5 |
| G | that disk under SeaBIOS (extlinux) | BIOS boot, `/home` on the disk, VERIFIED | 13 |
| G2 | that disk again | a file written to `/home/tc` in G is still there without Backup | 2 |
| H | stick, a blank NVMe disk and a SATA disk with ext4 data | with two internal disks it will not pick alone, `--check` lists both, guided mode asks and installs to the NVMe disk; the data disk's GPT, ext4 UUID, label and file are unchanged | 6 |
| I | the NVMe disk | first boot from NVMe, VERIFIED | 14 |
| K | the ISO as a CD under SeaBIOS | read-only medium: logs go to `/tmp`, `--bios` turns on by itself, the install works | 4 |
| L | that disk | first boot, VERIFIED | 12 |
| W | stick, UEFI, normal boot, no network card | every onboot extension loads, 13 Wi-Fi/Bluetooth drivers load, firmware for 17 chip families is in place, bluetoothd answers `bluetoothctl`, no Wi-Fi window without a Wi-Fi device; offline, so the Network check window opens and `tc-net` says there is no network hardware | 14 |

Last full run, 2026-12-25 (reinstall fix, `tc-net`, Network check window): 146 checks, 146 passed. The
installed-disk sessions also check that `tc-wireless` started bluetoothd and opened no Wi-Fi window, and that
`tc-net` sees the network card with its DHCP address. Session R on the previous ISO, for comparison: 7 of 9
failed (tce dir `/mnt/sda2/tce`, the old disk mounted, its backup restored, the old disk's
`tc-auto-install.tcz` loaded, the installer aborted). QEMU 10.2.1 without KVM in WSL2 Ubuntu, OVMF 2025.11,
SeaBIOS 1.17.0. Sessions took 99 to 278 seconds each.

On real hardware: an early version of this installer (the same partition layout, boot loader and install steps,
run by hand from a terminal on the stick) installed Tiny Core on an HP EliteDesk 800 G3 SFF with a 512 GB SATA
SSD that held an encrypted Linux. Its log runs from 05:07:59 to 05:10:26, typing included. On 2026-12-25 the
Wi-Fi version's stick, started on that same computer with Tiny Core already on its disk, found the old install's
tce dir and refused to touch the disk. Session R reproduces that on the old ISO (7 of its checks fail there),
and the `tce=/tce norestore` boot codes fix it. That computer turned out to have no Wi-Fi card, which is why
`tc-net` and the Network check window exist; it went online over a cable to a Windows PC with Internet
Connection Sharing.

## License

The scripts in this repository are GPL-2.0 (see `LICENSE`). Tiny Core Linux, its extensions, the firmware
files (redistributable, many of them not open source; each package's licence is in `/usr/local/share/doc`) and
GRUB keep their own licenses; `build.sh` downloads them and puts them in the ISO. If you pass a built ISO on to others,
you take on the GPL's source-code obligations for what is inside it.
