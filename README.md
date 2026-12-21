# WiFiPin

A small macOS app that helps you get your Mac onto one specific Wi-Fi access point of
the network you are on.

## Why it exists

Offices often have many access points that all broadcast the same network name. macOS
decides which one to use and gives you no way to choose. If the one it picks is
overloaded, your connection is slow while a colleague a metre away on another access
point is fine, and nothing in System Settings lets you switch.

In our office one access point gave 1 to 12 Mbps download with 180 to 300 ms latency.
Another access point of the same network, with the same signal strength, gave over
100 Mbps. Turning Wi-Fi off and on kept landing on the slow one.

## What we found out about macOS

We first tried to make the app join the chosen access point directly. That does not
work, and these are the facts behind the current design:

- **macOS joins the strongest access point.** In 9 of 9 reconnects on our Mac it picked
  the strongest signal of the network, for example -45 dBm over -50 dBm.
- **An app cannot ask for a specific one.** The public CoreWLAN join call is treated as
  "join this network". We asked for an access point on channel 132 and the Mac
  connected to channel 36 a quarter of a second later, and to channel 44 another time.
- **The call that can force an access point is reserved for Apple.** macOS has an
  internal join request with a "force BSSID" setting. The Wi-Fi daemon refuses it for
  any process without a private Apple permission
  (`MISSING ENTITLEMENT, will not accept new XPC connection`).
- **Once connected, the Mac stays.** It only leaves an access point when the signal gets
  really weak.

## What it does

WiFiPin works with those rules:

1. It scans for every access point of the network you are connected to and lists them
   with address (BSSID), channel, band, channel width and signal.
2. You select the one you want and click **Switch to selected when it is strongest**.
3. The app rescans every 11 seconds and shows your target's signal next to the strongest
   other access point, and how many dB the target is short.
4. You move towards the target. When it leads by 3 dB in two scans in a row, the app
   switches Wi-Fi off and on. macOS reconnects by itself, to the strongest access point,
   which is now your target.
5. The app confirms where the Mac landed. You can then go back to your desk.

It needs no password: macOS reconnects with the one it already has saved.

## Requirements

- macOS 13 or later. Tested only on macOS 27.2 on Apple silicon.
- Xcode Command Line Tools, to build it: `xcode-select --install`
- The network must already be saved on your Mac (you have joined it before).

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
4. Wait about 12 seconds for the list. Click **Rescan** if an access point you expect is
   missing; single scans often miss some, and each rescan adds to the list.
5. Select your target and click **Switch to selected when it is strongest**.
6. Walk towards the target with the Mac and watch the status line. Keep the Mac still
   while it switches Wi-Fi off and on, about 15 seconds.

Click **Stop** to end the watching at any time. Nothing is changed until the target leads.

### Which access point should I pick?

Signal strength does not tell you which one is fast. A strong access point can be
overloaded. Ask a colleague with a good connection which one they are on (hold Option
and click the Wi-Fi icon in the menu bar to see BSSID and channel), or try one on a
different channel than yours and measure:

```sh
networkQuality
```

A healthy result has low idle latency (under about 60 ms) and a download speed close to
what colleagues get.

To see how busy your current channel is, read the link statistics macOS logs every few
seconds:

```sh
/usr/bin/log stream --predicate 'process == "airportd" AND eventMessage CONTAINS "LQM"'
```

`cca` is the share of time the channel is busy, and `txRetrans` compared with `txFrames`
shows how much your Mac has to resend. On our slow access point `cca` was 46 to 69% and
there were more retransmissions than frames.

## Why Location permission

macOS treats nearby Wi-Fi access point addresses as location data. Without Location
permission it removes the network name and BSSID from scan results. WiFiPin asks for the
permission only so that macOS shows it these addresses. It does not read your position
and sends nothing anywhere; the code is one file, `src/WiFiPin.m`.

## Limitations

- **You have to move.** The switch only happens at a spot where your target is the
  strongest access point by 3 dB. If no such spot is reachable, WiFiPin cannot help.
- **It does not stay pinned forever.** After sleep or a Wi-Fi restart macOS chooses
  again, by signal, and you repeat the walk.
- **The walk-and-switch is new.** The rule it relies on (macOS joins the strongest
  access point) is measured; the complete procedure has had little testing so far.
- **Not notarised.** The app is signed ad hoc on your own Mac by `build.sh`. A copy built
  on another Mac will be blocked by Gatekeeper, so build it yourself.

## The real fix

WiFiPin is a workaround. An overloaded access point is a network problem: ask whoever
runs the Wi-Fi to spread the access points over more channels, lower the power of the
bad one, or replace it. That fixes it for everyone, including phones.
