#!/usr/bin/env -S fish --no-config
# keychron-udev.fish 1.7.0 (2026-12-06)
set -g VERSION 1.7.0
set -g RULE 70-keychron.rules
set -g KC_VIDS 3434 362d
set -g DFU_IDS 0483:df11 342d:dfa0 2e3c:df11
set -g SYSFS /sys
set -g DEVFS /dev
set -g RULES_DIR /etc/udev/rules.d
set -g RULE_PATH $RULES_DIR/$RULE
set -g RULE_META '-rw-r--r-- uid 0'
set -l state "$XDG_STATE_HOME"
string match -q -- '/*' "$state"; or set state $HOME/.local/state
set -g STATE_DIR $state/keychron-udev

# Clear inherited variables before registering cleanup.
set -g _TMP
set -g _STAGE
set -g _SIG 0

function _checkpoint
    test $_SIG -eq 0; or exit (math 128 + $_SIG)
end

function _msg --argument-names level message
    _checkpoint
    set -l color ''
    set -l reset ''
    if test -t 2; and test -z "$NO_COLOR"; and test "$TERM" != dumb
        set -l colors OK green WARN yellow FAIL red INFO blue
        set -l i (contains -i -- $level $colors)
        set color (set_color $colors[(math $i + 1)])
        set reset (set_color normal)
    end
    set -l clean (string replace -ra -- '[\x00-\x1f\x7f-\x9f\p{Cf}]' '?' "$message")
    printf '%s%-4s%s %s\n' "$color" $level "$reset" "$clean" >&2
end

function _die --argument-names code message
    _msg FAIL "$message"
    exit $code
end

function _cleanup --on-event fish_exit
    if test -n "$_STAGE"
        command sudo -n rm -f -- $_STAGE; or printf 'WARN  system staging file may remain: %s\n' $_STAGE >&2
    end
    test -z "$_TMP"; or command rm -rf -- "$_TMP"
end

function _signal --on-signal INT --on-signal TERM --on-signal HUP
    set -g _SIG 1
    test "$argv[1]" = SIGINT; and set -g _SIG 2
    test "$argv[1]" = SIGTERM; and set -g _SIG 15
end

function _usage
    printf '%s\n' \
        "keychron-udev.fish $VERSION" \
        'Linux device access for Keychron and Lemokey Launcher' \
        'Usage: keychron-udev.fish [-c|-i|-v|-u|-h|-V]' \
        '  -c --check      list devices and compare the installed rule (default)' \
        '  -i --install    validate, back up, install, reload and verify live nodes' \
        '  -v --verify     check read-write access as the current user' \
        '  -u --uninstall  back up and remove the rule, then reload udev' \
        '  -h --help       print this help' \
        '  -V --version    print the version' \
        'Exit: 0 success, 1 operation failed, 2 usage/root, 3 preflight,' \
        '      4 rule drift, 5 live verification failed, 128+N signal'
end

# Each device record occupies one line. Escape delimiters and control characters
# before records are serialized, including newlines inside USB product strings.
function _attr --argument-names file
    test -r $file; or return
    set -l value (command cat -- $file 2>/dev/null | string collect)
    string trim -- (string replace -ra -- '[|\x00-\x1f\x7f-\x9f\p{Cf}]' '?' "$value")
end

