# pester

A launchd job that regularly pings your router to keep your Mac's Wi-Fi radio awake.

## Why

Over Wi-Fi, a MacBook makes a good client and a bad server.

When a MacBook sends something, its Wi-Fi radio wakes up right away. When something is sent *to* it,
the radio may well be dozing, and your router has to hold on to the packet until it next checks in,
roughly every 100 ms. This happens even while the MacBook is wide awake, busy and plugged in.

You'd rarely notice on the MacBook in front of you, since it's usually the one asking. But SSH into it
from another machine, and most of your keystrokes sit at the router, waiting.

So run `pester` on the MacBook you connect **to**. It pings your router 10 times a second, which never
gives the radio a chance to doze off. From one MacBook to another, 100 pings at typing speed:

| On the receiving MacBook | Average | Worst  |
| ------------------------ | ------- | ------ |
| Without `pester`         | 37 ms   | 112 ms |
| With `pester`            | 7 ms    | 13 ms  |

That's about 500 bytes a second each way, none of which leaves your network.

## Install

[Homebrew](https://brew.sh) is recommended:

```bash
brew install --cask lightningboltemoji/tap/pester
```

or manually from the [releases page](https://github.com/lightningboltemoji/pester/releases).

Then start the background agent:

```bash
pester install
```

If macOS asks whether pester can find devices on your local network, allow it: that's the router.

## Usage

```bash
pester                      # what it's doing
pester stop                 # stop pinging, across reboots
pester start                # resume
pester set interval 100ms   # 20ms to 1s, applied within a second
pester set battery on       # keep pinging on battery
pester test air.local       # how responsive is another Mac, at typing speed?
pester status --json        # the status as JSON
pester watch                # that JSON as a line, then another whenever it changes
pester install              # install and start the background agent
pester uninstall            # stop and remove it
pester --version
```

The default interval of 100 ms has some room to spare. In the test above, 200 ms did nearly as well, and
250 ms started to let slow ones through.

It pauses by itself on battery, on a wired connection, and off Wi-Fi. It finds the router by itself
too, and follows when you change networks.

`pester test` has to run on a *different* Mac from the one you're testing: pinging out wakes your own
radio, which hides the problem.

## Configuration

`$XDG_CONFIG_HOME/pester/config.json` (default `~/.config/pester/config.json`), reread every second:

```json
{
  "enabled" : true,
  "interval-ms" : 100,
  "on-battery" : false
}
```

## Scripts and status bars

Each line `pester watch` prints is complete, and every key is always present, with `null` when it has
no value. It exits when its reader closes the pipe.

| Key            | Value                                                               |
| -------------- | ------------------------------------------------------------------- |
| `state`        | `pinging`, `paused`, `stopped` or `not-running`                     |
| `reason`       | why it isn't pinging: `stopped`, `battery`, `wired`, `no-wifi`, `offline` |
| `interface`    | the Wi-Fi interface, e.g. `en0`                                     |
| `router`       | what it pings                                                       |
| `interval-ms`  | how often                                                           |
| `on-battery`   | whether it pings on battery                                         |
| `problem`      | why pings aren't getting through, if they aren't                    |
| `config-error` | why config.json can't be read, if it can't                          |

## Files

| Path                                            | Contents                       |
| ----------------------------------------------- | ------------------------------ |
| `~/.config/pester/config.json`                  | Settings                       |
| `~/Library/Application Support/pester/agent.json` | What the agent last reported |
| `~/Library/LaunchAgents/zip.tanner.pester.plist` | LaunchAgent                   |
| `~/Library/Logs/pester.log`                     | Log                            |

## Limitations

- It only fixes dozing. If Wi-Fi still stutters, look at AirDrop, Universal Control and friends (they
  pull the radio onto other channels), or at an access point that keeps scanning.
- It starts at login, so not after a reboot until someone logs in.
- IPv4 routers only.
