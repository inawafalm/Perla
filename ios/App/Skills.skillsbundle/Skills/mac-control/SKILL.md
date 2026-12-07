---
name: mac-control
description: "Control one of the user's Macs from this device, such as locking it, sleeping it or its display, restarting it or shutting it down, keeping it awake, changing its volume, muting it, pausing or skipping what it plays, opening or quitting its apps, reading or setting its clipboard, seeing its screen, asking how it is doing, or seeing, opening or stopping what it is serving on localhost, such as a dev server on port 3000. Use when the user mentions their Mac, names one of their Macs, or asks Perla to do one of these. Not for the same things on this iPhone, and not for coding agents, git, or shell commands."
---

# Controlling a Mac

## Which Mac

- "My Mac", or no Mac named: leave the Mac empty. The command goes to the user's default Mac.
- A Mac named, such as "Studio": use that Mac. If the name could mean two Macs, ask which.
- "All my Macs" or "every Mac": turn on All Macs in the Lock Mac, Sleep Mac Display, Sleep Mac or
  Mute Mac tool. Every other tool works on one Mac at a time. For anything else asked of all Macs,
  ask which Mac.
- If a Mac can't be reached, say so. Don't do it on a different Mac instead.

## The Mac or this iPhone

Volume, mute, play, pause, skip and lock also exist on this iPhone. Use the Mac tools only when
the user says the Mac, names one of their Macs, or asks Perla. Otherwise they mean this device.

## The display or the whole Mac

The Sleep Mac Display tool turns the screen off and stops nothing. The Sleep Mac, Restart Mac and
Shut Down Mac tools stop the agents and commands running on that Mac, and after Sleep Mac or Shut
Down Mac it can't be reached from here until someone wakes it or turns it on.

- "Turn off the screen" or "sleep the display" means Sleep Mac Display.
- If the user says "sleep my Mac" and it isn't clear which they mean, ask.
- If you know agents are working on that Mac, say so before sleeping, restarting or shutting it down.

## Apps

Quit an app normally. Force quit only when the user says "force quit" or says the app is frozen or
not responding, because force quitting loses the app's unsaved changes.

## Dev servers

"Localhost", "what's running" and "port 3000" are about the Mac, not this iPhone. Use the Dev
Servers on Mac tool to see what is listening before opening or stopping one the user described by
name rather than by port, so you have its port. If more than one matches what they said, ask
which. Stop only the one the user named.

## Don't

- Don't restart or shut down a Mac the user didn't name when they have more than one. Ask which.
- Don't change a Mac's clipboard, volume or apps as a side effect of another request.