function _usb_scan
    for file in $SYSFS/bus/usb/devices/*/idVendor
        set -l dir (path dirname -- $file)
        set -l vid (_attr $file)
        set -l pid (_attr $dir/idProduct)
        string match -qr -- '^[[:xdigit:]]{4}$' "$pid"; or continue
        set -l kind usb
        if contains -- "$vid:$pid" $DFU_IDS
            set kind dfu
        else if not contains -- "$vid" $KC_VIDS
            continue
        else if test "$(_attr $dir/bDeviceClass)" = 09
            continue
        end
        set -l sys (path resolve -- $dir)
        set -l product (_attr $dir/product)
        set -l maker (_attr $dir/manufacturer)
        set -l bus (_attr $dir/busnum)
        set -l num (_attr $dir/devnum)
        printf '%s|%s:%s|%s|%s|%s|%s|%s\n' $kind "$vid" "$pid" "$product" "$maker" "$bus" "$num" "$sys"
    end
end

# Node records are devnode|event syspath|label. The physical hidraw syspath
# includes the HID instance ID, which can change across unplug/replug.
function _hidraw_nodes
    for dir in $SYSFS/class/hidraw/hidraw*
        set -l node (path basename -- $dir)
        string match -qr -- '^hidraw[0-9]+$' $node; or continue
        set -l parent (path resolve -- $dir/device)
        set -l id (string match -rg -- '^0003:([[:xdigit:]]{4}):([[:xdigit:]]{4})\.[[:xdigit:]]{4,}$' (path basename -- $parent))
        test (count $id) -eq 2; and contains -- (string lower -- $id[1]) $KC_VIDS; or continue
        set -l sys (path resolve -- $dir)
        set -l name (command cat -- $dir/device/uevent 2>/dev/null | string match -rg -- '^HID_NAME=(.*)$')
        set name (string replace -ra -- '[|\x00-\x1f\x7f-\x9f\p{Cf}]' '?' "$name[1]")
        test -n "$name"; or set name unnamed
        printf '%s/%s|%s|HID %s:%s %s\n' $DEVFS $node "$sys" $id[1] $id[2] "$name"
    end
end

function _snapshot
    set -g _USB (_usb_scan)
    set -g _NODES (_hidraw_nodes)
    set -g _INCOMPLETE
    for row in $_USB
        set -l f (string split -- '|' $row)
        if test $f[1] = dfu
            if not string match -qr -- '^[0-9]{1,3}$' "$f[5]"; or not string match -qr -- '^[0-9]{1,3}$' "$f[6]"
                set -ga _INCOMPLETE "DFU $f[2] at $f[7] has no USB device address"
                continue
            end
            set -l bus (string pad -c 0 -w 3 -- $f[5])
            set -l num (string pad -c 0 -w 3 -- $f[6])
            set -ga _NODES "$DEVFS/bus/usb/$bus/$num|$f[7]|DFU $f[2]"
        else
            # A board can appear in USB inventory before its hidraw nodes exist.
            set -l found 0
            set -l interface "$f[7]/"(path basename -- $f[7])
            for node in $_NODES
                set -l n (string split -- '|' $node)
                if string match -q -- "$interface:*/*" $n[2]; and string match -q -- 'HID *' $n[3]
                    set found 1
                    break
                end
            end
            test $found -eq 1; or set -ga _INCOMPLETE "USB $f[2] at $f[7] has no matching hidraw node"
        end
    end
end

function _inventory
    for row in $_USB
        set -l f (string split -- '|' $row)
        set -l name $f[3]
        test -n "$name"; or set name unnamed
        test -z "$f[4]"; or set name "$name ($f[4])"
        _msg INFO "$f[1] $f[2] $name bus $f[5] dev $f[6]"
    end
    for row in $_NODES
        set -l f (string split -- '|' $row)
        _msg INFO "$f[1] ($f[3])"
    end
    for problem in $_INCOMPLETE
        _msg WARN "$problem"
    end
    if test (count $_USB $_NODES) -eq 0
        _msg WARN 'no supported USB HID or DFU device detected'
    end
end

function _rule_text
    printf '%s\n' \
        "# $RULE: generated by keychron-udev.fish" \
        '# Set uaccess before 73-seat-late.rules applies the active seat ACL.' \
        '# USB HID parents on the Keychron and Lemokey vendor IDs.'
    for vid in $KC_VIDS
        printf 'SUBSYSTEM=="hidraw", SUBSYSTEMS=="hid", KERNELS=="0003:%s:*", TAG+="uaccess"\n' (string upper -- $vid)
    end
    printf '%s\n' '# DFU bootloaders: match the USB device that owns the usbfs node.'
    for id in $DFU_IDS
        set -l p (string split -- ':' $id)
        printf 'SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="%s", ATTR{idProduct}=="%s", TAG+="uaccess"\n' $p[1] $p[2]
    end
