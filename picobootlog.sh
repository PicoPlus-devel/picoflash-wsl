#!/usr/bin/env bash
#
# picobootlog.sh - captures the serial output of a Pico board, as delivered by
# the UART of a Raspberry Pi Debug Probe, shows it in the terminal and appends
# it to a log file. Run with -h for the full description.
#
set -euo pipefail

PROG=$(basename "$0")
PROBE_ID=2e8a:000c	# Raspberry Pi Debug Probe / debugprobe firmware (CMSIS-DAP v2)
DEVICE=/dev/ttyACM0
BAUD=115200
LOGFILE=$HOME/picoboot.log
DURATION=
AUTO_ATTACH=1

usage() {
	cat <<EOF
Usage: $PROG [options]

Reads the serial port of a Raspberry Pi Debug Probe, which carries the UART
output of the board it is connected to, and writes everything it receives to
the terminal and to the end of a log file. Before the capture starts, a header
line with the date and time is appended to the log file, so that the runs in
it can be told apart. Carriage returns are removed; the line breaks remain.
NUL bytes, which a board reset can put on the line, are removed as well: a
single one makes grep treat the whole log file as binary.

The capture runs until Ctrl-C is pressed, or for the time given with -t. Boot
messages are sent only once, while the board starts, so start the capture
before flashing or resetting the board.

Options:
  -o <file>     Log file to append to (default: $LOGFILE).
                The file and its directory are created when they do not exist.
  -t <seconds>  Stop after this many seconds instead of at Ctrl-C.
  -d <device>   Serial device (default: $DEVICE).
  -b <baud>     Baud rate (default: $BAUD).
  -n            Do not attach the probe to WSL automatically.
  -h, --help    Print this help and exit.

The port is set to 8 data bits, no parity and 1 stop bit, in raw mode. The
data bits are set explicitly: a port left at 5 data bits by another program
delivers only meaningless bytes below 0x20.

WSL and the probe:
  When the device does not exist, the probe ($PROBE_ID) is attached to WSL
  with usbipd-win, as picoflash.sh does:
      usbipd.exe attach --wsl --busid <busid>
  This requires the probe to have been shared once from an elevated Windows
  prompt with "usbipd bind --busid <busid>". Use -n to skip the attach.

  Only one program can read the port at a time. The script stops when another
  program, such as the minicom session of picoserial.sh, already has the
  device open.

Exit status:
  0  The capture ended with Ctrl-C or after the time given with -t.
  1  The device could not be opened, or it closed during the capture.
  2  Invalid command line.

Examples:
  $PROG
  $PROG -t 30 -o ~/logs/hw2.log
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

attach_probe() {
	local busid
	busid=$(usbipd.exe list 2> /dev/null | tr -d '\r' | awk -v id="$PROBE_ID" '$2 == id { print $1; exit }')
	[ -n "$busid" ] || die "$DEVICE does not exist, and no Debug Probe ($PROBE_ID) is connected to the Windows host"
	echo "Attaching the probe (bus id $busid) to WSL" >&2
	usbipd.exe attach --wsl --busid "$busid" > /dev/null ||
		die "usbipd attach failed; share the probe once from an elevated Windows prompt with: usbipd bind --busid $busid"
	for _ in $(seq 20); do
		[ -e "$DEVICE" ] && return
		sleep 0.5
	done
	die "the probe was attached, but $DEVICE did not appear"
}

[ "${1:-}" = "--help" ] && { usage; exit 0; }
while getopts ":o:t:d:b:nh" opt; do
	case $opt in
		o) LOGFILE=$OPTARG ;;
		t) DURATION=$OPTARG ;;
		d) DEVICE=$OPTARG ;;
		b) BAUD=$OPTARG ;;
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

if [ ! -e "$DEVICE" ]; then
	if [ -n "$AUTO_ATTACH" ] && command -v usbipd.exe > /dev/null; then
		attach_probe
	else
		die "$DEVICE does not exist; attach the probe from Windows with: usbipd attach --wsl --busid <busid>"
	fi
fi
[ -r "$DEVICE" ] || die "no read access to $DEVICE; add the user to its group ($(stat -c %G "$DEVICE"))"
if command -v fuser > /dev/null && pids=$(fuser "$DEVICE" 2> /dev/null); then
	die "$DEVICE is already open in process$pids; close that program first"
fi
stty -F "$DEVICE" "$BAUD" cs8 -parenb -cstopb cread clocal raw -echo ||
	die "cannot configure $DEVICE"

mkdir -p "$(dirname "$LOGFILE")"
printf '\n===== %s  %s  %s baud =====\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$DEVICE" "$BAUD" | tee -a "$LOGFILE"
if [ -n "$DURATION" ]; then
	echo "Capturing for $DURATION s, appending to $LOGFILE" >&2
else
	echo "Capturing until Ctrl-C, appending to $LOGFILE" >&2
fi

# Ctrl-C ends the pipeline, not the script, so that the result is reported.
interrupted=
trap 'interrupted=1' INT
reader=(cat "$DEVICE")
[ -z "$DURATION" ] || reader=(timeout "$DURATION" cat "$DEVICE")
rc=0
start=$SECONDS
"${reader[@]}" | stdbuf -o0 tr -d '\r\000' | tee -a "$LOGFILE" || rc=$?
trap - INT

echo >&2
if [ -n "$interrupted" ] || [ $rc -eq 124 ]; then
	echo "Capture ended after $((SECONDS - start)) s; the log is in $LOGFILE" >&2
	exit 0
fi
die "$DEVICE closed during the capture (exit status $rc); the log so far is in $LOGFILE"
