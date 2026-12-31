# Install

[Documentation](README.md) · [Project README](../README.md)

## Prerequisites

- An Echo Plus 2nd gen that is already unlocked and runs Kaeru LK.
- Your own full eMMC dump from the unlock, at least `boot_a`, for recovery.
- `fastboot` (Android platform-tools) and `podman` on the host.
- Network access while building: the test image downloads Alpine packages.
- Access to the USB test points (TM4, TM5 and TM37, see
  [Test points](hardware.md#test-points)), for example with pogo pins;
  [`pogo-jig/`](../pogo-jig/) is a printable jig for that. All flashing, the
  shell and the network go over this USB link.
- Optional: a 1.8 V UART adapter on TM58 (UART0 TX, 921600 8N1), output only.

## Installing

1. **U-Boot.** Hold **Action** while plugging in (Kaeru fastboot), then:

   ```sh
   fastboot flash boot_a out/lidar-uboot.img
   fastboot reboot
   ```

   With an empty or unbootable system slot, U-Boot 
   USB fails into fastboot. Otherwise hold **Volume Up** at power-on to get there.
2. **Test system.** In U-Boot fastboot:

   ```sh
   fastboot -S 64M flash system_b out/lidar-test-system.ext4
   fastboot oem run:"setenv lidar_slot b; saveenv"
   fastboot reboot
   ```

   This erases `system_b`. If your Fire OS runs from slot b, use `system_a`
   and `lidar_slot a` instead. Fastboot does not report the slot Fire OS
   runs from (neither Kaeru's nor U-Boot's `getvar` has it); the kernel
   command line on the serial console (TM58) shows it as
   `androidboot.slot_suffix=_a` or `_b` while Fire OS starts.
3. **Shell.** The test system exports a root shell on a USB ACM gadget
   (`/dev/ttyACM0` on Linux hosts, a COM port on Windows). It also exports a
   USB NCM network interface: the device is `169.254.7.2/16`, so give the
   host's interface any other link-local address. If the `telnet` extra is
   on (an image you build yourself enables it, a release does not), a
   second root shell without authentication listens on
   `telnet 169.254.7.2` for when the serial shell
   is busy. It only accepts connections arriving on `usb0`.

**Previous boot's log:** after a warm reboot or a kernel panic (the kernel
reboots 10 s after a panic), `/sys/fs/pstore/` holds the previous boot's
console (`console-ramoops-0`) and crash report (`dmesg-ramoops-0`). The log
lives in a reserved RAM region at `0x60000000`, below U-Boot's fastboot
download buffer (`0x60100000`) and outside its kernel and initramfs load
area.

**Recovery:** hold **Action** while plugging in, then
`fastboot flash boot_a <your boot_a dump>` restores the stock boot path.

## Browser installer

`installer/install.html` (published at
<https://leagueraini.github.io/lidar-mainline/install.html>, linked from the
project page there) is a static page that does steps 1 and 2 from a desktop
Chromium browser (Chrome, Edge, Brave, Opera) over WebUSB. It requirements
are the same as the manual install process: Kaeru fastboot already on the device, your own `boot_a` dump, and the pogo-pin USB. It contains no unlock code.

- One click on "Download and use" fetches the latest published release's
  two images and checks them. A page cannot fetch GitHub release assets
  (their download URLs redirect to a host without CORS headers, tested),
  so the Pages workflow (`.github/workflows/pages.yml`, run again for every
  published release) puts the release's images, gzipped (about 35 MB), and
  `release.json` with their SHA-256 next to the page; the page unpacks them
  and compares them with that and with the `digest` the GitHub API gives
  for each release file. Files you download or build yourself can still
  be picked: they are checked against the release, or against a
  `SHA256SUMS` you select, and otherwise flashed as "not verified" after a
  warning. Nothing is uploaded.
- For each phase a photo of the Echo's top shows the button to hold,
  circled: Action for Kaeru fastboot, Volume Up for U-Boot's.
- It writes `boot_a` and `system_b` only and refuses any other partition.
  If your Fire OS runs from slot b, install by hand as above; the page
  cannot tell, so it says how to check before you accept.
- Before each flash it checks which fastboot answers (Kaeru's for `boot_a`,
  U-Boot's for `system_b`) and asks for confirmation. It does not read the
  serial number.
- Windows: the fastboot device must use the WinUSB driver; the page explains
  how. Linux may need a udev rule for USB ID `0bb4:0c01`.
- To run it locally: `python -m http.server` in `installer/`, then open
  `http://localhost:8000/install.html` (WebUSB needs https or localhost, and the page
  does not work from `file://`).
- **Not yet tried on an Echo.** Both phases, wrong-mode and foreign
  devices, a failed flash and a lost USB connection were only run against
  a simulated fastboot device in the browser. Open on hardware: the Windows
  driver steps, the udev rule, how Kaeru's fastboot answers the page's
  `getvar` queries, whether U-Boot accepts the page's sparse pieces, and
  the GitHub Pages workflow.

USB access uses [fastboot.js](https://github.com/kdrag0n/fastboot.js) v1.1.3
(MIT), vendored unmodified in `installer/vendor/` with its licence and
checksum.

## Updating

Once lidar runs, a newer release is installed from the web interface
(System, "Updates") or with `lidar-update install`: it goes onto the other
system slot, and the Echo falls back by itself if it does not start. Set
up the data partition first so the settings survive; see
[services](services.md#data-partition-backup-and-updates). U-Boot is only
updated by flashing `boot_a` again as above.



## Preserving the original Amazon system

**Important: before the first firmware update that replaces Fire OS.**

When LIDAR is initially installed on `system_b`, the original Amazon
system remains on `system_a`. An A/B firmware update onto `system_a`
permanently overwrites that original partition.

Before proceeding:

1. Download a complete image of the original `system_a` partition
   using the Web interface.
2. Verify the downloaded image. For a compressed Web interface backup,
   run `gzip -t fireos-system_a.img.gz` on your computer. Retain a
   SHA-256 checksum and verify the uncompressed image size against
   the original partition size.
3. Store the image safely on independent storage, not solely on
   the Echo itself.
4. Verify that `lidar-fireos status` reports all required firmware
   and speaker tuning files as preserved in persistent storage.
5. Export a separate backup of these files using the Web interface
   or `lidar-fireos export`.

The full system image and the extracted hardware-support files serve
different purposes. The original system image may be required to
recover original device files or restore Fire OS. The extracted files
are required for continued operation of Wi-Fi, Bluetooth and the
speaker DSP under LIDAR.

These files cannot be redistributed with LIDAR firmware. Keep the
backups private and retain them even after a successful update.

The updater refuses to overwrite Fire OS if required hardware-support
files have not been preserved.

This restriction prevents destruction of the original firmware
source. Devices migrating from another operating system on which
Fire OS has already been overwritten may still install and update
LIDAR without these files. However, Wi-Fi and Bluetooth may be
unavailable, and the speaker may operate without its original DSP
tuning. Restore the original files from a backup if available.

The `--skip-image-backup` option is intended for experienced users
who have independently verified and archived the complete original
system image. It bypasses the image-backup acknowledgement only,
not the mandatory hardware-support file checks.

A system partition backup alone does not necessarily constitute a
complete device recovery backup. Retain any original bootloader and
other partition dumps made during installation.

Once Fire OS has been replaced, routine A/B LIDAR firmware updates
do not require repeated Fire OS backup acknowledgements. Persistent
userdata is shared between both firmware slots.


## Local firmware uploads and SSH administration

An administrator can choose **Upload local firmware (.ext4)** in the
Updates page, or send an image to `lidar-update upload <bytes>` on stdin.
This reserves 64 MiB of userdata headroom before staging the image and
checks the reserve again before installation. Only the updater's reserved
`/media/data/update/upload/image.ext4` staging path is automatically removed;
do not use that path for your own backups. The existing A/B and Fire OS
preservation checks still apply. Keep the browser open during the upload;
once staging completes, installation continues independently. Release
updates still stream directly into the inactive partition.

For systems where SSH access is already configured, root can explicitly
start a private, temporary administration listener:

```sh
lidar-webadmin start          # 30 minutes, TCP 8085
lidar-webadmin status
lidar-webadmin stop
```

The optional arguments are minutes (1–120) and port (1024–65535). From a
computer, forward that port over SSH (replace the hostname if needed):

```sh
ssh -N -L 127.0.0.1:8085:127.0.0.1:8085 root@lidar.local
```

Open `http://127.0.0.1:8085/`. Use the same port on each side of the tunnel.
The ordinary network-facing CGI remains subject to its existing USB-only
administrator restriction. The private listener binds only to loopback,
requires a matching IP-literal Host header, and is never started at boot.
The WebUI's `all` login mode still applies. Any local process able to
reach the temporary loopback port must be trusted, as with a local root
administration interface. Stopping or expiring the listener stops new
connections; a request already being processed may finish.

## Optional Home Assistant and Sendspin integration

Home Assistant voice satellite and Sendspin playback support are provided
by a separate Apache-2.0 licensed companion repository:

https://github.com/jmp49152/lidar-ha-services

The native LIDAR firmware remains GPL-2.0-only. The companion services are
built as separate executables and included only when LIDAR_COMPANION
is explicitly supplied during the firmware build.

Clone the companion alongside lidar-mainline:

    git clone https://github.com/jmp49152/lidar-ha-services.git ../lidar-ha-services
    git -C ../lidar-ha-services checkout RC2-dev4

From the lidar-mainline directory, using the existing lidar-build
container and lidar-src volume:

    podman run --rm \
        -v lidar-src:/src \
        -v "$PWD:/work" \
        -v "$PWD/../lidar-ha-services:/companion" \
        -e LIDAR_COMPANION=/companion \
        -e LIDAR_VERSION=RC2-dev4 \
        lidar-build \
        bash /work/build.sh testimg lidar

The resulting firmware image is out/lidar-test-system.ext4.

The standard native build remains available without the companion
repository or LIDAR_COMPANION environment variable.

The companion repository includes dependency information, licensing
notices and source provenance. Relevant licensing files are also
included in the integrated firmware image.