end

function _meta
    command stat -c '%A uid %u' -- $RULE_PATH 2>/dev/null
end

function _matches
    test "$(_meta)" = "$RULE_META"; or return 1
    # Read both digests from stdin so filename escaping cannot affect the match.
    set -l installed (command sha256sum < $RULE_PATH)
    or return 1
    set -l expected (_rule_text | command sha256sum)
    and test -n "$installed"; and test "$installed" = "$expected"
end

function _diff --argument-names old
    command -q diff; or return 0
    _rule_text | command diff -u --label installed --label expected -- $old - | string replace -ra -- '[\x00-\x1f\x7f-\x9f\p{Cf}]' '?' >&2
end

function _check
    _snapshot
    _inventory
    if test -L $RULE_PATH; or not test -f $RULE_PATH
        _msg WARN "$RULE_PATH is missing or is not a regular file. Expected rule follows."
        _rule_text >&2
        return 4
    end
    if not _matches
        _msg WARN "$RULE_PATH differs in content, readability, owner or mode ($(_meta))"
        test -r $RULE_PATH; and _diff $RULE_PATH
        return 4
    end
    _msg OK "$RULE_PATH matches the expected content and metadata"
end

function _preflight --argument-names mode
    test (command id -u) -ne 0; or _die 2 'run as the desktop user who will use Launcher'
    if test $mode != uninstall
        test -d $SYSFS/bus/usb/devices; or _die 3 "USB sysfs unavailable under $SYSFS"
    end
    contains -- $mode install uninstall; or return 0
    for tool in sudo udevadm flock
        command -q $tool; or _die 3 "$tool not found"
    end
    test -d $RULES_DIR; or _die 3 "missing $RULES_DIR"
    set -l dir $RULES_DIR
    while test "$dir" != /
        set -l meta (command stat -c '%u:%a' -- $dir)
        string match -qr -- '^0:[0-7]*[0145][0145]$' "$meta"
        or _die 3 "system rules require a root-owned directory path without group/other writes: $dir"
        set dir (path dirname -- $dir)
    end
    test $mode = install; or return 0
    command -q jq; or _die 3 'jq is required to check the udev event result'
    set -l udev_version (command udevadm --version | string match -r -- '^[0-9]+')
    test -n "$udev_version"; and test $udev_version -ge 258; or _die 3 "installation requires systemd-udev 258 or later (found: $udev_version)"
end

function _safe_target
    if test -L $RULE_PATH; or begin; test -e $RULE_PATH; and not test -f $RULE_PATH; end
        _die 1 "inspect $RULE_PATH manually; refusing to change a symlink or special file"
    end
end

function _clear_legacy_stage
    _checkpoint
    if test -e $RULE_PATH.tmp; or test -L $RULE_PATH.tmp
        command sudo rm -f -- $RULE_PATH.tmp; or _die 1 "cannot clear legacy staging file $RULE_PATH.tmp"
    end
end

function _backup
    set -l dest
    if test -r $RULE_PATH
        command mkdir -p -m 0700 -- $STATE_DIR; or _die 1 "cannot create $STATE_DIR"
        set -l owner (command stat -c '%u:%a' -- $STATE_DIR)
        test -d $STATE_DIR; and not test -L $STATE_DIR; and test "$owner" = (command id -u):700
        or _die 1 "backup directory must be owned by you and mode 0700: $STATE_DIR"
        set dest "$(command mktemp -- $STATE_DIR/(command date +%Y%m%dT%H%M%S)-$RULE.XXXXXXXX.bak)"
        or _die 1 "cannot allocate a backup in $STATE_DIR"
        if not command cat -- $RULE_PATH >$dest
            command rm -f -- $dest
            _die 1 'cannot read or save the existing rule'
        end
    else
        set dest (command sudo mktemp -- $RULES_DIR/.$RULE.XXXXXXXX.bak)
        or _die 1 'cannot allocate a root-only backup'
        if not command sudo install -T -m 0600 -o 0 -g 0 -- $RULE_PATH $dest
            command sudo rm -f -- $dest
            _die 1 "could not save the root-only backup $dest"
        end
    end
    _msg INFO "backed up $RULE_PATH to $dest"
    if test "$argv[1]" = diff; and test -r $dest
        _diff $dest
    end
    return 0
