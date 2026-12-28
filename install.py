"""AltonaShell's install script for Forever's Mods page (GPLv3). Adds four add-on files, one server module and one marked
line in the boot script. Turning it off takes all of that out again. The player's key and choices stay in
Ashita/config/addons/altonashell. "database" is on in mod.json only so that the launcher saves the world first."""
from pathlib import Path
import os, re, subprocess

FILES = ("altonashell.lua", "altona_link.lua", "altona_net.lua", "altonalink.dll", "LICENSE")
MARK, LOAD = b"# AltonaShell managed startup", b"/addon load altonashell"
BUSY = (b"pol.exe", b"xiloader.exe", b"xi_map.exe", b"xi_world.exe", b"xi_connect.exe", b"xi_search.exe")


def guard(ctx):
    if os.name == "nt":
        rows = subprocess.check_output(["tasklist.exe", "/fo", "csv", "/nh"], creationflags=subprocess.CREATE_NO_WINDOW)
        if any(line.split(b'",')[0].strip(b'"') in BUSY for line in rows.lower().splitlines()):
            ctx.fail("Close the game and stop the server before changing AltonaShell.")


def startup(ctx, on):
    """Our two lines in the boot script; nothing else in it is touched."""
    folder = Path(ctx.ashita_dir) / "scripts"
    script = folder / "phoenixsolo.txt"
    if not script.is_file():
        script = folder / "xiforever.txt"
    if not script.is_file():
        return None if not on else ctx.fail("Forever's boot script is missing.")
    raw = script.read_bytes()
    lines, out, ours = raw.splitlines(True), [], False
    for line in lines:
        if line.strip() == MARK:
            ours = True
            continue
        if not (ours and line.strip().lower() == LOAD):
            out.append(line)
        ours = False
    if on and not any(re.match(rb"\s*/addon\s+load\s+altonashell\b", line, re.I) for line in out):
        nl = b"\r\n" if b"\r\n" in raw else b"\n"
        loads = [i for i, line in enumerate(out) if re.match(rb"\s*/addon\s+load\s", line, re.I)]
        if not loads:
            ctx.fail("Forever's boot script has no add-ons in it.")
        at = loads[-1] + 1
        if not out[at - 1].endswith(b"\n"):
            out[at - 1] += nl
        out[at:at] = [MARK + nl, LOAD + nl]
    new = b"".join(out)
    if new != raw:
        ctx.backup_file(str(script))                    # put back if this run fails
        tmp = script.with_name("altonashell-startup.tmp")
        tmp.write_bytes(new)
        os.replace(tmp, script)
        ctx.journal.pop(str(script.absolute()), None)   # later changes by others must survive turning us off


def install(ctx):
    guard(ctx)
    addon = Path(ctx.ashita_dir) / "addons" / "altonashell"
    module = Path(ctx.server_dir) / "modules" / "altonashell" / "altonashell.lua"
    if not (Path(ctx.server_dir) / "modules/custom/late/stinkshell.lua").is_file():
        ctx.fail("This Forever has no linkshell pearls for add-ons yet. AltonaShell needs v0.5.7 or v0.5.9.")
    for name in FILES:
        ctx.install_file("addon/" + name, str(addon / name))
    ctx.install_file("server/altonashell.lua", str(module))
    startup(ctx, True)
    ctx.log("AltonaShell is in. It loads the next time you press PLAY.")


def remove(ctx):
    guard(ctx)
    startup(ctx, False)
