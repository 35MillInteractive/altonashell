#!/usr/bin/env python3
"""AltonaShell chat server: one private linkshell for Kingdom of Altonis players, whatever world they play in.

Based on the Stinkshell relay of XI: Forever Offline (GPLv3, https://github.com/Hurami89/xi-forever-offline).
Changed for Altonis, 2026-12-24: join codes, no website, app, Discord or announcements, several characters per player.
GPLv3 as well. Standard library only. Listens on 127.0.0.1; online it sits behind a web server that adds HTTPS.

Every request is a POST with JSON and the player's own random key in X-Altona-Key. Only a hash of the key is kept.
  /hello {name, code?, info?} -> {screen, seq, epoch}, or {error, need: "code"} until the player has given the join code once
  /say   {name, text}     -> {ok} or {error}
  /info  {name, info?}    -> {ok}   (info: job, level, support job, level, race, nation, rank, zone as numbers; none = hidden)
  /poll  {name, since, rv?} -> {seq, epoch, lines, people}, and {rv, roster} when rv is not the current one; waits up to 25 s for something new; {gone} = say hello again
  /leave {name}           -> {ok}
  /admin {do, ...}        -> for the owner's control window on a PC; the owner code goes in X-Altona-Owner instead of a key
Chat commands: /who. Moderators: /mute Name [minutes], /unmute, /kick, /ban, /unban. Owner: /code (a new join code; the
old one stops working, members stay; /code off: no shared code at all), /invite Who (a personal code that works once),
/modcode, /mod Name, /unmod Name, /forget Name (frees a name whose player lost the key).
/login CODE makes you owner (owner.txt) or moderator (a /modcode).
Run: python altonashell_relay.py --data FOLDER [--port 54310] [--proxy]   (--proxy: trust the web server's address header)
"""
import argparse, hashlib, json, os, re, secrets, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_TEXT, MAX_NAME, HISTORY, JOIN_HISTORY = 200, 15, 300, 40
ONLINE_FOR, POLL_WAIT = 70, 25
RATE = (5, 10)                      # lines, seconds
TRIES = (10, 600)                   # wrong codes per address, seconds
INVITE_DAYS, MAX_INVITES = 14, 1000
MAX_CHARACTERS = 20                 # names one player can hold
MAX_AT_ONCE = 400
NAME_RE = re.compile(r"[A-Za-z]{2,15}")
INFO_MAX = (30, 99, 30, 99, 8, 2, 20, 1023)          # job, level, support job, level, race, nation, rank, zone
LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


def clean(text, limit=MAX_TEXT):
    text = "".join(c for c in str(text) if 32 <= ord(c) < 127 and c != "|")
    return re.sub(r" +", " ", text).strip()[:limit]


def good_info(info):
    ok = isinstance(info, list) and len(info) == len(INFO_MAX) and all(type(x) is int and 0 <= x <= top for x, top in zip(info, INFO_MAX))
    return info if ok else None


def new_code():
    return "".join(secrets.choice(LETTERS) for _ in range(8))


