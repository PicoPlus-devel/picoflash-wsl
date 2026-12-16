# picoflash-wsl

Two scripts for RP2040 and RP2350 boards connected to a Raspberry Pi Debug Probe,
for use from Windows Subsystem for Linux (WSL):

- `picoflash.sh` programs a firmware image into the board. It runs OpenOCD,
  verifies the result and starts the new image.
- `picobootlog.sh` captures the serial output of the board, as delivered by the
  UART of the probe or by the board's own USB serial port. It shows the output in
  the terminal and appends it to a log file.

Both attach the probe to WSL when it is not attached yet. `picobootlog.sh` does
the same for the board's USB serial port, also each time the port returns after
a reset. To program a board and record what the new image prints, start the
capture in one terminal and program the board from another:

```sh
picobootlog.sh                  # first terminal
picoflash.sh build/app.elf      # second terminal
```

`picoflash.sh` accepts `.elf`, `.bin` and Intel `.hex` images. It works on the
RP2040 and on the RP2350, whether the RP2350 runs its Arm or its RISC-V cores.

## Contents

- [Purpose](#purpose)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Setup](#setup)
- [Usage](#usage)
- [Examples](#examples)
- [Capturing the serial output](#capturing-the-serial-output)
- [Notes](#notes)
- [Troubleshooting](#troubleshooting)

## Purpose

Programming a board over SWD is more reliable than copying a UF2 file in BOOTSEL
mode. The board does not have to be unplugged, no button has to be held, and the
result is verified. From WSL, however, it takes several steps that are tedious to
repeat and easy to get wrong. `picoflash.sh` takes care of them:

- **The probe belongs to Windows.** WSL 2 sees a USB device only after it has been
  attached with [usbipd-win](https://github.com/dorssel/usbipd-win). That
  attachment is lost when the probe is unplugged or WSL is restarted. OpenOCD then
  only reports that it cannot find a CMSIS-DAP device. The script notices that the
  probe is missing, looks up its bus id and attaches it to WSL.
- **OpenOCD needs the right configuration.** Each chip has its own target
  configuration. An RP2350 is reached through a different one depending on
  whether it currently runs its Arm or its RISC-V cores. The script detects the
  chip by connecting to the board, so the configuration does not have to be named.
- **Overclocked firmware breaks flash programming.** Many RP2040 and RP2350
  applications, such as emulators and programs that generate video, run the system
  clock well above its nominal speed. A reset through the debugger does not reset
  the clock generators. The chip therefore still runs at that speed when OpenOCD
  calls the flash routines in the bootrom, which is too fast for them, and
  programming fails. The script lowers the system clock to 150 MHz or below before
  it writes.
- **The result should be clear.** The script verifies the written image with a
  checksum computed on the chip, resets the board into the new image and prints a
  short summary. Its exit status tells whether programming succeeded, so it can be
  used in other scripts.

## How it works

Before it connects to the board, `picoflash.sh`:

1. Checks the command line and the image. A `.uf2` file is refused, with a hint
   to use the `.elf` or `.bin` from the same build instead.
2. Checks with `lsusb` that the probe (USB id `2e8a:000c`) is visible in WSL. If
   it is not, the script finds the probe's bus id with `usbipd.exe list`, runs
   `usbipd.exe attach --wsl --busid <busid>` and waits up to 10 seconds for the
   probe to appear.
3. Detects the chip, unless one was named with `-c`. It tries the OpenOCD target
   configurations `rp2040`, `rp2350` and `rp2350-riscv`, in that order, and uses
   the first one through which core 0 can be examined. Each attempt takes less
   than a second and neither halts nor resets the board. The order matters; see
   [RP2040 rescue port](#notes) under Notes.

It then programs the board in a single OpenOCD session:

| Step | Action | Purpose |
|------|--------|---------|
| 1 | `reset halt` | Reset the chip and halt the cores. |
| 2 | Lower `clk_sys` | If the system clock runs from PLL_SYS above 150 MHz, raise its divider to bring it to 150 MHz or below. |
| 3 | `flash write_image erase`, `verify_image` | Erase and write the flash, then compare a checksum computed on the chip with the image. |
| 4 | Clear watchdog `SCRATCH4` | Write zero to it, as a power-on reset does. A debug reset keeps the register, so an application that had rebooted itself through the watchdog, such as a menu starting a game, would otherwise take the start of the new image for such a reboot (`watchdog_enable_caused_reboot()` in the Pico SDK). |
| 5 | `reset run` | Reset the chip and start the new image. |

The stock OpenOCD configurations save and restore the target RAM they use as a
buffer. The script skips that, which saves time, because the chip is reset
afterwards anyway.

## Requirements

### Hardware

- A **Raspberry Pi Debug Probe**, or a **Raspberry Pi Pico or Pico 2** running
  the [debugprobe](https://github.com/raspberrypi/debugprobe/releases) firmware
  (`debugprobe_on_pico.uf2` or `debugprobe_on_pico2.uf2`). Both identify
  themselves with USB id `2e8a:000c`.
- A **target board** with an RP2040 or RP2350 whose SWD pins (SWCLK, SWDIO and
  GND) can be reached:
  - With the Debug Probe, connect its `D` port to the target's debug connector or
    pins.
  - With a Pico running debugprobe, connect GP2 to SWCLK, GP3 to SWDIO and GND
    to GND.
- The target needs its own power supply. The probe does not power it.
- Optional: a connection from the probe's UART (`U` port, or GP4 (TX) and GP5
  (RX) on a Pico running debugprobe) to the target's serial console, to read its
  output with `picobootlog.sh` (see
  [Capturing the serial output](#capturing-the-serial-output)). Connect the
  probe's RX to the target's TX and the probe's TX to the target's RX. A Pico SDK
  program with default settings uses GP0 as TX and GP1 as RX.
- Optional: a USB cable from the target's USB port to the Windows host, to read
  the output of a program that writes to the board's own USB serial port
  (`pico_enable_stdio_usb`) with `picobootlog.sh`.

### Software

| Component | Runs on | Notes |
|-----------|---------|-------|
| Windows 10 or 11 with WSL 2 | Windows | Any common distribution. The commands below are for Ubuntu and Debian. |
| [usbipd-win](https://github.com/dorssel/usbipd-win) 4.0 or later | Windows | Shares the probe with WSL. `usbipd.exe` must be callable from WSL. |
| OpenOCD with RP2350 support | WSL | The [Raspberry Pi fork](https://github.com/raspberrypi/openocd), or upstream OpenOCD recent enough to provide `target/rp2350.cfg`. |
| Bash 4 or later, awk, grep, coreutils | WSL | Installed by default on common distributions. |
| usbutils (`lsusb`) | WSL | Optional. Without it, `picoflash.sh` skips the probe check and the automatic attach. |
| psmisc (`fuser`) | WSL | Optional. Lets `picobootlog.sh` detect that another program already has the serial port open. |
| picotool 2.0 or later | WSL | Optional. Used only in the [backup example](#back-up-a-board-before-overwriting-it). |

## Setup

### Step 1: Install usbipd-win and share the probe

On Windows, install usbipd-win from its
[releases page](https://github.com/dorssel/usbipd-win/releases) or with winget:

```powershell
winget install --interactive --exact dorssel.usbipd-win
```

Connect the probe. Then open a PowerShell or Command Prompt **as administrator**
and list the USB devices:

```powershell
usbipd list
```

```text
BUSID  VID:PID    DEVICE                                                STATE
2-4    2e8a:000c  CMSIS-DAP v2 Interface, USB Serial Device (COM25)     Not shared
```

Share the probe using its bus id. This only has to be done once. The setting
persists across reboots, but the probe may have to be shared again after it is
plugged into a different USB port.

```powershell
usbipd bind --busid 2-4
```

To read the board's own USB serial port with `picobootlog.sh`, share that port as
well. It is listed while the board runs a program that provides one, with USB id
`2e8a:0009` on an RP2350, `2e8a:000a` on an RP2040, or `cafe:4002` for the console
of a Frens emulator:

```text
BUSID  VID:PID    DEVICE                                                STATE
2-5    2e8a:0009  USB Serial Device (COM27), Reset                      Not shared
```

```powershell
usbipd bind --busid 2-5
```

The board reports its own serial number, so the setting is stored for that board
and USB id, and applies on any USB port. Share each board once for each USB id it
uses. A board in BOOTSEL mode has another USB id (`2e8a:0003` or `2e8a:000f`) and
is not affected. If `picobootlog.sh` finds the board's port not shared, it prints
the `usbipd bind` command for it and waits; the capture starts once the port has
been shared.

Attaching a shared device to WSL does not need administrator rights. The
scripts do it themselves. Check that WSL can run `usbipd.exe`:

```sh
command -v usbipd.exe
# /mnt/c/Program Files/usbipd-win/usbipd.exe
```

If nothing is printed, Windows `PATH` entries are not passed to WSL
(`appendWindowsPath = false` under `[interop]` in `/etc/wsl.conf`). Either add the
usbipd-win directory to `PATH`, or attach the devices by hand and use the `-n`
option.

### Step 2: Install OpenOCD

**Option A: build the Raspberry Pi fork (recommended).**

```sh
sudo apt install git build-essential automake autoconf libtool texinfo pkg-config libusb-1.0-0-dev
git clone https://github.com/raspberrypi/openocd.git --branch sdk-2.0.0 --recursive --depth=1
cd openocd
./bootstrap
./configure --disable-werror
make -j"$(nproc)"
sudo make install
```

This installs `openocd` in `/usr/local/bin` and its configuration scripts in
`/usr/local/share/openocd/scripts`. Check the installation:

```sh
openocd --version
ls /usr/local/share/openocd/scripts/target/rp2350.cfg
```

**Option B: use the OpenOCD installed by the Raspberry Pi Pico extension for
VS Code.** The extension places a prebuilt OpenOCD in
`~/.pico-sdk/openocd/<version>/`. It needs two libraries that are not always
installed, and its directory has to be on `PATH`:

```sh
sudo apt install libftdi1-2 libhidapi-hidraw0
export PATH="$HOME/.pico-sdk/openocd/0.12.0+dev:$PATH"
export OPENOCD_SCRIPTS="$HOME/.pico-sdk/openocd/0.12.0+dev/scripts"
```

Replace `0.12.0+dev` with the version directory on your system, and add the two
`export` lines to `~/.bashrc` to keep them.

### Step 3: Install usbutils and psmisc

```sh
sudo apt install usbutils psmisc
```

### Step 4: Give your user access to the probe

Without access rights, OpenOCD can only use the probe as root. OpenOCD ships a
udev rules file that grants the `plugdev` group access to every CMSIS-DAP
adapter, the Debug Probe included. Install it and add your user to that group:

```sh
sudo cp /usr/local/share/openocd/contrib/60-openocd.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
sudo usermod -aG plugdev "$USER"
```

The file is also in the `contrib/` directory of the OpenOCD source tree.

`picobootlog.sh` reads a serial port, such as `/dev/ttyACM0`, which belongs to
the `dialout` group. Check with `id -nG` that your user is a member,
and add it if not:

```sh
sudo usermod -aG dialout "$USER"
```

New group memberships take effect in a new login. Close all WSL windows, or run
`wsl --terminate <distribution>` from Windows.

udev rules only work in WSL when systemd is enabled. That is the default for
current Ubuntu images. Otherwise, add the following to `/etc/wsl.conf` and run
`wsl --shutdown` from Windows:

```ini
[boot]
systemd=true
```

### Step 5: Install the scripts

```sh
git clone https://github.com/PicoPlus-devel/picoflash-wsl.git
mkdir -p ~/.local/bin
install -m 755 picoflash-wsl/picoflash.sh picoflash-wsl/picobootlog.sh ~/.local/bin/
```

On Ubuntu, `~/.local/bin` is added to `PATH` at login once the directory exists.
On other distributions, add it to `PATH`, or install the scripts in
`/usr/local/bin` instead.

### Step 6: Check the setup

```sh
picoflash.sh -h
picobootlog.sh -h
```

Then connect a target and program a known image, such as `blink.elf` from
[pico-examples](https://github.com/raspberrypi/pico-examples):

```sh
picoflash.sh pico-examples/build/blink/blink.elf
```

If the target's UART is connected to the probe, check the serial connection with
`hello_serial.elf`, which prints `Hello, world!` once a second:

```sh
picobootlog.sh                                                          # first terminal
picoflash.sh pico-examples/build/hello_world/serial/hello_serial.elf   # second terminal
```

## Usage

```text
picoflash.sh [options] <image>
```

### Image formats

| Extension | Handling |
|-----------|----------|
| `.elf` | Load addresses are taken from the file. Preferred. |
| `.bin` | Raw image, written at the load address given with `-a` (default: start of flash). |
| `.hex` | Intel HEX. Load addresses are taken from the file. |
| `.uf2` | Not supported. OpenOCD cannot program UF2 files. Use the `.elf` or `.bin` from the same build, or copy the `.uf2` to the board in BOOTSEL mode. |

A Pico SDK project that calls `pico_add_extra_outputs()` produces the `.elf`,
`.bin`, `.hex` and `.uf2` side by side.

### Options

| Option | Description | Default |
|--------|-------------|---------|
| `-c <chip>` | Target chip: `rp2040`, `rp2350` or `rp2350-riscv`. Skips chip detection. | Detected |
| `-s <khz>` | SWD clock in kHz. Lower it, for example to 1000, when long or unshielded wires cause transfer errors. | 5000 |
| `-a <addr>` | Load address for `.bin` images. Ignored for `.elf` and `.hex`. | `0x10000000` (start of flash) |
| `-n` | Do not attach the probe to WSL automatically. | Attach |
| `-v` | Print the complete OpenOCD output. | Off |
| `-h`, `--help` | Print the built-in help and exit. | |

### Exit status

| Status | Meaning |
|--------|---------|
| 0 | The image was programmed and verified. |
| 1 | Programming failed, or the probe, the board, the image or OpenOCD could not be found. |
| 2 | Invalid command line. |

## Examples

### Program an ELF file

This is the usual case. The ELF file contains its own load addresses, so no
options are needed:

```sh
picoflash.sh build/app.elf
```

A run in which the probe still had to be attached and the board was running an
overclocked image (the sizes and times are only an illustration):

```text
Attaching the probe (bus id 2-4) to WSL
Detected rp2350
Programming build/app.elf
clk_sys lowered from 252 to 126 MHz for programming
wrote 413696 bytes from file build/app.elf in 5.012481s (80.598 KiB/s)
verified 413696 bytes in 0.204937s (1971.336 KiB/s)
Programmed, verified and started in 9 s
```

The first line appears only when the probe was not yet attached to WSL. The
`clk_sys` line appears only when the board was running above 150 MHz. The `wrote`
and `verified` lines come from OpenOCD.

### Program a raw binary

A `.bin` file has no addresses. By default it is written at `0x10000000`, the
start of flash, from where the chip boots:

```sh
picoflash.sh build/app.bin
```

### Program a raw binary at another address

Use `-a` to write a binary elsewhere in flash. One example is an application area
that lies behind a bootloader that stays at the start of flash. The address is the
flash address as the CPU sees it: `0x10000000` plus the offset in flash. Here the
offset is 512 KB:

```sh
picoflash.sh -a 0x10080000 app.bin
```

### Program an Intel HEX file

```sh
picoflash.sh firmware.hex
```

### Name the chip

Naming the chip skips the detection attempts. Give the configuration for what the
board runs **now**, not for the new image (see [Notes](#notes)):

```sh
picoflash.sh -c rp2040 build/app.elf         # RP2040
picoflash.sh -c rp2350 build/app.elf         # RP2350 currently running its Arm cores
picoflash.sh -c rp2350-riscv build/app.elf   # RP2350 currently running its RISC-V cores
```

### Use a lower SWD clock

Long, loose or unshielded wires between the probe and the board can cause transfer
errors. A lower SWD clock usually solves this:

```sh
picoflash.sh -s 1000 build/app.elf
```

### Find out why programming failed

When programming fails, the script prints the last few error and warning lines
from OpenOCD:

```text
Detected rp2040
Programming build/app.elf
Error: ...
Run with -v for the complete OpenOCD output.
picoflash.sh: programming failed
```

Run it again with `-v` to see the complete OpenOCD output as it happens. The
output goes to standard error, so it can be saved to a file:

```sh
picoflash.sh -v build/app.elf
picoflash.sh -v build/app.elf 2> openocd.log
```

### Do not attach the probe automatically

Attaching a device to WSL takes it away from Windows. Use `-n` when the script
must not do this on its own. Examples are a probe that is in use by a Windows tool,
or several probes connected to the PC, of which the script would attach the first
one listed. With `-n`, the script stops with an error if no probe is visible in
WSL. Attach the right probe by hand first:

```sh
usbipd.exe attach --wsl --busid 2-4
picoflash.sh -n build/app.elf
```

### Build and program in one step

```sh
cmake --build build && picoflash.sh build/app.elf
```

The exit status can be used in a script:

```sh
#!/usr/bin/env bash
if ! picoflash.sh build/app.elf; then
	echo "The board was not updated." >&2
	exit 1
fi
```

### Watch the serial output from the start

Boot messages are printed right after the reset that starts the new image, so
they are missed if the serial port is opened afterwards. Start `picobootlog.sh`
before programming, as described in
[Capturing the serial output](#capturing-the-serial-output).

### Back up a board before overwriting it

The script writes the image wherever the image says. A standalone image therefore
overwrites whatever is at the start of flash, such as a bootloader. To keep a copy
first, read the flash with OpenOCD. This only reads, and the board keeps running:

```sh
openocd -f interface/cmsis-dap.cfg -f target/rp2350.cfg -c "adapter speed 5000" \
	-c "init; dump_image backup.bin 0x10000000 0x400000; shutdown"
```

`0x400000` is 4 MB, the flash size of a Pico 2. Use `0x200000` for a Pico, or the
flash size of your board. Use `target/rp2040.cfg` for an RP2040, or
`target/rp2350-riscv.cfg` for an RP2350 running its RISC-V cores.

To see what the backup contains, and to restore it later:

```sh
picotool info -a backup.bin -t bin
picoflash.sh backup.bin
```

## Capturing the serial output

`picobootlog.sh` records the serial output of the target board. It reads one of
two ports:

| Port | Device | Requirement |
|------|--------|-------------|
| Probe UART | The UART bridge of the Debug Probe, USB id `2e8a:000c`. | The target's UART is connected to the probe (see [Hardware](#hardware)). |
| Board USB | The board's own USB serial port, USB id `2e8a:0009` on an RP2350 and `2e8a:000a` on an RP2040. The console of a Frens emulator built with `FRENS_USB_CDC_STDIO` has USB id `cafe:4002`. | The program on the board is built with `pico_enable_stdio_usb()` or `FRENS_USB_CDC_STDIO`, and the board's USB port is connected to the Windows host. |

Both appear in WSL as a `/dev/ttyACM<n>` device while they are attached. The
script finds the device by its USB id, shows what it receives in the terminal and
appends it to a log file, `~/picoboot.log` by default.

Boot messages are sent only once, while the board starts. Start the capture
before programming or resetting the board, or they are missed.

### Choosing the port

`-p` selects the probe's UART and `-u` the board's USB serial port. Without
either option, the script uses:

1. The board's USB serial port, if the board provides one, in WSL or on the
   Windows host.
2. Otherwise, the probe's UART.

A board that provides a USB serial port runs a program that writes its output
there, whereas a connected probe does not show whether the target's UART is
wired to it. Hence the order. Use `-p` to read the probe's UART while the board
also provides a USB serial port, for example when the program writes to both and
the boot messages are needed (see
[Read the board's USB serial port](#read-the-boards-usb-serial-port)).

If the board's port is listed on Windows but not shared, the script prints the
`usbipd bind` command that shares it, and waits until that has been done.

The board's USB serial port only exists while a program that provides it runs.
Before the board is programmed, it may run another program. Use `-u` in that
case: the script then waits for the port to appear.

### What picobootlog.sh does

1. It chooses the port, as described above.
2. If the port is not in WSL, it attaches the device with `usbipd.exe attach`, in
   the same way as `picoflash.sh`. It waits up to 10 seconds for the probe's
   port to appear. For the board's port it waits until the port appears, Ctrl-C
   is pressed or the time given with `-t` has passed.
3. It stops with an error if another program, such as minicom, already has the
   port open. Two programs that read the same port each receive only part of the
   data. This check needs `fuser` and is skipped without it.
4. It appends a header line with the date, the time, the device and the baud
   rate (`board USB` for the board's port) to the log file, so that the runs in
   it can be told apart.
5. It sets the port to 8 data bits, no parity and 1 stop bit, in raw mode, and
   opens it immediately afterwards. The data bits are set explicitly because raw
   mode does not change them, and a port left at 5 data bits by another program
   delivers only meaningless bytes below 0x20.
6. It copies everything it receives to the terminal and to the end of the log
   file, until Ctrl-C is pressed or the time given with `-t` has passed. Carriage
   returns are removed, so that the log has plain line endings. NUL bytes, which a
   board reset can put on the line, are removed as well: a single one makes `grep`
   treat the whole log file as binary.
7. When the board's USB serial port disappears, because the board is reset or
   programmed, it writes a line that marks the interruption, waits for the port
   to return, attaches it to WSL again and continues. Another line marks the
   moment the port is open again. When the probe's port disappears, the capture
   ends with an error.

The log file is only ever appended to. Delete it to start a new one.

### Options of picobootlog.sh

```text
picobootlog.sh [options]
```

| Option | Description | Default |
|--------|-------------|---------|
| `-p` | Read the UART of the Debug Probe. | Chosen automatically |
| `-u` | Read the board's USB serial port. | Chosen automatically |
| `-o <file>` | Log file to append to. The file and its directory are created when they do not exist. | `~/picoboot.log` |
| `-t <seconds>` | Stop after this many seconds instead of at Ctrl-C. The time includes any time spent waiting for the board's USB serial port. | Until Ctrl-C |
| `-d <device>` | Serial device. Without `-p` or `-u`, its USB id tells whether it is the probe or the board. | Found by USB id |
| `-b <baud>` | Baud rate of the probe's UART. The board's USB serial port does not use it. | 115200 |
| `-i <vid:pid>` | Also accept this USB id for the board's serial port, for a program with its own USB descriptors. Can be repeated. | `2e8a:0009`, `2e8a:000a` and `cafe:4002` are known |
| `-n` | Do not attach the probe or the board to WSL automatically. | Attach |
| `-h`, `--help` | Print the built-in help and exit. | |

| Exit status | Meaning |
|-------------|---------|
| 0 | The capture ended with Ctrl-C or after the time given with `-t`. |
| 1 | The port could not be found, opened or configured, or the probe's port closed during the capture. |
| 2 | Invalid command line. |

### Record the boot messages of a new image

Start the capture in one terminal:

```sh
picobootlog.sh
```

Program the board from a second terminal:

```sh
picoflash.sh build/app.elf
```

The first terminal shows the output of the new image. Press Ctrl-C there when
the output of interest has been received:

```text
===== 2026-11-23 11:06:42 CET  /dev/ttyACM0  115200 baud =====
Capturing until Ctrl-C, appending to /home/user/picoboot.log
<output of the board>
^C
Capture ended after 63 s; the log is in /home/user/picoboot.log
```

The header line goes to the terminal and to the log file. The other messages of
the script go to the terminal only.

### Read the board's USB serial port

```sh
picobootlog.sh -u                  # first terminal
picoflash.sh build/app.elf         # second terminal
```

Programming resets the board, so its USB serial port disappears and returns once
the new image runs. The capture follows it:

```text
Attaching the board's USB serial port (bus id 2-5) to WSL

===== 2026-12-07 10:15:02 CET  /dev/ttyACM1  board USB =====
Capturing until Ctrl-C, appending to /home/user/picoboot.log
<output of the old image>
----- 10:15:20  /dev/ttyACM1 closed -----
Attaching the board's USB serial port (bus id 2-5) to WSL
----- 10:16:07  /dev/ttyACM1 opened -----
<output of the new image>
^C
Capture ended after 85 s; the log is in /home/user/picoboot.log
```

The lines that start with `-----` go to the log file as well. The device name can
change when the port returns: after a reset, WSL keeps the old port listed for a
few seconds although it can no longer be opened, and the new port may get the
next number. The script recognizes the old port by its USB device number, which
is new for every connection, and skips it. For the same reason, name the board's
port with its `/dev/serial/by-id/` path when using `-d`, not with `/dev/ttyACM<n>`.

A Pico SDK program discards what it writes to the USB serial port while no host
has the port open. After a reset, the port has to appear on Windows, be attached
to WSL and be opened before output arrives, and everything printed before that
is lost. To keep the boot messages, let the program wait for the host before it
prints. `stdio_init_all()` waits up to the time set by
`PICO_STDIO_USB_CONNECT_WAIT_TIMEOUT_MS`:

```cmake
target_compile_definitions(app PRIVATE PICO_STDIO_USB_CONNECT_WAIT_TIMEOUT_MS=10000)
```

When no host opens the port, the program then continues after 10 seconds. A
Frens emulator does the same when it is built with `-DFRENS_USB_CDC_WAIT_MS=3000`,
which waits up to 3 seconds. Alternatively, enable the UART as well
(`pico_enable_stdio_uart`) and read it through the probe with `-p`.

Further points:

- The script does not attach a board in BOOTSEL mode, which has another USB id.
  It stays with Windows, so that UF2 files can still be copied to it.
- In USB drive mode, a Frens emulator re-enumerates as `cafe:4003`, its console
  plus the SD card. The script leaves that device to Windows as well, so that the
  drive stays available there, and continues when drive mode ends. To capture the
  console during drive mode too, add `-i cafe:4003`; the SD card is then attached
  to WSL instead of Windows, and `cafe:4003` must be shared once as well.
- The script sets the board's port to 115200 baud and ignores `-b`. A Pico SDK
  program reboots into BOOTSEL mode when the host selects 1200 baud.
- A program that uses TinyUSB directly, with its own USB descriptors, has another
  USB id. Add it with `-i`, for example `picobootlog.sh -u -i 1234:5678`. The
  option can be repeated.
- With `-n`, the script does not attach the board. To keep the port attached
  across resets without the script, run
  `usbipd.exe attach --wsl --busid <busid> --auto-attach` in a separate terminal.

### Capture and program in one terminal

With `-t`, the capture stops by itself and can run in the background:

```sh
picobootlog.sh -t 120 &
picoflash.sh build/app.elf
wait
```

The time starts when the capture starts, not when the board boots. It must cover
the programming time (about 45 seconds for a 2 MB image) plus the time you want
to watch the output. `wait` returns when the time has passed.

When the capture reads the probe's UART, this assumes that the probe is already
attached to WSL. Otherwise both scripts try to attach it at the same time, and
one of them can fail.

### Keep a separate log per board

```sh
picobootlog.sh -o ~/logs/hw2.log
```

### Read the log

List the runs in the log file with their line numbers, or show only the last
run:

```sh
grep -n '^===== ' ~/picoboot.log
tac ~/picoboot.log | sed '/^===== /q' | tac
```

### Use another serial device or baud rate

The script finds the ports of the probe and the board by their USB ids, whatever
`/dev/ttyACM<n>` number they receive. To read another device, pass it with `-d`.
`ls -l /dev/serial/by-id/` shows which device belongs to which USB device. Pass
a baud rate other than 115200 for the probe's UART with `-b`:

```sh
picobootlog.sh -d /dev/ttyUSB0 -b 921600
```

`picobootlog.sh` only reads. For an interactive terminal, in which input can also
be sent to the board, use `minicom -D /dev/ttyACM0 -b 115200` instead. Only one of
the two can have the port open at a time.

## Notes

- **RP2350 architecture.** An RP2350 runs either its Arm or its RISC-V cores, and
  the debugger can only reach the cores that are running. Chip detection, and the
  `-c` option, therefore follow what the board runs now, not the architecture of
  the new image. A RISC-V image can be programmed into a board that runs Arm code,
  and the other way round. The bootrom switches architecture when it boots the
  new image.
- **RP2040 rescue port.** The RP2040 has three debug ports on one SWD bus: one
  for each core and a rescue port. The `rp2040` configuration selects the port of
  a core by its id (SWD multidrop), and other chips ignore that selection. The
  `rp2350` configurations select no port, so on an RP2040 all three ports, the
  rescue port included, receive their power-up request. A rescue port with that
  request set holds the chip in reset until the board is power-cycled, and no
  configuration can reach the cores. Chip detection therefore tries `rp2040`
  first. Running OpenOCD by hand with an `rp2350` configuration on an RP2040 board
  has the same effect.
- **Crystal frequency.** The clock check assumes a 12 MHz crystal, as on the
  Raspberry Pi boards and most others. With a different crystal the calculated
  frequency is wrong, and an overclocked board may not be slowed down enough for
  programming.
- **Speed.** Over usbipd, the transfer rate is limited by USB round-trip latency,
  not by the SWD clock. Image data reaches the chip at roughly 85 KB/s. Including
  erase, programming and verification, a 2 MB image takes about 45 seconds.
  Raising `-s` above the default makes little difference.
- **What is erased.** Only the flash sectors covered by the image are erased and
  written. The rest of the flash, such as saved settings beyond the end of the
  image, is kept.
- **Native Linux.** Both scripts also run unchanged on a Linux system with the
  probe, and the board's USB port, connected directly. The devices are then
  already visible, so the attach step never runs. `picobootlog.sh` still follows
  the board's USB serial port across resets.

## Troubleshooting

### picoflash.sh

| Message | Cause and remedy |
|---------|------------------|
| `no Debug Probe (2e8a:000c) is connected to the Windows host` | usbipd-win does not list the probe. Check the USB cable and run `usbipd list` on Windows. A Pico in BOOTSEL mode, or one without the debugprobe firmware, has a different USB id. |
| `usbipd attach failed; share the probe once from an elevated Windows prompt with: usbipd bind --busid <busid>` | The probe has not been shared yet, or was moved to another USB port. Run the `usbipd bind` command shown, as administrator. |
| `the probe was attached but did not appear in WSL` | WSL did not see the device within 10 seconds. Run the script again, or check `lsusb` and `dmesg` in WSL. |
| `no Debug Probe (2e8a:000c) found in WSL; attach it from Windows with: usbipd attach --wsl --busid <busid>` | The probe is not attached, and the script did not attach it because `-n` was given or `usbipd.exe` is not on `PATH` (see [Step 1](#step-1-install-usbipd-win-and-share-the-probe)). |
| `no RP2040 or RP2350 answered; check the SWD wiring and that the board is powered` | The probe works, but no chip responded. Check that SWCLK, SWDIO and GND are connected and not swapped, and that the target is powered. Try a lower clock with `-s 1000`. An RP2040 that was earlier accessed with an `rp2350` configuration is held in reset; power-cycle the board (see [Notes](#notes)). |
| `OpenOCD cannot program UF2 files; use the .elf or .bin from the same build` | Use the `.elf`, `.bin` or `.hex` from the same build. |
| `openocd not found in PATH` | Install OpenOCD ([Step 2](#step-2-install-openocd)), or add its directory to `PATH`. |
| OpenOCD reports a permission or access error | Your user cannot open the probe's USB device. Install the udev rules and join the `plugdev` group ([Step 4](#step-4-give-your-user-access-to-the-probe)). |
| `unable to find a matching CMSIS-DAP device` when running OpenOCD by hand | The probe is not attached to WSL. Run `usbipd.exe attach --wsl --busid <busid>`, or let `picoflash.sh` attach it. |
| Programming fails now and then, or reports transfer errors | Use shorter wires or a lower SWD clock (`-s 1000`). Run with `-v` for details. |

### picobootlog.sh

| Message | Cause and remedy |
|---------|------------------|
| `neither a board with a USB serial port (2e8a:0009, 2e8a:000a, cafe:4002) nor a Debug Probe (2e8a:000c) is connected to the Windows host; use -u to wait for the board's port` | usbipd-win lists neither device. Check the USB cables and run `usbipd list` on Windows. If the board is about to be programmed with a program that provides a USB serial port, start the capture with `-u`. |
| `no Debug Probe (2e8a:000c) is connected to the Windows host` | `-p` was given, and usbipd-win does not list the probe. Check the USB cable and run `usbipd list` on Windows. |
| `usbipd attach failed; share the probe once from an elevated Windows prompt with: usbipd bind --busid <busid>` | The probe has not been shared yet, or was moved to another USB port. Run the `usbipd bind` command shown, as administrator. |
| `The board's USB serial port (bus id <busid>) is not shared. Share it once from an elevated Windows prompt with: usbipd bind --busid <busid>` | The board, or this USB id of it, has not been shared yet. Run the `usbipd bind` command shown, as administrator. The capture waits and starts once the port is shared. |
| `usbipd attach failed; retrying: <reason>` | The board's port could not be attached to WSL. The script keeps trying. A common cause is a Windows program, such as a serial terminal, that has the board's COM port open. Close it. |
| `Waiting for the board's USB serial port`, and nothing follows | The board does not run a program with a USB serial port, its USB port is not connected to the Windows host, or the program has its own USB id (use `-i`). With `-n`, the port must also be attached to WSL by hand. |
| `neither the board's USB serial port nor a Debug Probe was found in WSL; attach one from Windows with: usbipd attach --wsl --busid <busid>, or use -u to wait for the board's port` | Neither device is attached, and the script did not attach one because `-n` was given or `usbipd.exe` is not on `PATH`. |
| `no Debug Probe (2e8a:000c) found in WSL; attach it from Windows with: usbipd attach --wsl --busid <busid>` | As above, with `-p`. |
| `<device> does not exist; attach the probe from Windows with: usbipd attach --wsl --busid <busid>` | As above, with `-d`. |
| `the probe was attached, but its serial port did not appear` | WSL did not create the device within 10 seconds. Check `ls -l /dev/serial/by-id/` and `dmesg`. |
| `no read access to /dev/ttyACM0; add the user to its group (dialout)` | Add your user to the group named and log in again ([Step 4](#step-4-give-your-user-access-to-the-probe)). |
| `/dev/ttyACM0 is already open in process <pid>; close that program first` | Another program, such as minicom or an earlier capture still running in the background, reads the port. Close it, or end it with `kill <pid>`. |
| `/dev/ttyACM0 closed during the capture (exit status <n>); the log so far is in <file>` | The probe was unplugged or detached from WSL during the capture. |
| Nothing is shown after the header line | Probe UART: check that the probe's RX is connected to the target's TX, and that the board was started or reset after the capture began. Board USB: output printed before the port was opened is lost (see [Read the board's USB serial port](#read-the-boards-usb-serial-port)). |
| `<device> could not be opened; waiting for the board's USB serial port` | The port disappeared just as it was opened, usually because the board was reset at that moment. The script waits for the board's port to return. |
| A `closed` line is not followed by an `opened` line | The board did not return with a USB serial port: it is in BOOTSEL mode, runs a program without one, or has stopped. |
| The output is unreadable | The board uses a different baud rate on its UART. Pass it with `-b`. |
