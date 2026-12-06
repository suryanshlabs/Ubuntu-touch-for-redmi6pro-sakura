# Redmi 6 Pro (`sakura`) — on-device verification checklist

Everything in this file is **PENDING**. It is the Level C half of
[docs/HARDWARE_AUDIT.md](HARDWARE_AUDIT.md): the tests that cannot be done from an artifact
and that decide whether a component is `WORKING` rather than `CONFIGURED`.

Nothing may be marked WORKING until the command in its row was actually run on a sakura and
the observed output is pasted next to it. Write results into
[docs/PORTING_LOG.md](PORTING_LOG.md) with the date, the zip sha256 and the section number.

Prerequisites: Ubuntu Touch booted, SSH or a terminal available
(`ssh phablet@<ip>`, default password `phablet`), and the zip verified:

```sh
sha256sum -c sakura-ut24.04-halium9-*.zip.sha256
```

## 0. Boot and log collection

First boot takes 5-10 minutes on a dark screen. If it never reaches the UI, the kernel log
is already on the data partition (`/data/pstore-logs/boot-N/`), readable from OrangeFox:

```sh
# from recovery, with /data mounted
ls -l /data/pstore-logs/ && cat /data/pstore-logs/latest
```

On a booted system:

```sh
cat /proc/version                     # expect 4.9.233-Kerminator
systemctl --failed                    # expect: no failed units
journalctl -b -p err --no-pager       # record everything here
dmesg | head -50
```

- [ ] system reached Lomiri (greeter or session)
- [ ] `systemctl --failed` empty, or every failure explained

## 1. Display, touch, brightness

```sh
cat /sys/class/graphics/fb0/modes           # panel mode, expect 1080x2280
cat /sys/class/backlight/*/max_brightness   # backlight exists?
ls -l /dev/input/                          # event* owned by android_input
id phablet                                # must list android_input, android_graphics, video, audio
udevadm info -q property -n /dev/input/event1 | grep -E 'ID_INPUT|GROUP'
```

- [ ] screen shows Lomiri, correct colours, no tearing
- [ ] touch works in all four orientations; rotation follows the device
- [ ] brightness slider changes the panel; auto-brightness follows light changes (§11)
- [ ] screen blanks on timeout, wakes on power key, and the panel is not black after wake

## 2. GPU / rendering (see [GPU_AUDIT.md](GPU_AUDIT.md) §7)

```sh
ls -l /dev/kgsl-3d0 /dev/ion                 # root:android_graphics 0660
id phablet | grep -o android_graphics
eglinfo -B | head -40                        # renderer must NOT be llvmpipe/softpipe
journalctl -b -u lomiri | grep -iE 'egl|renderer|platform'
ls /dev/dri 2>&1                             # expected: No such file or directory
```

- [ ] `/dev/kgsl-3d0` exists with group `android_graphics`
- [ ] EGL renderer names the Adreno/vendor driver
- [ ] scrolling the app grid and a long list is smooth (record a screen recording)

## 3. CPU, RAM, zram, thermals

```sh
nproc                                        # 8
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | sort -u
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq
systemctl status zram-touch.service          # must be active (defect 3 fix)
swapon --show ; cat /proc/swaps              # /dev/zram0
free -h ; zramctl
top -bn1 | head -20                          # idle CPU use, top consumers
cat /sys/class/thermal/thermal_zone*/type
paste <(cat /sys/class/thermal/thermal_zone*/type) <(cat /sys/class/thermal/thermal_zone*/temp)
```

- [ ] 8 cores online, frequency scaling actually moves under load
- [ ] zram swap present and used under memory pressure
- [ ] idle CPU and RAM recorded (no numbers are claimed before this)
- [ ] SoC/battery temperatures sane idle and under 10 minutes of load

## 4. Storage and SD card

```sh
findmnt /userdata ; df -h / /userdata
mount | grep -E 'rootfs.img|android-rootfs'
lsblk -f
# insert a microSD card, then:
dmesg | tail -20 ; udisksctl status
```

- [ ] `/` is the loop-mounted `/data/rootfs.img`, writable, survives reboot
- [ ] SD card appears, mounts read/write, unmounts cleanly, survives reboot
- [ ] no ext4 errors in `dmesg`/`journalctl -b -p err`

## 5. USB, OTG, gadget

```sh
systemctl status usb-moded
# with a PC attached:
lsusb   # on the PC: expect an MTP/ADB device
# with a USB stick + OTG adapter:
dmesg | tail -20 ; lsblk
```

