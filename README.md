# AltonaShell

One linkshell for Kingdom of Altonis players, whatever world they play in. You wear a pearl in Linkshell 1 or 2 and talk with `/l` or `/l2`, just like any other linkshell. Everyone else on AltonaShell sees it in their own game.

**Mods → Add from GitHub → `35MillInteractive/altonashell`**

For [XI: Forever Offline](https://github.com/35MillInteractive/xi-forever-offline/releases) v0.5.7, v0.5.9 or v0.5.10 on Windows. This is an early version.

**You need a join code.** Ask for one in the Altonis Discord. A personal code works once, and you only enter it once.

## Getting started

1. Close the game and stop the server.
2. In Forever, open **Mods**, choose **Add from GitHub** and enter `35MillInteractive/altonashell`.
3. Press **PLAY** and log in with a free bag slot. A white AltonaShell linkpearl arrives in your bag.
4. Equip it in Linkshell 1 or 2. It works from any bag you can carry with you.
5. Type `/altona join` followed by your code. That's it. Talk with `/l` or `/l2`.

Updates come through **Mods → Check for mod updates**.

## Commands

| Command | What it does |
|---|---|
| `/altona` | Opens the window with the chat and the member list |
| `/altona menu off` | Keeps everyone out of the game's own Linkshell menu. It lists the whole shell while you wear the pearl |
| `/altona members` | Who is online, with job, race, rank and zone |
| `/altona share off` | Hides your job, level, race, rank and zone. Others see only your name |
| `/altona ignore Name` | Hides someone's lines. `/altona unignore Name` shows them again |
| `/altona joins on` | Shows when people join and leave |
| `/altona log off` | Keeps AltonaShell out of your chat log. The window still shows it |
| `/altona pearl` | Asks for a new pearl if you lost yours, and reconnects you |
| `/altona status` | What is connected and what happened last. Handy for bug reports |

Your other linkshell works as always. Take the pearl off to leave.

## What others can see, and what is stored

AltonaShell goes over the internet, so don't share private details on it.

- **Other members see** your character's name and what you say. Unless you turn sharing off, they also see your job, level, race, nation, rank and zone.
- **The chat server keeps** your character names, the day you joined, who your personal code was made for, and scrambled versions of your key and internet address, which it needs to keep banned players out. It holds the last 300 chat lines in memory and never writes them to disk.
- **On your PC**, `Ashita/config/addons/altonashell/key.txt` is what identifies you. Never share it: anyone who has it can talk as you.
- Nothing that arrives through the chat is ever run as a command.

Moderators can mute, kick and ban.

## Turning it off

Close the game and server, then turn AltonaShell off in **Mods**. The pearl stays in your bag until you drop it. Your world keeps an unused linkshell entry, and your settings stay in `Ashita/config/addons/altonashell`.

## Source and credits

AltonaShell is adapted from **Stinkshell** of [XI: Forever Offline](https://github.com/Hurami89/xi-forever-offline) and is under the same license, [GPLv3](LICENSE). Thank you to the Forever team.

- `addon` is the Ashita add-on, `server` gives out the pearl, `chat-server` is the chat server.
- `source` holds the source of `altonalink.dll`: `altonalink.c` makes the secure connection, `altonamenu.c` adds the shell's players to the game's Linkshell menu. Build it for 32-bit with Visual Studio: `cl /O2 /MT /GS /guard:cf /LD altonalink.c altonamenu.c /link /DYNAMICBASE /NXCOMPAT winhttp.lib bcrypt.lib ws2_32.lib`

Something odd? [Report it here](https://github.com/35MillInteractive/altonashell/issues).
