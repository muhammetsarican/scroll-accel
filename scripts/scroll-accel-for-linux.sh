#!/bin/bash

set -e

SERVICE_NAME="scroll-accel"
VERSION="0.1.0"
RELEASES_URL="https://github.com/muhammetsarican/scroll-accel/releases"
SCRIPT_PATH="/usr/local/bin/scroll-accel.py"
CLI_PATH="/usr/local/bin/scroll-accel"
SERVICE_PATH="/etc/systemd/system/${SERVICE_NAME}.service"
CONF_PATH="/etc/scroll-accel.conf"
MODULES_CONF="/etc/modules-load.d/scroll-accel.conf"
OLD_MODULES_CONF="/etc/modules-load.d/uinput.conf"   # Written by old versions
STATE_DIR="/var/lib/scroll-accel"
EVDEV_MARKER="$STATE_DIR/installed-python-evdev"     # Exists if this script installed python-evdev

show_help() {
    cat << 'HELP_TEXT_END'
Usage: scroll-accel [OPTION] (or ./scroll-accel-for-linux.sh [OPTION])

Options:
  --install [version]   Install this version, or a released one (e.g. --install 0.1.0), and start it (default)
  --update              Install the latest release
  --start               Start the service
  --stop                Stop the service until the next boot
  --restart             Restart the service
  --status              Show the service status
  --top-speed <number>  Set the maximum multiplier (2-300, e.g. --top-speed 8)
  --slowness <number>   Set how slowly speed builds up (1-10, higher = slower, e.g. --slowness 4)
  --default             Restore all default settings (top speed 20, slowness 3.5)
  --uninstall           Remove the service and the command, keep settings and dependencies
  --purge               Remove everything (settings, uinput, and python-evdev if this script installed it)
  --version             Show the version
  --help                Show this help

Settings: /etc/scroll-accel.conf (after editing, run: scroll-accel --restart)
HELP_TEXT_END
}

write_default_config() {
    sudo tee "$CONF_PATH" > /dev/null << 'CONF_FILE_END'
# scroll-accel settings. After editing, run: scroll-accel --restart
# Times are in seconds: BUILD_GAP <= HOLD_GAP < RESET_TIMEOUT

# Multipliers to step through while scrolling fast, lowest to highest
CURVE = 1, 1, 1, 1, 1.25, 1.5, 1.75, 2, 2.3, 2.6, 3, 3.5, 4, 4.5, 5, 7, 10, 15, 20
# Top speed: cuts the curve here, or extends it if higher
MAX_MULT = 20
# Fast ticks needed to move one step along the curve (higher = slower build-up)
SLOWNESS = 3.5
# Ticks closer together than this build up speed
BUILD_GAP = 0.15
# Pauses up to this long keep the current speed
HOLD_GAP = 0.6
# After HOLD_GAP speed fades, and is back to 1x at this point
RESET_TIMEOUT = 1.5
CONF_FILE_END
}

