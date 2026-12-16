#!/usr/bin/env bash
#
# picobootlog.sh - captures the serial output of a Pico board, as delivered by
# the UART of a Raspberry Pi Debug Probe or by the board's own USB serial port,
# shows it in the terminal and appends it to a log file. Run with -h for the
# full description.
#
set -euo pipefail

PROG=$(basename "$0")
PROBE_ID=2e8a:000c		# Raspberry Pi Debug Probe / debugprobe firmware (CMSIS-DAP v2)
# USB serial port of a Pico SDK program on an RP2350 / RP2040, and the console of
# a Frens emulator (pico_shared, FRENS_USB_CDC_STDIO). In USB drive mode that
# console becomes cafe:4003, console plus SD card, which is left out so that the
# drive stays with Windows.
BOARD_IDS="2e8a:0009 2e8a:000a cafe:4002"
SOURCE=				# probe or usb; chosen automatically when empty
DEVICE=				# found by USB id when empty
FIXED=				# set when the device was given with -d
CLOSED=				# the board's ports that have closed (see tty_of)
BAUD=115200
USB_BAUD=115200			# never 1200: that reboots a Pico SDK board into BOOTSEL mode
LOGFILE=$HOME/picoboot.log
DURATION=
AUTO_ATTACH=1

usage() {
	cat <<EOF
Usage: $PROG [options]

Captures the serial output of an RP2040 or RP2350 board, and writes everything
it receives to the terminal and to the end of a log file. The output is read
from one of two ports:

  Probe UART    The UART bridge of a Raspberry Pi Debug Probe ($PROBE_ID). It
                carries the board's UART output when the probe's U port is
                connected to the board.
  Board USB     The board's own USB serial port. A Pico SDK program provides it
                when it is built with pico_enable_stdio_usb(). Its USB id is
                2e8a:0009 on an RP2350 and 2e8a:000a on an RP2040. The console
                of a Frens emulator built with FRENS_USB_CDC_STDIO has USB id
                cafe:4002.

Without -p or -u, the port is chosen automatically (see below).

Before the capture starts, a header line with the date and time is appended to
the log file, so that the runs in it can be told apart. Carriage returns are
removed; the line breaks remain. NUL bytes, which a board reset can put on the
line, are removed as well: a single one makes grep treat the whole log file as
binary.

The capture runs until Ctrl-C is pressed, or for the time given with -t. Boot
messages are sent only once, while the board starts, so start the capture
before flashing or resetting the board.

Options:
  -p            Read the UART of the Debug Probe.
  -u            Read the board's USB serial port.
  -o <file>     Log file to append to (default: $LOGFILE).
                The file and its directory are created when they do not exist.
  -t <seconds>  Stop after this many seconds instead of at Ctrl-C. The time
                includes any time spent waiting for the board's USB port.
  -d <device>   Serial device. By default, the device is found by its USB id.
  -b <baud>     Baud rate of the probe's UART (default: $BAUD). The board's USB
                serial port does not use it.
  -i <vid:pid>  Also accept this USB id for the board's serial port, for a
                program with its own USB descriptors. Can be repeated. Known
                without it: ${BOARD_IDS// /, }.
  -n            Do not attach the probe or the board to WSL automatically.
  -h, --help    Print this help and exit.

Choosing the port:
  Without -p or -u, the board's USB serial port is used when the board provides
  one, whether it is in WSL or on the Windows host. Otherwise the probe is
  used. A device given with -d is recognized by its USB id. To
  read the probe while the board also provides a USB serial port, use -p.

  A board that is not running a program with a USB serial port, for example
  because it is about to be programmed, is not detected. Use -u to wait for its
  port in that case.

The board's USB serial port:
  The port exists only while the program on the board runs. It disappears when
  the board is reset or programmed, and appears again when the program has
  started. The capture then waits for it, attaches it to WSL again and goes on.
  A line in the log marks each interruption. Ctrl-C and -t also end the
  capture while it waits. A board in BOOTSEL mode has another USB id, and is
  left to Windows. So is a Frens emulator in USB drive mode (cafe:4003), so
  that its SD card stays available to Windows; add -i cafe:4003 to capture
  its console during drive mode as well, with the SD card in WSL instead.

  A Pico SDK program discards its output until a host opens the port. Messages
  printed before that, which after a reset includes at least the first few
  seconds, are lost. To keep them, let the program wait for the host, for
  example by building it with PICO_STDIO_USB_CONNECT_WAIT_TIMEOUT_MS=10000
  (for a Frens emulator: -DFRENS_USB_CDC_WAIT_MS=3000), or read its UART
  through the probe instead.

The port is set to 8 data bits, no parity and 1 stop bit, in raw mode. The
data bits are set explicitly: a port left at 5 data bits by another program
delivers only meaningless bytes below 0x20.

WSL:
  The probe and the board are USB devices of the Windows host. When the port
  to be read is not in WSL, the device is attached with usbipd-win:
      usbipd.exe attach --wsl --busid <busid>
  This requires that the device has been shared once from an elevated Windows
  prompt with "usbipd bind --busid <busid>". The probe and the board are
  shared separately, and each board needs to be shared once, for each USB id
  it uses. While the board's port is not shared, the capture says so and
  waits; it starts once the port has been shared. Use -n to skip
  the attach; "usbipd attach --wsl --busid <busid> --auto-attach" then keeps
  the board's port attached across resets.

  Only one program can read the port at a time. The script stops when another
  program, such as minicom, already has the device open.

Exit status:
  0  The capture ended with Ctrl-C or after the time given with -t.
  1  The port could not be found, opened or configured, or the probe's port
     closed during the capture.
  2  Invalid command line.

Examples:
  $PROG
  $PROG -u -t 60
  $PROG -p -t 30 -o ~/logs/hw2.log
EOF
}

die() {
	echo "$PROG: $*" >&2
	exit 1
}

usage_error() {
	echo "$PROG: $*" >&2
	echo "Try '$PROG -h' for more information." >&2
	exit 2
}

can_attach() {
	[ -n "$AUTO_ATTACH" ] && command -v usbipd.exe > /dev/null
}

# has_id <word> <list>: true when <word> is in the space-separated <list>.
has_id() {
	[ -n "$1" ] && [[ " $2 " == *" $1 "* ]]
}

# usb_attr <device> <sep> <attr1> <attr2>: prints two sysfs attributes of the
# USB device behind serial port <device>, joined by <sep>. Prints nothing when
# the device has no such attributes.
usb_attr() {
	local usb a b
	usb=$(readlink -f "/sys/class/tty/$(basename "$(readlink -f "$1")")/device/..") &&
		a=$(< "$usb/$3") && b=$(< "$usb/$4") && echo "$a$2$b"
} 2> /dev/null

# usb_id <device>: prints the VID:PID of the USB device behind serial port <device>.
usb_id() {
	usb_attr "$1" : idVendor idProduct
}

# usb_instance <device>: prints the bus and device number of the USB device
# behind serial port <device>. Every connection of a device gets a new device
# number.
usb_instance() {
	usb_attr "$1" - busnum devnum
}

# tty_of <list>: sets FOUND to the first serial port in WSL whose USB device has
# one of the VID:PIDs in <list>. Skips the ports in CLOSED, which lists the
# board's ports that have closed by their usb_instance: after a reset, the port
# of the disconnected device stays listed for some seconds, and cannot be
# opened. Ports that have gone are dropped from CLOSED.
tty_of() {
	local tty dev instance listed=
	FOUND=
	for tty in /sys/class/tty/ttyACM*; do
		[ -e "$tty" ] || continue
		dev=/dev/${tty##*/}
		has_id "$(usb_id "$dev")" "$1" || continue
		instance=$(usb_instance "$dev")
		if has_id "$instance" "$CLOSED"; then
			listed+=" $instance"
		elif [ -z "$FOUND" ]; then
			FOUND=$dev
		fi
	done
	CLOSED=$listed
	[ -n "$FOUND" ]
}

# windows_dev <list>: prints the bus id and state (shared, notshared or attached)
# of the first USB device of the Windows host that has one of the VID:PIDs in
# <list>. Prints nothing when there is none.
windows_dev() {
	usbipd.exe list 2> /dev/null | tr -d '\r' | awk -v ids=" $1 " '
		/^Persisted:/ { exit }
		{ sub(/ +$/, "") }
		NF >= 3 && index(ids, " " $2 " ") {
			print $1, (/Not shared$/ ? "notshared" : / Attached$/ ? "attached" : "shared")
			exit
		}' || true
}

# find_device: true when the port to be read exists in WSL. Without -d, it sets
# DEVICE to that port.
find_device() {
	if [ -n "$FIXED" ]; then
		[ -e "$DEVICE" ] && ! has_id "$(usb_instance "$DEVICE")" "$CLOSED"
	elif [ "$SOURCE" = usb ]; then
		tty_of "$BOARD_IDS" && DEVICE=$FOUND
	else
		tty_of "$PROBE_ID" && DEVICE=$FOUND
	fi
}

time_left() {
	[ -z "$DURATION" ] || [ $((SECONDS - start)) -lt "$DURATION" ]
}

# choose_source: sets SOURCE when neither -p nor -u was given (see "Choosing the
# port" in the usage text).
choose_source() {
	if [ -n "$FIXED" ]; then
		SOURCE=probe
		[ -e "$DEVICE" ] && has_id "$(usb_id "$DEVICE")" "$BOARD_IDS" && SOURCE=usb
		return 0
	fi
	if tty_of "$BOARD_IDS"; then
		SOURCE=usb
		return
	fi
	if can_attach && [ -n "$(windows_dev "$BOARD_IDS")" ]; then
		SOURCE=usb
		return
	fi
	SOURCE=probe
}

# attach_probe: attaches the probe to WSL and waits for its serial port.
attach_probe() {
	local busid state
	read -r busid state <<< "$(windows_dev "$PROBE_ID")"
	if [ -z "$busid" ]; then
		[ -z "$AUTO" ] || die "neither a board with a USB serial port (${BOARD_IDS// /, }) nor a Debug Probe ($PROBE_ID)" \
			"is connected to the Windows host; use -u to wait for the board's port"
		die "no Debug Probe ($PROBE_ID) is connected to the Windows host"
	fi
	if [ "$state" != attached ]; then
		echo "Attaching the probe (bus id $busid) to WSL" >&2
		usbipd.exe attach --wsl --busid "$busid" > /dev/null ||
			die "usbipd attach failed; share the probe once from an elevated Windows prompt with: usbipd bind --busid $busid"
	fi
	for _ in $(seq 20); do
		find_device && return
		sleep 0.5
	done
	die "the probe was attached, but ${FIXED:+$DEVICE}${FIXED:-its serial port} did not appear"
}

# wait_for_board: waits until the board's USB serial port exists in WSL, and
# attaches it when it appears on the Windows host instead. Returns 1 at Ctrl-C
# or when the time given with -t has passed.
wait_for_board() {
	local busid= state= out failed= unshared=
	while [ -z "$interrupted" ] && time_left; do
		find_device && return 0
		if can_attach; then
			read -r busid state <<< "$(windows_dev "$BOARD_IDS")"
		fi
		if [ -n "$announce" ] && [[ $state == "" || $state == attached ]]; then
			echo "Waiting for the board's USB serial port${FIXED:+ $DEVICE}" >&2
			announce=
		fi
		case $state in
			shared)
				[ -n "$failed" ] || echo "Attaching the board's USB serial port (bus id $busid) to WSL" >&2
				if ! out=$(usbipd.exe attach --wsl --busid "$busid" 2>&1 < /dev/null); then
					# Retried until it works; reported once.
					out=$(tr -d '\r' <<< "$out")
					[ -n "$failed" ] || echo "usbipd attach failed; retrying${out:+: $out}" >&2
					failed=1
				fi
				;;
			notshared)
				# Waits, so that the port can be shared meanwhile; reported once.
				[ -n "$unshared" ] || echo "The board's USB serial port (bus id $busid) is not shared." \
					"Share it once from an elevated Windows prompt with: usbipd bind --busid $busid" >&2
				unshared=1
				;;
		esac
		sleep 0.5 || true
	done
	return 1
}