class Room:
    def __init__(self, data):
        self.data, self.lock = data, threading.Condition()
        self.lines, self.seq, self.epoch = [], 0, secrets.token_hex(4)
        self.rv = 1                                         # counts up with every change of the member list
        self.seen, self.sent, self.tries = {}, {}, {}      # (who, name) -> {screen, t}; who -> times; address -> times
        self.state = {"salt": secrets.token_hex(16), "code": new_code(), "members": {}, "names": {}, "bans": {},
                      "ipbans": {}, "mutes": {}, "mods": {}, "modcodes": [], "owner": None, "invites": {}}
        os.makedirs(data, exist_ok=True)
        path = os.path.join(data, "state.json")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:         # a damaged file stops the start: never silently drop the bans
                self.state.update(json.load(f))
        else:
            self.save()
        owner = os.path.join(data, "owner.txt")
        if not os.path.exists(owner):
            with open(owner, "w", encoding="utf-8") as f:
                f.write(secrets.token_hex(12) + "\n")
            os.chmod(owner, 0o600)
        with open(owner, encoding="utf-8") as f:
            self.owner_code = f.read().strip()

    def save(self):
        path = os.path.join(self.data, "state.json")
        with open(path + ".part", "w", encoding="utf-8") as f:
            json.dump(self.state, f)
        os.chmod(path + ".part", 0o600)
        os.replace(path + ".part", path)

    def digest(self, kind, value):
        return hashlib.sha256(f"{self.state['salt']}|{kind}|{value}".encode()).hexdigest()[:32]

    # Everything below runs with self.lock held.
    def add(self, kind, screen, text, to=None):
        self.seq += 1
        self.lines.append({"seq": self.seq, "kind": kind, "screen": screen, "text": text, "to": to})
        del self.lines[:-HISTORY]
        self.lock.notify_all()

    def limited(self, table, key, rate, count=True):
        now = time.time()
        times = [t for t in table.get(key, []) if now - t < rate[1]]
        full = len(times) >= rate[0]
        table[key] = times if full or not count else times + [now]
        return full

    def banned(self, who, ip):
        return who in self.state["bans"] or ip in self.state["ipbans"]

    def muted(self, who):
        return self.state["mutes"].get(who, 0) > time.time()

    def role(self, who):
        return "owner" if self.state["owner"] == who else "mod" if who in self.state["mods"] else "player"

    def people(self):
        return sorted({v["screen"] for v in self.seen.values()}, key=str.lower)

    def roster(self):
        return sorted(([v["screen"], *(v["info"] or ())] for v in self.seen.values()), key=lambda x: x[0].lower())

    def info(self, who, name, info):
        me = self.seen.get((who, name))
        if not me:
            return {"gone": True}
        if me["info"] != good_info(info):
            me["info"], self.rv = good_info(info), self.rv + 1
        return {"ok": True}

    def screen_for(self, who, name):
        """The character's own name; if another player holds it, Name2, Name3..."""
        names, n, screen = self.state["names"], 1, name
        while names.get(screen.lower(), who) != who:
            n += 1
            screen = name[:MAX_NAME - len(str(n))] + str(n)
        if screen.lower() not in names:
            if sum(v == who for v in names.values()) >= MAX_CHARACTERS:
                return None
            names[screen.lower()] = who
            self.save()
        return screen

    def hello(self, who, ip, name, code, info=None):
        if self.banned(who, ip):
            return {"error": "You are banned from AltonaShell.", "banned": True}
        if who not in self.state["members"]:
            if not code:
                return {"error": "AltonaShell needs a join code.", "need": "code"}
            if self.limited(self.tries, ip, TRIES, count=False):
                return {"error": "Too many wrong codes. Try again in 10 minutes.", "need": "code"}
            typed = re.sub(r"[^A-Z0-9]", "", str(code).upper())
            invite = self.state["invites"].get(typed)
            if invite and (invite["by"] or invite["until"] < time.time()):
                self.limited(self.tries, ip, TRIES)
                return {"error": "That join code was already used or is too old. Ask for a new one.", "need": "code"}
            if not invite and not (self.state["code"] and secrets.compare_digest(typed, self.state["code"])):
                self.limited(self.tries, ip, TRIES)
                return {"error": "That join code is not right.", "need": "code"}
            self.state["members"][who] = {"since": int(time.time())}
            if invite:
                invite["by"], invite["used"] = name, int(time.time())
                self.state["members"][who]["note"] = invite["note"]
            self.save()
        self.state["members"][who]["ip"] = ip
        screen = self.screen_for(who, name)
        if not screen:
            return {"error": "You have used too many character names. Ask a moderator.", "banned": True}
        fresh = (who, name) not in self.seen
        self.seen[who, name] = {"screen": screen, "t": time.time(), "info": good_info(info)}
        self.rv += 1
        start = max(0, self.seq - JOIN_HISTORY)
        if fresh:
            self.add("enter", screen, screen + " has joined AltonaShell.")
        return {"screen": screen, "seq": start, "epoch": self.epoch}

    def invite(self, note):
        """A personal join code: works once, for INVITE_DAYS days."""
        book, now = self.state["invites"], time.time()
        for code in sorted(book, key=lambda c: book[c]["made"])[:max(0, len(book) - MAX_INVITES + 1)]:
            del book[code]
        code = new_code()
        while code in book or code == self.state["code"]:
            code = new_code()
        book[code] = {"note": clean(note, 40), "made": int(now), "until": int(now) + INVITE_DAYS * 86400, "by": None}
        self.save()
        return code

    def admin(self, ip, code, body):
        """The owner's control window. Same rules and limits as /login; nothing here shows a key or an address."""
        if self.limited(self.tries, ip, TRIES, count=False):
            return 403, {"error": "Too many wrong codes. Try again in 10 minutes."}
        if not secrets.compare_digest(code.encode("utf-8", "replace"), self.owner_code.encode()):
            self.limited(self.tries, ip, TRIES)
            return 403, {"error": "The owner code is not right."}
        do, st, now = body.get("do"), self.state, time.time()
        if do == "invite":
            made = self.invite(body.get("note", ""))
            return 200, {"code": made, "until": st["invites"][made]["until"]}
        if do == "revoke":
            invite = st["invites"].get(str(body.get("code")))
            if not invite or invite["by"]:
                return 200, {"error": "There is no open code like that."}
            del st["invites"][body["code"]]
            self.save()
            return 200, {"ok": True}
        if do == "overview":
            online = {v["screen"].lower(): v["info"] for v in self.seen.values()}
            return 200, {"online": self.people(), "code": st["code"], "invites": st["invites"], "players": [
                {"name": name.capitalize(), "online": name in online, "info": online.get(name), "role": self.role(who), "muted": self.muted(who),
                 "banned": who in st["bans"], "since": st["members"].get(who, {}).get("since", 0),
                 "note": st["members"].get(who, {}).get("note", "")} for name, who in sorted(st["names"].items())]}
        if do == "say":                 # a notice line: every add-on shows it as [AltonaShell] in gold with pale text
            name, text = str(body.get("name")), clean(body.get("text", ""))
            if not re.fullmatch(r"[A-Za-z0-9_]{2,15}", name) or not text:
                return 400, {"error": "Nothing to send."}
            self.add("system", "", f"{name}: {text}")
            return 200, {"ok": True}
        if do == "read" and type(body.get("since")) is int:
            return 200, {"seq": self.seq, "epoch": self.epoch, "online": len(self.people()), "lines": [
                {k: x[k] for k in ("kind", "screen", "text")} for x in self.lines if x["seq"] > body["since"] and x["to"] is None]}
        if do == "command" and re.match(r"/(code|modcode|mute|unmute|kick|ban|unban|mod|unmod|forget)\b", str(body.get("text"))):
            said, before = [], self.seq
            self.command("@console", ip, "", clean(body["text"]), said)
            return 200, {"said": said + [x["text"] for x in self.lines if x["seq"] > before and x["kind"] == "system"]}
        return 400, {"error": "bad request"}

    def gone(self, key):
        v = self.seen.pop(key, None)
        if v:
            self.rv += 1
            self.add("leave", v["screen"], v["screen"] + " has left AltonaShell.")

    def sweep(self):
        now = time.time()
        for key, v in list(self.seen.items()):
            if now - v["t"] > ONLINE_FOR:
                self.gone(key)
        for table, rate in ((self.sent, RATE), (self.tries, TRIES)):
            for key in [k for k, times in table.items() if not times or now - times[-1] > rate[1]]:
                del table[key]

    def say(self, who, ip, name, text):
        if self.banned(who, ip):
            return {"error": "You are banned from AltonaShell.", "banned": True}
        me = self.seen.get((who, name))
        if who not in self.state["members"] or not me:
            return {"gone": True, "error": "Not connected yet. Your line was not sent."}
        text = clean(text)
        if not text:
            return {"error": "Nothing to send."}
        if self.limited(self.sent, who, RATE):
            return {"error": "Slow down a little. Your line was not sent."}
        me["t"] = time.time()
        if text.startswith("/"):
            self.command(who, ip, me["screen"], text)
        elif self.muted(who):
            return {"error": "You are muted for now."}
        else:
            self.add("say", me["screen"], text)
        return {"ok": True}

    def command(self, who, ip, screen, text, console=None):
        word, *args = text.split()
        word, me, st = word.lower(), "owner" if console is not None else self.role(who), self.state

        def tell(msg):
            if console is not None:
                return console.append(msg)
            self.add("system", "", msg, to=who)
        if word == "/who":
            people = self.people()
            shown = people[:40]
            return tell(f"On AltonaShell ({len(people)}): " + ", ".join(shown) + (" ..." if len(people) > 40 else ""))
        if word == "/login" and args:
            if self.limited(self.tries, ip, TRIES, count=False):
                return tell("Too many wrong codes. Try again in 10 minutes.")
            if secrets.compare_digest(args[0], self.owner_code):
                st["owner"] = who
            elif args[0] in st["modcodes"]:
                st["modcodes"].remove(args[0])
                st["mods"][who] = screen
            else:
                self.limited(self.tries, ip, TRIES)
                return tell("That code is not right.")
            self.save()
            return tell("You are now " + ("the owner" if self.role(who) == "owner" else "a moderator") + " of AltonaShell.")
        if me == "player":
            return tell("Commands: /who")
        if me == "owner" and word == "/invite":
            code = self.invite(" ".join(args))
            return tell(f"Personal join code, works once, {INVITE_DAYS} days: {code[:4]}-{code[4:]}")
        if me == "owner" and word == "/code":
            st["code"] = "" if args and args[0].lower() == "off" else new_code()
            self.save()
            if not st["code"]:
                return tell("The shared join code is off. Personal codes (/invite Who) still work; members stay.")
            return tell(f"New join code: {st['code'][:4]}-{st['code'][4:]}. The old one no longer works; members stay.")
        if me == "owner" and word == "/modcode":
            st["modcodes"] = st["modcodes"][-9:] + [secrets.token_hex(8)]
            self.save()
            return tell(f"Moderator code, works once: {st['modcodes'][-1]}")
        everyone = ("/mute", "/unmute", "/kick", "/ban", "/unban")
        if args and (word in everyone or me == "owner" and word in ("/mod", "/unmod", "/forget")):
            name = clean(args[0], MAX_NAME)
            target = st["names"].get(name.lower())
            if not target:
                return tell(f"Nobody called {name} has been on AltonaShell.")
            if target == st["owner"] or target in st["mods"] and me != "owner":
                return tell("You cannot do that to a moderator.")
            if word == "/mute":
                minutes = min(int(args[1]), 10080) if len(args) > 1 and re.fullmatch(r"[0-9]{1,6}", args[1]) else 30
                st["mutes"][target] = time.time() + minutes * 60
                self.add("system", "", f"{name} has been muted for {minutes} minutes.")
            elif word == "/unmute":
                st["mutes"].pop(target, None)
                self.add("system", "", f"{name} can talk again.")
            elif word == "/kick":
                st["mutes"][target] = max(st["mutes"].get(target, 0), time.time() + 300)
                self.add("system", "", f"{name} has been kicked and can't talk for 5 minutes.")
            elif word == "/ban":
                st["bans"][target] = int(time.time())
                known = st["members"].get(target, {}).get("ip")
                if known and known != ip:               # (never the moderator's own address)
                    st["ipbans"][known] = target
                self.add("system", "", f"{name} has been banned.")
            elif word == "/unban":
                st["bans"].pop(target, None)
                st["ipbans"] = {k: v for k, v in st["ipbans"].items() if v != target}
                tell(f"{name} is no longer banned.")
            elif word == "/mod":
                st["mods"][target] = name
                tell(f"{name} is now a moderator.")
            elif word == "/unmod":
                st["mods"].pop(target, None)
                tell(f"{name} is no longer a moderator.")
            elif word == "/forget":
                del st["names"][name.lower()]
                tell(f"The name {name} is free again.")
            if word in ("/kick", "/ban"):
                for key in [k for k in self.seen if k[0] == target]:
                    self.gone(key)
            return self.save()
        tell("Commands: /who /mute Name [minutes] /unmute Name /kick Name /ban Name /unban Name" +
             (" /invite Who /code /modcode /mod Name /unmod Name /forget Name" if me == "owner" else ""))

    def poll(self, who, ip, name, since, wait=POLL_WAIT, rv=None):
        end = time.time() + wait
        while True:
            if self.banned(who, ip):
                return {"error": "You are banned from AltonaShell.", "banned": True}
            me = self.seen.get((who, name))
            if who not in self.state["members"] or not me:
                return {"gone": True}
            me["t"] = time.time()
            lines = [{k: v for k, v in x.items() if k != "to"} for x in self.lines
                     if x["seq"] > since and x["to"] in (None, who)]
            left = end - time.time()
            if lines or left <= 0:
                back = {"seq": self.seq, "epoch": self.epoch, "lines": lines, "people": self.people()[:200]}
                if type(rv) is int and rv != self.rv:       # (an add-on from before 0.3 never asks)
                    back.update(rv=self.rv, roster=self.roster()[:400])
                return back
            self.lock.wait(left)


