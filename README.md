# scroll-accel

Mouse wheel acceleration for Linux and Windows. It starts slow, ramps up fast, and resets instantly when you reverse.

**Try it in your browser: [scroll-accel.freehour.dev](https://scroll-accel.freehour.dev)**

- Slow scrolling stays at 1x, so precise scrolling still works.
- Continuous fast scrolling builds up to 20x by default.
- Speed is kept while you briefly lift your finger between flicks, then fades out.
- Newly connected mice are picked up automatically.

## Linux

### Requirements

- systemd
- `sudo` access
- `python-evdev`: installed automatically on Arch-based systems. On others, install it first (`python3-evdev` on Debian, Ubuntu and Fedora)

Used on EndeavourOS with KDE Plasma on Wayland. It works at the input device level, so other distributions, desktops and X11 should work too, but they are untested.

### Install

```bash
curl -fsSL https://github.com/muhammetsarican/scroll-accel/releases/latest/download/scroll-accel-for-linux.sh | bash
```

To read the script first, clone the repo and run:

```bash
./scripts/scroll-accel-for-linux.sh --install
```

This starts the service, enables it at boot, and adds the `scroll-accel` command.

## Windows

Made for Windows 10 and 11. It needs no admin rights or driver. This version is new: its logic and mouse hook were tested under Wine, but not yet on a real Windows PC.

[Download the latest release](https://github.com/muhammetsarican/scroll-accel/releases/latest/download/scroll-accel-windows.zip) and extract it. Then, in PowerShell, from the extracted folder:

```powershell
powershell -ExecutionPolicy Bypass -File scroll-accel.ps1 --install
```

This builds a small program from `ScrollAccel.cs` with the C# compiler included in Windows, starts it, and runs it at every login. Open a new terminal to use the `scroll-accel` command.

## Update, or choose a version

```bash
scroll-accel --update          # latest release
scroll-accel --install 0.1.0   # a specific release
```

Your settings are kept. All versions are on the [releases page](https://github.com/muhammetsarican/scroll-accel/releases), and [CHANGELOG.md](CHANGELOG.md) lists what changed.

## Usage

The options are the same on both systems.

| Command | What it does |
|---|---|
| `scroll-accel --top-speed 50` | Set the maximum multiplier (2-300) |
| `scroll-accel --slowness 4` | Set how slowly speed builds up (1-10, higher is slower) |
| `scroll-accel --default` | Restore all default settings |
| `scroll-accel --start` / `--stop` / `--restart` | Control the service |
| `scroll-accel --status` | Show the service status |
| `scroll-accel --version` | Show the installed version |
| `scroll-accel --uninstall` | Remove the service, keep settings and dependencies |
| `scroll-accel --purge` | Remove everything, including settings, and on Linux `python-evdev` if this script installed it |
| `scroll-accel --help` | Show help |

Running it with no option is the same as `--install`.

## Configuration

Settings are in `/etc/scroll-accel.conf` on Linux and `%LOCALAPPDATA%\scroll-accel\scroll-accel.conf` on Windows. After editing the file, run `scroll-accel --restart`.

| Setting | Default | Meaning |
|---|---|---|
| `CURVE` | `1, 1, 1, 1, 1.25, ... 10, 15, 20` | Multipliers to step through, lowest to highest |
| `MAX_MULT` | `20` | Top speed. Cuts the curve short, or extends it if higher |
| `SLOWNESS` | `3.5` | Fast wheel ticks needed to move one step along the curve |
| `BUILD_GAP` | `0.15` | Ticks closer together than this (seconds) build up speed |
| `HOLD_GAP` | `0.6` | Pauses up to this long keep the current speed |
| `RESET_TIMEOUT` | `1.5` | After this long without scrolling, speed is back to 1x |

With the defaults, continuous fast scrolling reaches:

| Speed | 2x | 3x | 5x | 10x | 20x |
|---|---|---|---|---|---|
| Wheel ticks | 26 | 36 | 50 | 57 | 64 |

## Test page

Open [scroll-accel.freehour.dev](https://scroll-accel.freehour.dev) and scroll on the test area.

Each bar is one wheel tick, and its height is the acceleration. Blue is scrolling down, orange is scrolling up. The table shows whether speed reset each time you reversed.

## How it works

On Linux, a small Python service reads wheel events from every mouse through `evdev` and sends extra wheel ticks through a virtual `uinput` device. Your real mouse is never blocked, so normal scrolling still works if the service stops. The kernel is asked to send only wheel events, so moving the mouse does not wake the service.

On Windows, a small background program watches the wheel through a low-level mouse hook and sends the extra ticks with `SendInput`.

## Known limits

- Ctrl+scroll zoom and scrolling in games are accelerated too.
- Horizontal scrolling is not accelerated.
- Very high top speeds can be hard to control, and some apps may lag.
- Linux: the service runs as root, because it needs access to input devices.
- Windows: there is no acceleration in windows running as administrator.
- Windows: high-resolution wheels that send less than one full tick at a time are not accelerated.
- Windows: antivirus or Smart App Control may block the program, because it is unsigned and watches mouse input.
- Windows: some game anti-cheat systems may object to simulated input. Use `--stop` before playing.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). For security problems, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