# prepare_device: checks that the port can be opened. Returns 1 when the port
# has disappeared.
prepare_device() {
	local pids
	# udev gives a new port its group just after the port appears.
	for _ in $(seq 10); do
		[ -r "$DEVICE" ] && break
		sleep 0.2 || true
	done
	[ -e "$DEVICE" ] || return 1
	[ -r "$DEVICE" ] || die "no read access to $DEVICE; add the user to its group ($(stat -c %G "$DEVICE"))"
	if command -v fuser > /dev/null && pids=$(fuser "$DEVICE" 2> /dev/null); then
		die "$DEVICE is already open in process$pids; close that program first"
	fi
}


[ "${1:-}" = "--help" ] && { usage; exit 0; }
while getopts ":puo:t:d:b:i:nh" opt; do
	case $opt in
		p | u)
			[ -z "$SOURCE" ] || usage_error "-p and -u cannot be combined"
			SOURCE=probe
			[ "$opt" = p ] || SOURCE=usb
			;;
		o) LOGFILE=$OPTARG ;;
		t) DURATION=$OPTARG ;;
		d) DEVICE=$OPTARG FIXED=1 ;;
		b) BAUD=$OPTARG ;;
		i) BOARD_IDS+=" ${OPTARG,,}" ;;
		n) AUTO_ATTACH= ;;
		h) usage; exit 0 ;;
		:) usage_error "option -$OPTARG requires an argument" ;;
		*) usage_error "unknown option -$OPTARG" ;;
	esac
