# pester

Keeps a Mac's Wi-Fi radio awake, so SSH into it doesn't lag.

## Why

Between packets, a Mac's Wi-Fi radio dozes off, even while the Mac is wide awake, busy and plugged in.
Your router has to hold on to whatever arrives until the radio next checks in, roughly every 100 ms.
Type over SSH, and most keystrokes end up waiting.

`pester` pings your router 10 times a second, so the radio never gets the chance. From one MacBook to
another on the same Wi-Fi, 100 pings at typing speed:

|            | Average | Worst  |
| ---------- | ------- | ------ |
| Without it | 37 ms   | 112 ms |
| With it    | 7 ms    | 13 ms  |

That's about 500 bytes a second each way, none of which leaves your network. In the same test, pinging
every 200 ms did nearly as well, and every 250 ms started to let slow ones through.

Run it on the Mac you connect **to**. The one you're typing on wakes its own radio by sending.

## Install

```bash
make install    # builds, copies to ~/.local/bin, and starts the background agent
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