end

function _write_rule
    if _matches
        _msg OK "$RULE_PATH already current"
        return 0
    end
    test -f $RULE_PATH; and _backup diff
    _checkpoint
    set -g _STAGE (command sudo mktemp -- $RULE_PATH.XXXXXXXX.tmp)
    or _die 1 "cannot create a staging file in $RULES_DIR"
    # Elevate only the write. Root never opens the user's candidate or state directory.
    _rule_text | command sudo tee -- $_STAGE >/dev/null
    set -l wrote $pipestatus
    test "$wrote" = '0 0'; or _die 1 "cannot stage $RULE_PATH"
    command sudo chmod 0644 -- $_STAGE; or _die 1 'cannot set rule permissions'
    _checkpoint
    command sudo mv -T -- $_STAGE $RULE_PATH; or _die 1 "cannot publish $RULE_PATH"
    set -g _STAGE
    _msg OK "installed $RULE_PATH"
end

function _dry_run --argument-names row
    set -l f (string split -- '|' $row)
    # Capture the producer's exit status separately from jq. The log can contain
    # device-controlled strings. Keep raw output out of the terminal.
    command udevadm test --action=add --json=short --extra-rules-dir=$_TMP $f[2] >$_TMP/test.json 2>$_TMP/test.log
    if test $status -ne 0
        set -l detail (command tail -n 2 -- $_TMP/test.log | string collect)
        test -z "$detail"; or _msg INFO "$detail"
        _die 1 "udevadm test failed for $f[1]; rule not written"
    end
    command jq -e -s 'length == 1 and (.[0] |
        (if has("currentTags") then .currentTags else .tags end |
            type == "array" and index("uaccess") != null) and
        (.queuedCommands | type == "array" and
            any(.[]; .type == "builtin" and .command == "uaccess")))' $_TMP/test.json >/dev/null 2>/dev/null
    or _die 1 "$f[1]: simulation did not show a current uaccess tag and queued uaccess builtin; check the seat rules"
    _msg OK "$f[1]: udev simulation queued the seat ACL"
end

function _verify_nodes
    set -l failed 0
    if test (count $_NODES) -eq 0
        _msg WARN 'no matched hidraw or DFU node available to verify'
        set failed 1
    end
    for problem in $_INCOMPLETE
        _msg FAIL "$problem"
        set failed 1
    end
    for row in $_NODES
        set -l f (string split -- '|' $row)
        if test -c $f[1]; and test -r $f[1]; and test -w $f[1]
            _msg OK "$f[1] readable and writable ($f[3])"
        else
            _msg FAIL "$f[1] missing or lacks read-write access ($f[3])"
            set failed 1
        end
    end
    test $failed -eq 0; or return 5
    return 0
end

function _verify
    _snapshot
    _verify_nodes
end

function _check_offline_seat_rule
    for base in $RULES_DIR /run/udev/rules.d /usr/local/lib/udev/rules.d /usr/lib/udev/rules.d
        set -l seat $base/73-seat-late.rules
        if test -e $seat; or test -L $seat
            test -f $seat; and test -s $seat; or _msg WARN "$seat is empty, masked or unavailable; check local seat policy"
            return
        end
    end
    _msg WARN 'standard 73-seat-late.rules was not found; check local seat policy before using Launcher'
end

