# FUCK HANE, FUCK CYBERPARK

# WiFiPin

A small macOS app that connects your Mac to one specific Wi-Fi access point of the
network you are on.

## Why it exists

Offices often have many access points that all broadcast the same network name. macOS
decides which one to use and gives you no way to choose. If the one it picks is
overloaded, your connection is slow while a colleague a metre away on another access
point is fine, and nothing in System Settings lets you switch.

In our office one access point gave 1 to 12 Mbps download with 180 to 300 ms latency.
Another access point of the same network, with the same signal strength, gave over
100 Mbps. Turning Wi-Fi off and on, or moving desks, kept landing on the slow one.

## What it does

1. Scans for every access point of the network you are connected to.
2. Lists them with their address (BSSID), channel, band, channel width and signal.
3. Joins the one you select and tells you where the Mac actually ended up.

## Requirements

- macOS 13 or later. Tested only on macOS 27.2 on Apple silicon.
- Xcode Command Line Tools, to build it: `xcode-select --install`
- The password of the Wi-Fi network.

## Build

```sh
git clone https://github.com/Levo-cpu/wifi-pin.git
cd wifi-pin
./build.sh
```

This creates `build/WiFiPin.app`. Copy it to your Applications folder if you want to keep it.

## Use

1. Connect to the Wi-Fi network as usual.
2. Open the app: `open build/WiFiPin.app`
3. Allow Location permission when macOS asks. See "Why Location permission" below.
4. Wait for the list. Click **Rescan** if an access point you expect is missing; single
   scans often miss some.
5. Select an access point, type the Wi-Fi password and click **Join selected**.

Wi-Fi drops for a few seconds while it switches. The status line then shows the access
point, channel and link rate you are on.

### Which access point should I pick?

Signal strength does not tell you which one is fast. A strong access point can be
overloaded. Pick one on a different channel than your current one, then measure:

```sh
networkQuality
```

A healthy result has low idle latency (under about 60 ms) and a download speed close to
what colleagues get. If it is no better, try the next one.

To see how busy your current channel is, read the link statistics macOS logs every few
seconds:

```sh
/usr/bin/log show --last 1m --predicate 'process == "airportd" AND eventMessage CONTAINS "LQM"' | tail -5
```

`cca` is the share of time the channel is busy, and `txRetrans` compared with `txFrames`
shows how much your Mac has to resend. On our slow access point `cca` was 46 to 69% and
there were more retransmissions than frames.

## Why Location permission

macOS treats nearby Wi-Fi access point addresses as location data. Without Location
permission it removes the network name and BSSID from scan results, and a join request
then names no network at all. WiFiPin asks for the permission only so that macOS shows
it these addresses. It does not read your position and sends nothing anywhere; the code
is one file, `src/WiFiPin.m`.

## Limitations

- **Undocumented macOS function.** The public CoreWLAN join call ignores which access
  point you ask for. WiFiPin uses an undocumented variant that carries a
  "force this BSSID" flag. Apple can change or remove it in any macOS update, and then
  the app stops working.
- **It does not stay pinned.** macOS can move to another access point later, for example
  after sleep or when you walk around. Run WiFiPin again when that happens.
- **The password is typed each time.** The app does not store it and does not read the
  one macOS has saved.
- **Error codes can mislead.** macOS sometimes reports an error (-3912) and completes the
  join a moment later, so WiFiPin checks where the Mac actually is before reporting. A
  wrong password also gives -3912.
- **Personal (password) networks only.** Enterprise networks with a username and
  password (802.1X) are not supported.
- **Not notarised.** The app is signed ad hoc on your own Mac by `build.sh`. A copy built
  on another Mac will be blocked by Gatekeeper, so build it yourself.

## The real fix

WiFiPin is a workaround. An overloaded access point is a network problem: ask whoever
runs the Wi-Fi to spread the access points over more channels, lower the power of the
bad one, or replace it. That fixes it for everyone, including phones.