- [ ] USB gadget enumerates on a PC and MTP/ADB works
- [ ] OTG host mode powers a stick and it mounts (independent of the installer's tests)
- [ ] unplug/replug recovers without a reboot

## 6. Wi-Fi

```sh
nmcli radio ; nmcli device status
nmcli device wifi list
nmcli device wifi connect "<SSID>" password "<pass>"
ip -4 addr show wlan0 ; ip route
ping -c3 1.1.1.1 ; getent hosts ubuntu.com
dmesg | grep -iE 'pronto|wlan|cfg80211'
ls /vendor/firmware_mnt/image/wlan 2>/dev/null   # firmware actually mounted?
```

- [ ] Wi-Fi toggles on/off from the indicator
- [ ] networks are listed (2.4 GHz and 5 GHz separately)
- [ ] WPA2 association, DHCP address, DNS resolution, HTTP fetch
- [ ] survives screen-off; reconnects after resume and after the AP disappears/returns

## 7. Bluetooth and BLE

```sh
ls -l /dev/vhci                    # must exist after the kernel rebuild
systemctl status bluebinder bluetooth
bluetoothctl show                  # controller address, powered
bluetoothctl scan on               # classic + BLE devices appear
```

- [ ] `bluebinder` stays active (not restart-looping)
- [ ] controller address is the phone's real one (`/var/lib/bluetooth/board-address`)
- [ ] pairing with a headset, A2DP playback, and a BLE device (watch/tracker) are seen
- [ ] toggling Bluetooth and resuming from suspend keep the controller usable

## 8. SIM, mobile network, calls, SMS

```sh
systemctl status ofono
find /dev -maxdepth 1 -name 'smd*' -o -name 'rmnet*'
dbus-send --system --print-reply --dest=org.ofono / org.ofono.Manager.GetModems
# after a modem appears:
ofono list-modems 2>/dev/null || true
mmcli -L 2>/dev/null || true
nmcli device status
```

Record `GetProperties` on the modem: `Online`, `Powered`, `SimPresent`,
`RegistrationStatus`, `SignalStrength`.

- [ ] SIM detected, IMEI/IMSI readable, network registered (LTE)
- [ ] mobile data: APN from the operator DB, IPv4 address on the data interface, DNS, ping
- [ ] incoming and outgoing call, audio in earpiece, mic works, hang-up clean
- [ ] SMS send and receive
- [ ] airplane mode on/off, and data reconnects after suspend/resume
- [ ] Wi-Fi ↔ mobile-data handover keeps a TCP connection alive

## 9. Audio

```sh
pactl info ; pactl list short sinks ; pactl list short sources
systemctl --user status pulseaudio 2>/dev/null || pgrep -a pulseaudio
journalctl -b | grep -iE 'droid|pulseaudio' | tail -40
speaker-test -t sine -f 440 -l 1     # or play a track from the media player
arecord -d 5 /tmp/mic.wav && aplay /tmp/mic.wav
```

- [ ] media playback on the speaker, volume control, no crackle/dropouts
- [ ] earpiece during a call, loudspeaker switch works
- [ ] primary mic records; headset mic works when a headset is inserted
- [ ] headphone insert/remove switches output automatically
- [ ] audio survives suspend/resume

## 10. Camera

```sh
ls /dev/video* /dev/media*
journalctl -b | grep -iE 'camera|aal|cam' | tail -40
```

- [ ] rear camera preview, still capture, flash/torch
- [ ] front camera preview and capture, switching between cameras
- [ ] video recording starts, writes a playable file, stops cleanly
- [ ] camera closes and reopens without a reboot (also after suspend)

## 11. Sensors, haptics, buttons

```sh
ls -l /dev/sensors
systemctl status sensorfwd
# rotation: turn the device, watch the UI
# proximity: cover the earpiece during a call, screen must blank
# vibration:
echo 200 > /sys/class/timed_output/vibrator/enable 2>/dev/null || \
  echo 200 > /sys/class/leds/vibrator/duration
```

- [ ] accelerometer: rotation and auto-rotate in all orientations
- [ ] proximity blanks the screen during calls
- [ ] ambient light changes brightness
- [ ] compass heading changes when the phone is rotated
- [ ] vibration fires for calls/haptics; power and volume keys behave; long-press works
- [ ] all of the above still true after suspend/resume

## 12. GPS

```sh
systemctl status lomiri-location-service
journalctl -b | grep -iE 'gnss|gps|location' | tail -40
```

Test outdoors with a clear sky view for at least 5 minutes.

- [ ] satellites visible, a real fix acquired (not network/cell location)
- [ ] position accurate within the expected few metres, updates while moving
- [ ] fix re-acquired after suspend/resume

## 13. Battery, charging, suspend/resume

```sh
upower -i $(upower -e | grep BAT)
cat /sys/class/power_supply/battery/{status,capacity,voltage_now,current_now,temp}
cat /sys/power/state
# suspend: press power, then
journalctl -b | grep -iE 'PM: |suspend|resume' | tail -40
cat /sys/power/suspend_stats/success 2>/dev/null
```

- [ ] percentage tracks reality; charging state and current/voltage report while charging
- [ ] USB charging raises the percentage; phone stays usable while charging
- [ ] power key suspends, any key/notification wakes, screen and touch return
- [ ] Wi-Fi, mobile data, Bluetooth, audio restart after resume
- [ ] overnight screen-off drain measured (percent/hour) **and recorded**
- [ ] `dmesg` after a night: no `watchdog`, `kernel BUG`, `Oops`, `mmc` or `EXT4-fs error`

## 14. Multimedia and browser

```sh
gst-inspect-1.0 --version
gst-inspect-1.0 | grep -iE 'v4l2|hybris|vaapi' | head
```

- [ ] browser renders a complex page, scrolling is usable
- [ ] local video plays with audio, fullscreen works, no A/V desync
- [ ] record whether decode is software (`top` shows high CPU) or hardware
- [ ] YouTube/streaming either works or fails with a specific, reported error

## 15. Stability soak

- [ ] 24 h with normal use: no random reboot, no UI freeze, no service restart loop
- [ ] `journalctl -b -p err` reviewed; `systemctl --failed` reviewed
- [ ] memory does not grow without bound (`free -h` before/after)
- [ ] `/data/pstore-logs` has no new capture after the soak

## Reporting template

```
device: sakura (3 GB), firmware: MIUI V12.0.4.0.PDMMIXM (Android 9, SDK 28)
zip: sakura-ut24.04-halium9-v0.1.9-<date>-<sha>.zip  sha256: <...>
sections run: 0,1,2,...
result per section: PASS / FAIL / PARTIAL, with the commands' actual output
new defects: <file:line, what was observed>
```
