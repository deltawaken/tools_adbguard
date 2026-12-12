# adbguard

A drop-in guard in front of `adb` for machines where several agents, scripts and people drive many
phones through ONE adb server.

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

`tests/gradle.sh` runs a real Gradle (`GRADLE_BIN`, else `gradle` on the PATH, else the newest wrapper distribution in `~/.gradle`) on a throwaway project whose fake tasks are named `installDebug`, `connectedDebugAndroidTest`, ... No Android SDK is needed. On a shared machine, hold one lock for the whole script (`flock /path/to/gradle.lock tests/gradle.sh`), not one per Gradle run.

## Gradle

`./gradlew installDebug` (and `install<Variant>`, `uninstall*`, `connected<Variant>AndroidTest`, `deviceAndroidTest`, `connectedCheck`) does not call the adb CLI: the Android Gradle Plugin talks to the adb server through ddmlib, so `bin/adb` never sees it, and with several devices plugged it installs on ALL of them. `gradle/adbguard.init.gradle` closes that gap. It runs when the task graph is ready, before any task executes, and refuses the build if the graph contains a task named `install*`, `uninstall*`, `connected*AndroidTest*` or `deviceAndroidTest*` (Gradle's own `Sync`/`Copy` tasks such as `installDist` are ignored) unless:

- `ANDROID_SERIAL` is set to exactly one serial (no comma, no space), and
- that serial is not in `PROTECTED` (same config file as `bin/adb`: `$ADBGUARD_CONF`, else `${XDG_CONFIG_HOME:-~/.config}/adbguard/adbguard.conf`; the file is parsed, never executed, only `KEY=value` lines), or `ADBGUARD_ALLOW_PROTECTED=1` is set.

Why `ANDROID_SERIAL` is a sound target: AGP's `InstallVariantTask`, `UninstallTask` and `DeviceProviderInstrumentTestTask` read the `ANDROID_SERIAL` environment variable, and `ConnectedDeviceProvider` splits it on `,` and only keeps the matching devices (checked in the bytecode of `com.android.tools.build:gradle:9.0.1`, strings `ANDROID_SERIAL`, `Connected device with serial ... not found!`). With one serial, the task targets that device only. Other tasks (`assembleDebug`, `lint`, ...) are untouched.

A refusal fails the build with the same Rule / Why / Do instead / Override message as `bin/adb` and appends a line to the same `refusals.log`. Overrides: `ADBGUARD_ALLOW_PROTECTED=1` for a protected serial; a missing or unreadable config is refused (fail closed). The package-suffix allow-list of `bin/adb` cannot be applied to a Gradle install, so for a protected device prefer `adb -s <serial> install -r <apk>`.

Usage:

```bash
ANDROID_SERIAL=<serial> ./gradlew installDebug      # one device only
```

Install for every Android project of the machine (no project change):

```bash
mkdir -p ~/.gradle/init.d
ln -sfn "$PWD/gradle/adbguard.init.gradle" ~/.gradle/init.d/adbguard.init.gradle
```

Uninstall: `rm ~/.gradle/init.d/adbguard.init.gradle`. One-off: `./gradlew --init-script gradle/adbguard.init.gradle <task>`. Limits: a convenience guard, not a sandbox. It does not apply on a machine without the symlink, to a build that disables init scripts, or to a project that renames its install tasks. With Gradle's configuration cache a cache hit does not re-run init scripts, but the environment variables read here are cache inputs, so a changed `ANDROID_SERIAL` or `ADBGUARD_*` invalidates the entry.

## Releases

A GitHub Actions workflow (`release.yml`) runs on the 1st of each month (06:00 UTC) and on demand: `gh workflow run release.yml`. It runs shellcheck (warning level and above) and the tests; if there are commits since the last tag it creates a tag, a GitHub Release (notes = commit subjects since the previous tag) and a tar.gz asset with its sha256. With nothing new it exits green with "no changes since <tag>" and publishes nothing. Tags are date-based, `vYYYY.MM.N` (N counts releases in the month): a shell tool has no API to version, so the date is the honest signal. `test.yml` runs shellcheck and the tests on every push and pull request.

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.