# Downloads a released version of this script and installs it. $1: a version like 0.1.0, or "latest"
install_release() {
    local version=${1#v} url="$RELEASES_URL/latest/download/scroll-accel-for-linux.sh"
    if [ "$version" != "latest" ]; then
        if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "Error: Enter a version like 0.1.0. All versions: $RELEASES_URL"
            exit 1
        fi
        url="$RELEASES_URL/download/v$version/scroll-accel-for-linux.sh"
    fi
    RELEASE_FILE=$(mktemp)
    trap 'rm -f "$RELEASE_FILE"' EXIT
    echo ">>> Downloading scroll-accel ($version)..."
    if ! curl -fsSL "$url" -o "$RELEASE_FILE"; then
        echo "Error: Could not download this version. Nothing was changed. All versions: $RELEASES_URL"
        exit 1
    fi
    # With "curl ... | bash", stdin is the rest of this script
    bash "$RELEASE_FILE" --install < /dev/null
}

install_service() {
    local self="${BASH_SOURCE[0]:-}"
    # With "curl ... | bash" there is no file to copy, so get the latest release
    if [ ! -f "$self" ]; then
        install_release latest
        return
    fi

    echo ">>> [1/4] Checking the required package (python-evdev)..."
    if ! /usr/bin/python3 -c 'import evdev' &>/dev/null; then
        if ! command -v pacman &>/dev/null; then
            echo "Error: python-evdev was not found. Install it with your package manager and try again"
            echo "      (Debian/Ubuntu/Fedora: python3-evdev)."
            exit 1
        fi
        sudo pacman -S --needed --noconfirm python-evdev
        sudo mkdir -p "$STATE_DIR"
        sudo touch "$EVDEV_MARKER"
    fi

    echo ">>> [2/4] Loading the uinput kernel module..."
    sudo modprobe uinput
    # Move the file left by an old install to its new name
    if [ -f "$SERVICE_PATH" ] && [ ! -f "$MODULES_CONF" ] \
        && [ "$(cat "$OLD_MODULES_CONF" 2>/dev/null)" = "uinput" ]; then
        sudo rm -f "$OLD_MODULES_CONF"
    fi
    echo "uinput" | sudo tee "$MODULES_CONF" > /dev/null

    echo ">>> [3/4] Writing the scroll service ($SCRIPT_PATH)..."
    sudo tee "$SCRIPT_PATH" > /dev/null << 'PYTHON_CODE_END'
#!/usr/bin/env python3
import array
import fcntl
import glob
import selectors
import socket
import struct
import sys
from evdev import InputDevice, UInput, ecodes

CONF_PATH = "/etc/scroll-accel.conf"
VIRTUAL_NAME = "Virtual Scroll Accelerator"

DEFAULTS = {
    "MAX_MULT": 20.0,
    "SLOWNESS": 3.5,
    "CURVE": [1.0, 1.0, 1.0, 1.0, 1.25, 1.5, 1.75, 2.0, 2.3, 2.6,
              3.0, 3.5, 4.0, 4.5, 5.0, 7.0, 10.0, 15.0, 20.0],
    "BUILD_GAP": 0.15,
    "HOLD_GAP": 0.6,
    "RESET_TIMEOUT": 1.5,
}

SLOW_GRACE = 2       # Slow ticks in a row that are allowed before speed drops
SLOW_DECAY = 0.6     # Each further slow tick multiplies the curve position by this

# linux/input.h
EVIOCSMASK = 0x40104593
EVIOCSCLOCKID = 0x400445A0
CLOCK_MONOTONIC = 1
NETLINK_KOBJECT_UEVENT = 15


def parse_value(key, text):
    values = [float(v) for v in (text.split(",") if key == "CURVE" else [text])]
    if not all(0 < v < 1000 for v in values):
        raise ValueError
    if key != "CURVE":
        return values[0]
    if values[0] < 1 or values != sorted(values):
        raise ValueError
    return values


def load_config(path=CONF_PATH):
    cfg = dict(DEFAULTS)
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.readlines()
    except OSError:
        return cfg
    for line in lines:
        key, sep, value = line.split("#", 1)[0].partition("=")
        key = key.strip()
        if not sep or key not in cfg:
            continue
        try:
            cfg[key] = parse_value(key, value)
        except ValueError:
            print(f"Ignored an invalid setting: {line.strip()}", file=sys.stderr)
    if not cfg["BUILD_GAP"] <= cfg["HOLD_GAP"] < cfg["RESET_TIMEOUT"]:
        print("BUILD_GAP <= HOLD_GAP < RESET_TIMEOUT is required; using the default times",
              file=sys.stderr)
        for key in ("BUILD_GAP", "HOLD_GAP", "RESET_TIMEOUT"):
            cfg[key] = DEFAULTS[key]
    return cfg


def build_curve(curve, max_mult):
    """Cuts the curve at MAX_MULT, or extends it at its last growth rate if MAX_MULT is higher."""
    max_mult = max(1.0, max_mult)
    result = [v for v in curve if v < max_mult]
    if len(result) == len(curve):
        ratio = max(1.1, curve[-1] / curve[-2]) if len(curve) > 1 else 1.1
        while result[-1] * ratio < max_mult:
            result.append(result[-1] * ratio)
    return result + [max_mult]


class Accelerator:
    """Acceleration state of one mouse. level = (fractional) position on the speed curve."""

    def __init__(self, cfg):
        self.curve = build_curve(cfg["CURVE"], cfg["MAX_MULT"])
        self.level_step = 1 / cfg["SLOWNESS"]
        self.build_gap = cfg["BUILD_GAP"]
        self.hold_gap = cfg["HOLD_GAP"]
        self.reset_gap = cfg["RESET_TIMEOUT"]
        self.last_time = float("-inf")
        self.reset(0)

    def reset(self, direction):
        self.direction = direction
        self.level = 0.0
        self.carry = 0.0
        self.slow = 0

    def multiplier(self):
        i = int(self.level)
        if i >= len(self.curve) - 1:
            return self.curve[-1]
        return self.curve[i] + (self.curve[i + 1] - self.curve[i]) * (self.level - i)

    def tick(self, value, t):
        """Handles a real wheel event and returns the (signed) number of ticks to add."""
        direction = 1 if value > 0 else -1
        gap = t - self.last_time
        self.last_time = t

        # Reset at once after a change of direction OR a long pause
        if direction != self.direction or not 0 <= gap < self.reset_gap:
            self.reset(direction)
            return 0

        if gap <= self.build_gap:
            self.slow = 0
            self.level = min(len(self.curve) - 1, self.level + self.level_step)
        else:
            # Lifting the finger keeps the speed, scrolling slowly on purpose lowers it
            self.slow += 1
            if self.slow > SLOW_GRACE:
                self.level *= SLOW_DECAY
            if gap > self.hold_gap:
                self.level *= (self.reset_gap - gap) / (self.reset_gap - self.hold_gap)
            if self.level < 1:
                self.level = self.carry = 0.0

        # Carry the fraction over, so speed changes smoothly and not in whole steps
        self.carry += (self.multiplier() - 1) * abs(value)
        extra = int(self.carry)
        self.carry -= extra
        return direction * extra


def set_event_mask(dev, ev_type, codes):
    """Tells the kernel to send only the given codes of this type."""
    bits = bytearray(96)
    for code in codes:
        bits[code // 8] |= 1 << (code % 8)
    buf = array.array("B", bits)
    fcntl.ioctl(dev.fd, EVIOCSMASK, struct.pack("=IIQ", ev_type, len(buf), buf.buffer_info()[0]))


def prepare(dev):
    # Keep mouse movement and buttons from waking the process. If this fails, it only
    # uses more CPU; main() filters the events anyway.
    try:
        set_event_mask(dev, ecodes.EV_REL, [ecodes.REL_WHEEL])
        set_event_mask(dev, ecodes.EV_SYN, [ecodes.EV_SYN, ecodes.EV_REL])
        fcntl.ioctl(dev.fd, EVIOCSCLOCKID, struct.pack("i", CLOCK_MONOTONIC))
    except OSError as e:
        print(f"{dev.path}: could not set the event filter: {e}", file=sys.stderr)


def add_mice(sel, known_paths, cfg):
    for path in glob.glob("/dev/input/event*"):
        if path in known_paths:
            continue
        try:
            dev = InputDevice(path)
        except OSError:
            continue
        try:
            wheel = ecodes.REL_WHEEL in dev.capabilities().get(ecodes.EV_REL, ())
        except OSError:
            wheel = False
        if not wheel or dev.name == VIRTUAL_NAME:
            dev.close()
            continue
        prepare(dev)
        sel.register(dev, selectors.EVENT_READ, Accelerator(cfg))
        known_paths.add(path)
        print(f"Watching: {dev.name} ({path})", flush=True)


def open_hotplug():
    s = socket.socket(socket.AF_NETLINK, socket.SOCK_DGRAM | socket.SOCK_NONBLOCK,
                      NETLINK_KOBJECT_UEVENT)
    s.bind((0, 1))
    return s


def input_added(hotplug):
    """Reads the waiting kernel messages. True if there is a new input device."""
    added = False
    while True:
        try:
            msg = hotplug.recv(65536)
        except BlockingIOError:
            return added
        except OSError:      # ENOBUFS: a message may be lost, so scan again
            added = True
            continue
        if msg.startswith(b"add@") and b"\0SUBSYSTEM=input\0" in msg:
            added = True


def main():
    cfg = load_config()
    ui = UInput({ecodes.EV_REL: [ecodes.REL_WHEEL]}, name=VIRTUAL_NAME)
    sel = selectors.DefaultSelector()
    known_paths = set()

    # Listen first, then scan, so a mouse connected in between is not missed
    hotplug = open_hotplug()
    sel.register(hotplug, selectors.EVENT_READ)
    add_mice(sel, known_paths, cfg)

    try:
        while True:
            rescan = False
            for key, _ in sel.select():
                if key.fileobj is hotplug:
                    rescan = input_added(hotplug)
                    continue
                dev, accel = key.fileobj, key.data
                try:
                    events = list(dev.read())
                except BlockingIOError:
                    continue
                except OSError:      # Mouse disconnected
                    sel.unregister(dev)
                    known_paths.discard(dev.path)
                    dev.close()
                    rescan = True
                    continue
                for event in events:
                    if (event.type == ecodes.EV_REL and event.code == ecodes.REL_WHEEL
                            and event.value):
                        extra = accel.tick(event.value, event.timestamp())
                        if extra:
                            ui.write(ecodes.EV_REL, ecodes.REL_WHEEL, extra)
                            ui.syn()
            if rescan:
                add_mice(sel, known_paths, cfg)
    finally:
        ui.close()


if __name__ == "__main__":
    main()
PYTHON_CODE_END
    sudo chmod +x "$SCRIPT_PATH"

    # Do not copy the file onto itself when run as the installed command
    if ! [ "$self" -ef "$CLI_PATH" ]; then
        sudo install -m 755 "$self" "$CLI_PATH"
    fi

    # Back up settings in the old format (without CURVE), keep current ones
    if [ -f "$CONF_PATH" ] && ! grep -q '^[[:space:]]*CURVE[[:space:]]*=' "$CONF_PATH"; then
        sudo mv "$CONF_PATH" "$CONF_PATH.bak"
        echo ">>> Old settings saved as: $CONF_PATH.bak"
    fi
    # Replace the old default curve if it was never edited
    if [ -f "$CONF_PATH" ]; then
        sudo sed -i 's/^CURVE = 1, 1, 1, 2, 3, 5, 10, 15, 20$/CURVE = 1, 1, 1, 1, 1.25, 1.5, 1.75, 2, 2.3, 2.6, 3, 3.5, 4, 4.5, 5, 7, 10, 15, 20/' "$CONF_PATH"
    fi
    if [ -f "$CONF_PATH" ] && ! grep -q '^[[:space:]]*SLOWNESS[[:space:]]*=' "$CONF_PATH"; then
        printf '%s\n' "# Fast ticks needed to move one step along the curve (higher = slower build-up)" \
            "SLOWNESS = 3.5" | sudo tee -a "$CONF_PATH" > /dev/null
    fi
    if [ ! -f "$CONF_PATH" ]; then
        write_default_config
    fi

    echo ">>> [4/4] Installing and starting the systemd service..."
    sudo tee "$SERVICE_PATH" > /dev/null << UNIT_FILE_END
[Unit]
Description=Dynamic Mouse Scroll Accelerator

[Service]
Type=simple
ExecStart=/usr/bin/python3 -B $SCRIPT_PATH
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
UNIT_FILE_END

    sudo systemctl daemon-reload
    sudo systemctl enable "$SERVICE_NAME"
    sudo systemctl restart "$SERVICE_NAME"
    echo ">>> scroll-accel $VERSION is installed and running. For options, run: scroll-accel --help"
}

uninstall_service() {
    local purge_all=$1
    echo ">>> Stopping the service and removing its files..."
    sudo systemctl disable --now "$SERVICE_NAME" 2>/dev/null || true
    sudo rm -f "$SERVICE_PATH" "$SCRIPT_PATH" "$MODULES_CONF" "$CLI_PATH"
    sudo systemctl daemon-reload
    sudo systemctl reset-failed "$SERVICE_NAME" 2>/dev/null || true

    if [[ "$purge_all" == "true" ]]; then
        echo ">>> Removing the kernel module and dependencies..."
        sudo modprobe -r uinput 2>/dev/null || true
        if [ -f "$EVDEV_MARKER" ]; then
            sudo pacman -Rns --noconfirm python-evdev || echo "Warning: python-evdev could not be removed (another package may need it)."
        elif pacman -Qi python-evdev &>/dev/null; then
            echo "Note: python-evdev is kept, because this script did not install it. To remove it: sudo pacman -Rns python-evdev"
        fi
        sudo rm -f "$CONF_PATH" "$CONF_PATH.bak"
        sudo rm -rf "$STATE_DIR"
        echo ">>> Removed, including settings."
    else
        echo ">>> Removed. Settings are kept: $CONF_PATH"
    fi
}

# Writes a setting to the config file and restarts the service
set_config() {
    local key=$1 value=$2
    if [ ! -f "$CONF_PATH" ]; then
        echo "Error: Not installed yet, or an old version. Run --install first."
        exit 1
    fi
    if grep -q "^[[:space:]]*${key}[[:space:]]*=" "$CONF_PATH"; then
        sudo sed -i "s/^[[:space:]]*${key}[[:space:]]*=.*/${key} = ${value}/" "$CONF_PATH"
    else
        echo "${key} = ${value}" | sudo tee -a "$CONF_PATH" > /dev/null
    fi
    sudo systemctl restart "$SERVICE_NAME"
}

set_speed() {
    local new_speed=$1
    if ! [[ "$new_speed" =~ ^[1-9][0-9]{0,2}$ ]] || (( new_speed < 2 || new_speed > 300 )); then
        echo "Error: Enter a whole number from 2 to 300 (e.g. --top-speed 8)."
        exit 1
    fi
    set_config MAX_MULT "$new_speed"
    echo ">>> Top speed set to ${new_speed}x."
}

set_slowness() {
    local value=$1
    if ! [[ "$value" =~ ^([1-9](\.[0-9]+)?|10)$ ]]; then
        echo "Error: Enter a number from 1 to 10 (e.g. --slowness 4)."
        exit 1
    fi
    set_config SLOWNESS "$value"
    echo ">>> Slowness set to ${value}."
}

reset_defaults() {
    if [ ! -f "$CONF_PATH" ]; then
        echo "Error: Not installed yet, or an old version. Run --install first."
        exit 1
    fi
    sudo cp "$CONF_PATH" "$CONF_PATH.bak"
    write_default_config
    sudo systemctl restart "$SERVICE_NAME"
    echo ">>> Defaults restored. Previous settings: $CONF_PATH.bak"
}

case "${1:---install}" in
    --install)
        if [ -n "${2:-}" ]; then install_release "$2"; else install_service; fi
        ;;
    --update)
        install_release latest
        ;;
    --version|-v)
        echo "scroll-accel $VERSION"
        ;;
    --start)
        sudo systemctl start "$SERVICE_NAME"
        echo ">>> Started."
        ;;
    --stop)
        sudo systemctl stop "$SERVICE_NAME"
        echo ">>> Stopped."
        ;;
    --restart)
        sudo systemctl restart "$SERVICE_NAME"
        echo ">>> Restarted."
        ;;
    --status)
        systemctl status "$SERVICE_NAME" --no-pager
        ;;
    --top-speed|--speed)
        set_speed "$2"
        ;;
    --slowness)
        set_slowness "$2"
        ;;
    --default|--defaults)
        reset_defaults
        ;;
    --uninstall)
        uninstall_service "false"
        ;;
    --purge)
        uninstall_service "true"
        ;;
    --help|-h)
        show_help
        ;;
    *)
        echo "Unknown option: $1"
        show_help
        exit 1
        ;;
esac