def make_handler(room, proxy):
    slots = threading.BoundedSemaphore(MAX_AT_ONCE)

    class Handler(BaseHTTPRequestHandler):
        server_version, sys_version, timeout = "AltonaShell", "", 40

        def log_message(self, *args):
            pass

        def reply(self, code, body):
            data = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self.reply(*((200, {"ok": True}) if self.path == "/health" else (404, {"error": "unknown"})))

        def do_POST(self):
            if not slots.acquire(blocking=False):
                return self.reply(503, {"error": "AltonaShell is full right now."})
            try:
                self.reply(*self.answer())
            except OSError:
                pass                                        # the player closed the connection
            finally:
                slots.release()

        def answer(self):
            key = self.headers.get("X-Altona-Key", "")
            size = self.headers.get("Content-Length", "")
            admin = self.path == "/admin"
            if not admin and not re.fullmatch(r"[0-9a-f]{32}", key):
                return 403, {"error": "no key"}
            if not re.fullmatch(r"[0-9]{1,4}", size) or int(size) > 2048:
                return 400, {"error": "bad request"}
            try:
                body = json.loads(self.rfile.read(int(size)))
                name, since = body.get("name"), body.get("since", 0)
            except (ValueError, AttributeError, RecursionError):
                return 400, {"error": "bad request"}
            if not admin and (not isinstance(name, str) or not NAME_RE.fullmatch(name) or type(since) is not int):
                return 400, {"error": "bad request"}
            ip = self.client_address[0]
            if proxy:                                       # the last entry is the one our own web server added
                ip = self.headers.get("X-Forwarded-For", ip).split(",")[-1].strip()
            who, ip = room.digest("key", key), room.digest("ip", ip)
            with room.lock:
                if admin:
                    return room.admin(ip, self.headers.get("X-Altona-Owner", ""), body)
                if self.path == "/hello":
                    return 200, room.hello(who, ip, name, body.get("code"), body.get("info"))
                if self.path == "/say":
                    return 200, room.say(who, ip, name, body.get("text", ""))
                if self.path == "/poll":
                    return 200, room.poll(who, ip, name, since, rv=body.get("rv"))
                if self.path == "/info":
                    return 200, room.info(who, name, body.get("info"))
                if self.path == "/leave":
                    room.gone((who, name))
                    return 200, {"ok": True}
            return 404, {"error": "unknown"}
    return Handler


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = os.name != "nt"    # on Windows that would let a second copy start on the same port
    request_queue_size = 256            # everybody reconnects at once after a restart; the usual 5 turns players away

    def handle_error(self, request, client_address):
        if not isinstance(sys.exc_info()[1], OSError):      # a player closing the game mid-poll is no error
            super().handle_error(request, client_address)


def serve(data, port=54310, proxy=False, host="127.0.0.1"):
    room = Room(data)
    server = Server((host, port), make_handler(room, proxy))

    def sweeper():
        while True:
            time.sleep(5)
            with room.lock:
                room.sweep()
    threading.Thread(target=sweeper, daemon=True).start()
    return room, server


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="AltonaShell chat server")
    ap.add_argument("--data", required=True)
    ap.add_argument("--port", type=int, default=54310)
    ap.add_argument("--proxy", action="store_true")
    a = ap.parse_args()
    room, server = serve(a.data, a.port, a.proxy)
    print(f"AltonaShell on 127.0.0.1:{a.port}. The join code and owner code are in {a.data}", flush=True)
    server.serve_forever()