function _install
    _snapshot
    _inventory
    set -l initial $_NODES
    set -l initial_usb $_USB
    set -l tmpbase /tmp
    string match -q -- '/*' "$TMPDIR"; and set tmpbase "$TMPDIR"
    set -g _TMP "$(command mktemp -d -- $tmpbase/keychron-udev.XXXXXXXX)"; or _die 1 'cannot create candidate directory'
    _rule_text >$_TMP/$RULE; or _die 1 'cannot write candidate rule'
    command udevadm verify --no-summary $_TMP/$RULE >&2; or _die 1 'candidate rule failed validation'
    test (count $initial) -gt 0; or _check_offline_seat_rule
    for row in $initial
        _dry_run "$row"
    end
    command sudo -v; or _die 3 'sudo authentication failed'
    _clear_legacy_stage
    _write_rule
    command sudo udevadm control --reload; or _die 1 'rule is on disk; reload failed. Retry --install.'
    _snapshot
    set -l paths
    set -l names
    set -l missing 0
    for row in $initial
        set -l f (string split -- '|' $row)
        if contains -- "$row" $_NODES
            set -a paths $f[2]
            set -a names --sysname-match=(path basename -- $f[2])
        else
            _msg FAIL "$f[1] changed or disappeared since simulation"
            set missing 1
        end
    end
    if test (count $paths) -gt 0
        # A positional syspath also selects descendants. Match exact sysnames too.
        command sudo udevadm trigger --action=add --settle $names $paths
        or _msg WARN 'could not re-add all devices; reconnect and run --verify'
    end
    _snapshot
    if test (count $initial_usb) -eq 0; and test (count $initial $_USB $_NODES) -eq 0
        _msg WARN 'installed offline; connect a supported device and run --verify'
        return 0
    end
    for row in $initial
        if not contains -- "$row" $_NODES
            set -l f (string split -- '|' $row)
            _msg FAIL "$f[1] no longer matches its original device"
            set missing 1
        end
    end
    for row in $initial_usb
        if not contains -- "$row" $_USB
            set -l f (string split -- '|' $row)
            _msg FAIL "USB $f[2] at $f[7] changed during installation"
            set missing 1
        end
    end
    _verify_nodes
    test $status -eq 0; and test $missing -eq 0; or _die 5 'live verification incomplete; reconnect the device and run --verify'
    _msg INFO 'open the Launcher for your board and select Connect'
end

function _uninstall
    command sudo -v; or _die 3 'sudo authentication failed'
    _clear_legacy_stage
    if test -f $RULE_PATH
        _backup
        _checkpoint
        command sudo rm -f -- $RULE_PATH; or _die 1 "cannot remove $RULE_PATH"
        _msg OK "removed $RULE_PATH"
    else
        _msg INFO "$RULE_PATH already absent"
    end
    command sudo udevadm control --reload; or _die 1 'rule is absent; reload failed. Retry --uninstall.'
    _msg INFO 'udev reloaded; reconnect the device to reassess its permissions'
end

function _change --argument-names mode
    # fd 0 is opened once by the caller. Its open file description stays locked
    # until this function returns, including while individual sudo commands run.
    command flock --exclusive --nonblock --conflict-exit-code 75 0
    set -l rc $status
    test $rc -ne 75; or _die 1 "another operation holds the lock on $RULES_DIR"
    test $rc -eq 0; or _die 1 "cannot lock $RULES_DIR"
    _safe_target
    _$mode </dev/null
end

argparse -n keychron-udev.fish -x help,version,check,install,verify,uninstall \
    h/help V/version c/check i/install v/verify u/uninstall -- $argv; or exit 2
test (count $argv) -eq 0; or _die 2 "unexpected argument: "$(string escape -- $argv[1])
if set -ql _flag_help
    _usage
    exit 0
end
if set -ql _flag_version
    echo "keychron-udev.fish $VERSION"
    exit 0
end
set -l mode check
set -ql _flag_install; and set mode install
set -ql _flag_verify; and set mode verify
set -ql _flag_uninstall; and set mode uninstall
_preflight $mode
if contains -- $mode install uninstall
    _change $mode <$RULES_DIR
else
    _$mode
end
set -l rc $status
_checkpoint
exit $rc