done
shift $((OPTIND - 1))
[ $# -eq 0 ] || usage_error "unexpected argument: $1"
[[ $BAUD =~ ^[0-9]+$ ]] || usage_error "baud rate must be a number: $BAUD"
[ -z "$DURATION" ] || [[ $DURATION =~ ^[1-9][0-9]*$ ]] || usage_error "duration must be a whole number of seconds: $DURATION"
[[ $BOARD_IDS =~ ^[0-9a-f]{4}:[0-9a-f]{4}( [0-9a-f]{4}:[0-9a-f]{4})*$ ]] || usage_error "USB id must be given as vid:pid in hexadecimal: ${BOARD_IDS##* }"

AUTO=
if [ -z "$SOURCE" ]; then
	AUTO=1
	choose_source
fi

if [ "$SOURCE" = probe ]; then
	speed=$BAUD
	header="$BAUD baud"
	if ! find_device; then
		if can_attach; then
			attach_probe
		elif [ -n "$FIXED" ]; then
			die "$DEVICE does not exist; attach the probe from Windows with: usbipd attach --wsl --busid <busid>"
		elif [ -n "$AUTO" ]; then
			die "neither the board's USB serial port nor a Debug Probe was found in WSL;" \
				"attach one from Windows with: usbipd attach --wsl --busid <busid>, or use -u to wait for the board's port"
		else
			die "no Debug Probe ($PROBE_ID) found in WSL; attach it from Windows with: usbipd attach --wsl --busid <busid>"
		fi
	fi
else
	speed=$USB_BAUD
	header="board USB"
fi
STTY_FAILED=99
# Where stty and cat report errors: on the board's port, failures to open a port
# that is being removed and I/O errors at a disconnect are expected.
exec 3> /dev/null
errors=2
[ "$SOURCE" = probe ] || errors=3
exec 4>&1	# the terminal, for header lines written before cat starts

# mark <format> <args>...: writes a header line to the terminal and to the log
# file, with builtins only.
mark() {
	# shellcheck disable=SC2059
	printf "$@" >&4
	# shellcheck disable=SC2059
	printf "$@" >> "$LOGFILE"
}

mkdir -p "$(dirname "$LOGFILE")"

# Ctrl-C ends the capture, not the script, so that the result is reported.
interrupted=
trap 'interrupted=1' INT
start=$SECONDS
opened=
announce=1	# wait_for_board reports once that it waits
while :; do
	if [ "$SOURCE" = usb ]; then
		wait_for_board || break
	fi
	instance=$(usb_instance "$DEVICE")
	if ! prepare_device; then
		[ "$SOURCE" = usb ] || die "$DEVICE disappeared"
		CLOSED+=" $instance"
		continue
	fi
	[ -z "$interrupted" ] || break

	reader=(cat "$DEVICE")
	if [ -n "$DURATION" ]; then
		time_left || break
		# --foreground keeps cat in this process group, so that Ctrl-C reaches it.
		reader=(timeout --foreground $((DURATION - (SECONDS - start))) cat "$DEVICE")
	fi
	# stty opens and closes the port, and closing it clears DTR. A Pico SDK
	# program discards its USB output while DTR is clear, so cat opens the port
	# right after stty. The header, or the line that marks a reopened port, is
	# written in between, with builtins only, once the port could be opened.
	rc=0
	{
		stty -F "$DEVICE" "$speed" cs8 -parenb -cstopb cread clocal raw -echo 2>&$errors || exit $STTY_FAILED
		if [ -n "$opened" ]; then
			mark -- '----- %(%T)T  %s opened -----\n' -1 "$DEVICE"
		else
			mark '\n===== %(%Y-%m-%d %H:%M:%S %Z)T  %s  %s =====\n' -1 "$DEVICE" "$header"
			if [ -n "$DURATION" ]; then
				echo "Capturing for $((DURATION - (SECONDS - start))) s, appending to $LOGFILE" >&2
			else
				echo "Capturing until Ctrl-C, appending to $LOGFILE" >&2
			fi
		fi
		exec "${reader[@]}" 2>&$errors
	} | stdbuf -o0 tr -d '\r\000' | tee -a "$LOGFILE" || rc=$?
	[ $rc -eq $STTY_FAILED ] || opened=1 announce=
	[ -z "$interrupted" ] && [ $rc -ne 124 ] || break

	if [ "$SOURCE" = probe ]; then
		[ $rc -ne $STTY_FAILED ] || die "cannot configure $DEVICE"
		die "$DEVICE closed during the capture (exit status $rc); the log so far is in $LOGFILE"
	fi
	# The board's port closed or could not be opened: its device has been
	# disconnected. Wait for the next one.
	CLOSED+=" $instance"
	if [ $rc -eq $STTY_FAILED ]; then
		echo "$DEVICE could not be opened; waiting for the board's USB serial port" >&2
	else
		mark -- '----- %(%T)T  %s closed -----\n' -1 "$DEVICE"
	fi
done
trap - INT

echo >&2
if [ -n "$opened" ]; then
	echo "Capture ended after $((SECONDS - start)) s; the log is in $LOGFILE" >&2
elif [ "$SOURCE" = usb ]; then
	echo "Capture ended after $((SECONDS - start)) s; the board's USB serial port did not appear" >&2
else
	echo "Capture ended after $((SECONDS - start)) s, before $DEVICE was opened" >&2
fi
