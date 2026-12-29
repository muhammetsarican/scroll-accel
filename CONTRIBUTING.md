# Contributing

Bug reports, test results and pull requests are welcome. Reports from Windows, and from Linux distributions other than Arch, are especially useful, because those are the least tested.

## Reporting a problem

Open an issue and fill in the form. For a security problem, follow [SECURITY.md](SECURITY.md) instead.

## Where things are

| Path | What it is |
|---|---|
| `scripts/scroll-accel-for-linux.sh` | Linux installer and command. The Python service is inside it |
| `scripts/windows/ScrollAccel.cs` | Windows program |
| `scripts/windows/scroll-accel.ps1` | Windows installer and command |

## Making a change

- **Acceleration rules:** they exist in two places: the Python service and `ScrollAccel.cs`. Keep them the same. The default settings are also in both installers and in the README.
- **Linux:** run `./scripts/scroll-accel-for-linux.sh --install` to try your change.
- **Windows:** keep `ScrollAccel.cs` compatible with C# 5 and `scroll-accel.ps1` in plain ASCII, so the tools included with Windows can read them.

Before opening a pull request, scroll slowly, scroll fast, and reverse at full speed. Reversing must go back to 1x at once. The [test page](https://scroll-accel.freehour.dev) shows all three.

## Releasing

Versions are `MAJOR.MINOR.PATCH`. A fix raises the last number, a new option the middle one, and a change that breaks existing settings or commands the first.

1. Set the new version in both `scripts/scroll-accel-for-linux.sh` and `scripts/windows/scroll-accel.ps1`.
2. Add a section for it at the top of `CHANGELOG.md`.
3. Commit, then push a tag: `git tag v0.1.0 && git push origin v0.1.0`.

GitHub then checks that the versions match and publishes the release. Keep the two file names in the release the same, because installed copies download them by name.

Contributions are released under the [MIT license](LICENSE).
