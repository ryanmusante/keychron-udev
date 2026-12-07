# keychron-udev

**1.7.0 · 2026-12-06** · Linux device permissions for Keychron and Lemokey Launcher.

This Fish script installs `/etc/udev/rules.d/70-keychron.rules`. It grants the active local seat user read-write access to matching USB HID interfaces used by WebHID and to three USB bootloader IDs used by WebUSB. It also checks the installed rule and the device permissions your account actually has.

## Quick start

From the extracted directory, open a terminal in the desktop session that runs your browser. Connect the keyboard with a USB **data** cable and select **Cable** mode if the board has a mode switch. A 2.4 GHz receiver can appear in the inventory even when the keyboard requires a cable for Launcher. Check the model’s connection requirements. [Keychron connection guide](https://www.keychron.com/blogs/news/how-to-remap-a-key-on-launcher)

```fish
fish --no-config keychron-udev.fish --check
```

On a first install, exit code **4** means the rule is missing. If upgrading from 1.6.3, the revised match expressions also produce code 4. Review the rule or diff, then install from the same account.

```fish
# DANGER — installs a system-wide udev rule and reapplies it to matching devices.
fish --no-config keychron-udev.fish --install
```

```fish
fish --no-config keychron-udev.fish --check
fish --no-config keychron-udev.fish --verify
```

Open the Launcher for your brand in a current desktop Chrome, Edge or Opera browser. Click **Connect** and select the expected device. Opening its settings is enough to test the browser connection. For a firmware update, follow the vendor’s instructions for the exact model and keep the board connected throughout the update. [Keychron Launcher](https://launcher.keychron.com/) · [Lemokey Launcher](https://launcher.lemokey.com/) · [Lemokey’s firmware guide](https://www.lemokey.com/pages/how-to-factory-reset-or-use-the-launcher-web-app-to-flash-firmware-for-your-lemokey-keyboard)

## Commands and requirements

| Command | What it checks or changes | Privilege |
| --- | --- | --- |
| `-c`, `--check` (default) | Lists detected devices and compares file contents, ownership and mode with the expected rule | User |
| `-v`, `--verify` | Tests read and write access for the invoking account on detected hidraw and DFU nodes | User |
| `-i`, `--install` | Validates the candidate, backs up a rule being replaced, installs, reloads and checks present devices | User with sudo |
| `-u`, `--uninstall` | Backs up and removes the local rule, then reloads udev | User with sudo |
| `-h`, `--help` · `-V`, `--version` | Prints usage or version to standard output | Any user |

Help and version work without hardware or udev. Read-only checks require USB sysfs and no sudo. The target is an Arch or CachyOS desktop with Fish 3.6 or newer, GNU coreutils, Linux USB sysfs, systemd-udevd and systemd-logind with seat ACL support. Install and uninstall use `flock` from util-linux and `sudo`. Install also requires `jq` and systemd-udev **258 or later** for the extra rules directory used by `udevadm test`. GNU diffutils enables unified diffs. `lsusb` (usbutils) and `getfacl` (acl) are optional diagnostics. [udevadm manual](https://www.freedesktop.org/software/systemd/man/258/udevadm.html)

```fish
fish --version
udevadm --version
type -p flock jq sudo
```

Run the script as your desktop user. The writer modes request elevation for specific operations. Diagnostics use standard error. A terminal enables color unless `NO_COLOR` is nonempty or `TERM=dumb`.

## Devices covered

| Device in its current mode | Identification | Node checked |
| --- | --- | --- |
| Keychron USB HID, including a matching receiver | HID bus `0003`, vendor `3434` | Each matching `/dev/hidrawN` |
| Lemokey USB HID, including a matching receiver | HID bus `0003`, vendor `362d` | Each matching `/dev/hidrawN` |
| STM32 DFU | USB device `0483:df11` | `/dev/bus/usb/BBB/DDD` |
| WB32 DFU | USB device `342d:dfa0` | `/dev/bus/usb/BBB/DDD` |
| AT32 DFU | USB device `2e3c:df11` | `/dev/bus/usb/BBB/DDD` |

The hidraw rules use the HID parent’s USB bus and vendor. Discovery skips USB class-09 hubs when looking for boards and associates each board with hidraw nodes on its own USB interfaces. Bluetooth uses a different HID bus. All matching HID interfaces receive the tag, including interfaces beyond Launcher’s configuration channel. The DFU rules match a USB **device** by its own vendor and product attributes. Boards from other manufacturers can use the same bootloader IDs. An entry identifies the enumerated bootloader family, so confirm the physical board before a firmware update. Other bootloaders, including Atmel DFU, fall outside this ruleset. [QMK bootloader rules](https://github.com/qmk/qmk_udev/blob/main/50-qmk.rules) · [QMK bootloader guide](https://docs.qmk.fm/flashing) · [Linux hidraw documentation](https://www.kernel.org/doc/html/latest/hid/hidraw.html)

The prefix `70-` makes the tags available before the standard `73-seat-late.rules` queues the `uaccess` builtin. The seat policy assigns the active user an ACL on each tagged node. Group membership, another rule or a sandbox can independently affect what an application can open. [udev rule ordering and directory precedence](https://www.freedesktop.org/software/systemd/man/latest/udev.html) · [Seat access semantics](https://www.freedesktop.org/software/systemd/man/latest/sd-login.html)

## Installation and backups

1. The installer takes an advisory lock on the rules directory to serialize this script’s install and uninstall operations across users. It inventories the current targets. It stages the generated rule and runs `udevadm verify` as the invoking user. This check also runs when no device is connected. With no live target, the installer warns if the standard seat rule is missing, masked or empty.
2. For a connected target it simulates an add event with the staged rule and the system’s other rules. It checks the process exit status and reads the JSON tag list (`currentTags` when available, otherwise `tags`). It requires `uaccess` and a queued `uaccess` **builtin**. A failed simulation stops installation before replacement.
3. The script clears the fixed `70-keychron.rules.tmp` left by an older release. A current, root-owned regular file at mode `0644` keeps its contents. For a replacement or removal the script saves the old contents first. A backup failure stops the change. It refuses to follow an installed-rule symlink, including a dangling link or a deliberate `/dev/null` mask, and refuses other non-regular targets.
4. For a changed rule the script stages a root-owned file in the destination filesystem and renames it into place. It reloads udev, requests add events by device path and exact kernel name to exclude descendant interfaces, and checks access as the invoking user.
5. An install with no matching hardware can complete after static validation. Connect the device and run `--verify` for the live result. A USB device with either configured vendor ID and no matching hidraw node makes live verification incomplete, as does a DFU device without a usable USB address. This also applies when another device passes. If a device seen at the start disappears, reconnect it and repeat the check.

| File or location | Purpose |
| --- | --- |
| `/etc/udev/rules.d/70-keychron.rules` | Active local rule, owned by root at mode `0644` |
| `$XDG_STATE_HOME/keychron-udev/` | User-owned backups of readable regular files, mode `0600`. Named `YYYYMMDDTHHMMSS-70-keychron.rules.<random>.bak` |
| `/etc/udev/rules.d/` | Root-only backup of an unreadable rule, mode `0600`, named `.70-keychron.rules.<random>.bak` |
| `$TMPDIR/keychron-udev.<random>/` | Candidate used by the simulator. Unset, empty or relative `TMPDIR` selects `/tmp`. |
| `/etc/udev/rules.d/70-keychron.rules.<random>.tmp` | Same-filesystem staging for atomic rename |

The script prints the backup path. An unset, empty or relative `XDG_STATE_HOME` selects `~/.local/state`. The `keychron-udev` backup directory must be a real directory owned by the invoking user at mode `0700`. The installer creates it when needed. Backups preserve file contents. When restoring custom policy, review the saved copy and set its intended owner and mode. The system rules directory and its parent directories must be root-owned and lack group or other write permission. The writer refuses a symlink in this directory path. A power loss or SIGKILL during publication can leave an inert random-name staging file. Files ending in `.bak` or `.tmp` are ignored by udev. [udev rules files](https://www.freedesktop.org/software/systemd/man/latest/udev.html)

## Exit status

| Code | Meaning |
| --- | --- |
| 0 | Requested operation completed. An offline install reports that device access still needs verification. |
| 1 | Operational failure such as lock contention, validation failure, backup, write, removal or reload error. Check the diagnostic for the stage reached. |
| 2 | Invalid invocation, or an operational mode launched as root. |
| 3 | A required dependency, system prerequisite or sudo authentication failed. |
| 4 | `--check` found a missing rule or drift in file contents, type, mode or ownership. |
| 5 | Live access could not be verified. Explicit `--verify` also returns 5 when there is no matching node. |
| 129 / 130 / 143 | SIGHUP / SIGINT / SIGTERM delivered to the script. |

`--check` can pass without any keyboard attached. A successful `--verify` means the current account has read and write permission on the nodes present at that time. A keyboard in normal mode and the same board in DFU mode enumerate separately. A pass in one mode establishes access only for that mode.

## Troubleshooting

| Observation | What to check |
| --- | --- |
| Rule matches, but no hidraw or DFU node appears | Use a data cable and Cable mode. Inspect `lsusb` and compare IDs with the table. If USB sees the board but Linux exposes no hidraw node, check the HID binding. |
| The rule has drifted | Inspect `--check`. A symlink can represent a deliberate local mask. Review it before deciding whether to replace the administrator’s policy. |
| Rule validation or the live simulation fails | Read the named failing stage. Check the udev version, rule order and local overrides of `73-seat-late.rules`. |
| Install reports a reload error | The file may already be installed. Correct the daemon issue and repeat the same command. |
| Access fails with a device connected | Reconnect the device, verify from the active desktop account, then inspect the node’s ACL and the session’s seat. An SSH shell uses its account’s permissions. A local login session must be active for this ACL. |
| The browser cannot open a device that passes `--verify` | Check the browser’s site permission and chooser. Try the vendor-supported native browser. Snap and Flatpak device policies can further restrict access. Chrome records device events at `chrome://device-log`. |
| Firmware mode stops at 0% | Before starting another update, identify the device currently present with `lsusb`, `--check` and `--verify`. Compare its bootloader ID with the table and the model-specific vendor guide. |
| Another install or uninstall is running | Let it finish, then retry. The kernel releases the directory lock when the holder exits. |

Read-only diagnostics follow. In the last command, substitute the **actual** node printed by `--check` for `/dev/hidraw0`.

```fish
lsusb
loginctl show-session self --property=Active --property=Remote --property=Seat
getfacl --absolute-names /dev/hidraw0
```

To inspect rule evaluation on an installed system, use the same observed device path. Look for `uaccess` in the reported tag list and an entry with type `builtin` and command `uaccess`. The debug log goes to standard error. The JSON describes what the simulated add event would schedule.

```fish
udevadm test --json=short /dev/hidraw0 | jq '{tags: (.currentTags // .tags // []), queuedCommands}'
```

## Uninstall and verify

```fish
# DANGER — backs up and removes the local rule, then reloads udev.
fish --no-config keychron-udev.fish --uninstall
```

Close Launcher and reconnect the board after removal so udev processes a fresh device. Other active rules can still grant access. If a reload failed after removal, repeat `--uninstall` to retry. A subsequent `--check` should report the local rule missing and return **4**.

```fish
fish --no-config keychron-udev.fish --check
echo $status
```
