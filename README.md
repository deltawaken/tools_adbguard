# adbguard

A drop-in guard in front of `adb` for machines where several agents, scripts and people drive many
phones (plus a personal phone and an emulator) through ONE adb server.

It prevents: a loop over `adb devices` hitting every phone, a wrong `-s`, a dangerous command on the
wrong device, and a global command (`kill-server`, `reconnect`) cutting everyone's in-flight work.

`bin/adb` parses the command line, then `exec`s the real adb (absolute path from the config, never
another adb). When a command is allowed, stdout, stderr and the exit code are those of the real adb.

## Install (you keep typing `adb`; the guard answers)

1. Copy `adbguard.conf.example` to a file and edit it. The guard reads `$ADBGUARD_CONF`, default `${XDG_CONFIG_HOME:-~/.config}/adbguard/adbguard.conf`. With no readable config it refuses everything.
2. Link it: `ln -s /path/to/tools_adbguard/bin/adb ~/.local/bin/adb`.
3. `~/.local/bin` must come BEFORE the SDK `platform-tools` in `PATH`, otherwise the real adb wins and the guard is bypassed silently.
4. Scripts must call plain `adb` (resolved by `PATH`), or `${ADB:-adb}`. Never hardcode the SDK path.
5. Check: `command -v adb` shows the link; `adb version` answers; `adb shell ls` (no `-s`) is refused with exit 64.
6. Uninstall: `rm ~/.local/bin/adb`.

## Config

| Key | Meaning |
|---|---|
| `REAL_ADB` | Absolute path of the real adb (required; must not resolve to the guard) |
| `PROTECTED` | Serials of protected devices (personal/QA phones) |
| `INSTALL_SUFFIX` | Package suffix allowed on protected devices (default `.debug`) |
| `NO_CUT` | Serials of USB-only devices that must not be rebooted or switched |
| `AAPT` | Optional aapt2 path (env `ADBGUARD_AAPT` overrides) |

## Rules

1. Always the real adb from `REAL_ADB`.
2. Device-less commands pass: `devices`, `version`, `start-server`, `help`, `connect <addr>`, `disconnect <addr>`, `pair`, `mdns`. Refused unless `ADBGUARD_ALLOW_GLOBAL=1`: `kill-server`, `reconnect` (any form), `disconnect` with no address.
3. Every other command needs an explicit target: `-s <serial>`, `ANDROID_SERIAL`, `-t <id>` or `-e`. `-d`, `--one-device` and bare commands are always refused, even with a single device attached, so a script that works today cannot hit the wrong device later. `-t N` is resolved to a serial with `adb devices -l`.
4. Protected device: without a flag only `install -r [-d]` / `install-multiple -r` of packages ending with `INSTALL_SUFFIX` (read with `aapt2 dump packagename`; fallback: file name without "release"), `shell dumpsys ...` (no write subcommand), `shell getprop`, `shell pm list|path`, `shell cmd package resolve-activity`, `logcat -d`, `get-state`, `get-serialno`. No `;`, `&`, redirections or `$(`; pipes only into `grep head tail wc sort cut uniq`. Everything else needs `ADBGUARD_ALLOW_PROTECTED=1`.
5. No-cut device: `reboot`, `tcpip`, `usb`, `root`, `unroot`, `remount`, `disable-verity`, `shell reboot|shutdown|poweroff`, `shell svc usb`, `shell setprop (persist.)sys.usb.*`, `shell settings put global adb_enabled` are refused unless `ADBGUARD_ALLOW_CUT=1`.
6. A refusal exits 64 and prints `Rule:`, `Why:`, `Do instead:` and `Override:` on stderr, and appends one line (timestamp, cwd, parent command line, rule, argv; tab-separated) to `${XDG_STATE_HOME:-~/.local/state}/adbguard/refusals.log`. Passes are not logged.
7. Global options are parsed before the command (`-s -t -H -P -L -a -e -d --one-device`); interactive `adb -s X shell` works.

## Tests

`tests/run.sh` uses a fake adb that records its argv. No real device is ever touched.

## Caveat: Gradle

`./gradlew installDebug` installs on EVERY connected device and calls the SDK adb directly, bypassing the guard. Use it to build only, then `adb -s <serial> install -r <apk>`.

## Releases

A GitHub Actions workflow (`release.yml`) runs on the 1st of each month (06:00 UTC) and on demand: `gh workflow run release.yml`. It runs shellcheck (warning level and above) and the tests; if there are commits since the last tag it creates a tag, a GitHub Release (notes = commit subjects since the previous tag) and a tar.gz asset with its sha256. With nothing new it exits green with "no changes since <tag>" and publishes nothing. Tags are date-based, `vYYYY.MM.N` (N counts releases in the month): a shell tool has no API to version, so the date is the honest signal. `test.yml` runs shellcheck and the tests on every push and pull request.

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.
