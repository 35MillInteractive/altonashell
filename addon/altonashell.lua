--[[
AltonaShell  (Kingdom of Altonis)
One linkshell for Altonis players in every world. The Altonis server gives you a pearl white AltonaShell linkpearl at login.
Equip it in Linkshell 1 or 2 and talk with /l or /l2, as on any linkshell. Unequip it to leave.

  /altona               open or close the shell panel
  /altona join CODE     enter your join code (once; ask for one in the Altonis Discord)
  /altona say TEXT      say something (the same as /l or /l2)
  /altona who           who is on
  /altona members       the member list: job, level, race, nation, rank and zone
  /altona menu on|off   everyone on the shell in the game's own Linkshell menu too (default on)
  /altona share on|off  show those details of yours to the others (default on; off = only your name)
  /altona pearl         ask for a replacement pearl
  /altona ignore Name   hide a player's lines; /altona unignore Name shows them again; /altona ignore lists them
  /altona log on|off    shell lines in your chat log (default on)
  /altona joins on|off  "has joined / has left" lines in your chat log (default off)
  /altona status        what is connected and what happened last (for bug reports)
Moderators: /altona say /mute Name [minutes], /unmute, /kick, /ban, /unban. /altona say /login CODE once.

Nothing that arrives from the shell is ever run as a command. Your choices and your private key are in
config/addons/altonashell. Anyone with key.txt can talk as you: never share it.

Adapted 2026-12-24 from Stinkshell 3.1 of XI: Forever Offline (GPLv3, https://github.com/Hurami89/xi-forever-offline).
Changed: own pearl, own chat server with join codes, own connection instead of the launcher's. GPLv3 as well.
]]
addon.name    = 'altonashell';
addon.author  = '35Mill_, from Stinkshell by XI: Forever Offline';
addon.version = '0.4.0';
addon.desc    = 'The linkshell of the Kingdom of Altonis, across every world.';
addon.link    = 'https://github.com/35MillInteractive/altonashell';

require('common');

-- The name in one place (the pearl has its own: NAME in the server module, and MARK below follows it)
local NAME = 'AltonaShell';
-- The chat server. LAB: a file named server.txt in config/addons/altonashell can name another one.
local URL  = 'https://chat.kingdomofaltonis.com';
-- What the server writes into the pearl: group key, colour, rank and the packed name (Exdata::Linkshell)
local MARK = string.char(0x53, 0x41, 0xFF, 0xFE, 3, 0x6C, 0xC5, 0x0F, 0x38, 0x1B, 0x48, 0x14, 0xC3, 0x3F);

local GOLD_CODE, TEXT_CODE = 78, 67;
local MAX_LINES, LOG_BURST = 200, 6;

local imgui;
do local ok, mod = pcall(require, 'imgui'); if ok then imgui = mod; end end

local S = {
    open = { false }, input = { '' }, code = { '' }, lines = {}, slots = {}, echoes = {}, ignore = {},
    settings = { log = true, joins = false, share = true, menu = true }, scroll = false, lastTick = -1000, page = 'chat', infoAt = 0, menuAt = 0,
    events = {}, attempts = 0,
};
local link, net;
local function now() return os.clock(); end
local function c1(n, text) return '\30' .. string.char(n) .. text .. '\30\01'; end
local function tell(text) print(c1(GOLD_CODE, '[' .. NAME .. ']') .. ' ' .. c1(TEXT_CODE, text)); end
-- The last things that happened, for /altona status
local function note(text)
    table.insert(S.events, { at = now(), text = text });
    if #S.events > 8 then table.remove(S.events, 1); end
end
local function dir() return AshitaCore:GetInstallPath() .. '/config/addons/altonashell/'; end

local function myName()
    local ok, name = pcall(function()
        local memory = AshitaCore:GetMemoryManager();
        local player = memory:GetPlayer();
        if player:GetLoginStatus() ~= 2 then return nil; end
        local zoning = player.GetIsZoning and player:GetIsZoning();
        if zoning == true or (type(zoning) == 'number' and zoning ~= 0) then return nil; end
        return memory:GetParty():GetMemberName(0);
    end);
    return ok and type(name) == 'string' and name:match('^%a+$') or nil;
end

-- What the member list shows about me: job, level, support job, level, race, nation, rank, zone. nil = hidden or not known yet.
local function myInfo()
    if not S.settings.share then return nil; end
    local ok, info = pcall(function()
        local memory = AshitaCore:GetMemoryManager();
        local player, party = memory:GetPlayer(), memory:GetParty();
        local t = { player:GetMainJob(), player:GetMainJobLevel(), player:GetSubJob(), player:GetSubJobLevel(),
            memory:GetEntity():GetRace(party:GetMemberTargetIndex(0)), player:GetNation(), player:GetRank(), party:GetMemberZone(0) };
        for i = 1, 8 do t[i] = math.floor(tonumber(t[i])); end
        return t[1] > 0 and t[2] > 0 and t or nil;
    end);
    return ok and info or nil;
end

-- One line of plain text, as the chat server will store it. Auto-translate phrases are codes only the game can read.
local function clean(text)
    text = tostring(text or ''):gsub('\253[^%z]?[^%z]?[^%z]?[^%z]?\253', '[...]');
    text = text:gsub('[%z\1-\31\127-\255|]', ''):gsub(' +', ' ');
    return (text:match('^%s*(.-)%s*$') or ''):sub(1, 200);
end

-- ---------------------------------------------------------------- files
local function readFile(name)
    local f = io.open(dir() .. name, 'rb');
    if not f then return nil; end
    local text = f:read('*a');
    f:close();
    return text;
end
local function writeFile(name, text)
    pcall(ashita.fs.create_directory, dir());
    local f = io.open(dir() .. name, 'wb');
    if not f then return false; end
    local ok = f:write(text);
    return f:close() and ok ~= nil;
end
local function loadSettings()
    for k, v in (readFile('settings.txt') or ''):gmatch('(%a+)=([^\r\n]*)') do
        if k == 'log' or k == 'joins' or k == 'share' or k == 'menu' then S.settings[k] = v == '1'; end
        if k == 'ignore' then for name in v:gmatch('%w+') do S.ignore[name:lower()] = name; end end
    end
end
local function ignoreNames()
    local names = {};
    for _, name in pairs(S.ignore) do table.insert(names, name); end
    table.sort(names);
    return names;
end
local function saveSettings()
    writeFile('settings.txt', ('log=%s\njoins=%s\nshare=%s\nmenu=%s\nignore=%s\n'):format(S.settings.log and '1' or '0',
        S.settings.joins and '1' or '0', S.settings.share and '1' or '0', S.settings.menu and '1' or '0', table.concat(ignoreNames(), ',')));
end

-- ---------------------------------------------------------------- the pearl
-- The server says which bag slot each linkshell slot wears (at login, after a zone and with every change) and the world's own
-- group id. The item in that bag slot is checked again for every line. S.home: the slot this character wears the pearl in, as
-- last confirmed. It outlives a zone, so that a line typed before the world has answered is held back and not said elsewhere.
-- true = our pearl, false = no pearl there (or not readable yet), 'other' = another linkshell's pearl
local function look(at)                                 -- at = { bag, place in it }: a pearl can be worn from a satchel, sack or case too
    if not at or at[1] < 0 or at[1] > 17 or at[2] < 1 or at[2] > 80 then return false; end
    local item = AshitaCore:GetMemoryManager():GetInventory():GetContainerItem(at[1], at[2]);
    if not item or item.Id ~= 515 then return false; end
    local extra = item.Extra;
    if type(extra) ~= 'string' then return false; end
    local a, b, c, d = extra:byte(1, 4);
    return extra:sub(5, 4 + #MARK) == MARK and a + b * 256 + c * 65536 + d * 16777216 == S.group or 'other';
end
local function worn(at) return look(at) == true; end
local function equipped()
    if not S.group or S.group == 0 or not S.name or S.zoning or S.name ~= myName() then return nil; end
    local ok1, one = pcall(worn, S.slots[1]);
    local ok2, two = pcall(worn, S.slots[2]);
    if not ok1 or not ok2 or one == two then return nil; end
    return one and 1 or 2;
end
local function needPearl()
    if equipped() then return true; end
    if S.home then
        tell('Reconnecting: this world has not confirmed your pearl yet. /altona pearl asks again now.');
        return false;
    end
    tell('Equip the pearl white ' .. NAME .. ' pearl in Linkshell 1 or 2 first. /altona pearl gets you one.');
    return false;
end

-- ---------------------------------------------------------------- lines
local function addLine(line)
    table.insert(S.lines, line);
    while #S.lines > MAX_LINES do table.remove(S.lines, 1); end
    S.scroll = true;
end
-- The game already showed what I typed with /l: the same line coming back is not shown twice
local function nativeEcho(line)
    local t = now();
    for i = #S.echoes, 1, -1 do
        if t - S.echoes[i].at > 60 then table.remove(S.echoes, i); end
    end
    for i, sent in ipairs(S.echoes) do
        if line.screen == link.me and line.text == sent.text then table.remove(S.echoes, i); return true; end
    end
    return false;
end
local function logLine(line)
    if line.kind == 'say' then
        if nativeEcho(line) or not S.settings.log then return; end
        -- The game's own linkshell modes, as text only. Never queue received text as a command.
        AshitaCore:GetChatManager():AddChatMessage(S.active == 2 and 214 or 14, false, '<' .. line.screen .. '> ' .. line.text);
    elseif line.kind == 'enter' or line.kind == 'leave' then
        if S.settings.joins then tell(line.text); end
    else
        tell(line.text);
    end
end
local on = {};
function on.system(text) addLine({ kind = 'system', screen = '', text = text }); tell(text); end
function on.joined(screen)
    note('connected');
    tell('Connected in Linkshell ' .. tostring(S.active) .. (screen ~= S.name and ('. Your name here is ' .. screen .. '.') or '.'));
end
function on.lines(lines)
    local fresh, skipped = {}, 0;
    for _, raw in ipairs(lines) do
        local line = { kind = raw.kind, screen = clean(raw.screen):sub(1, 15), text = clean(raw.text) };
        if line.kind == 'system' or not S.ignore[line.screen:lower()] then
            addLine(line);
            table.insert(fresh, line);
        end
    end
    local start = math.max(1, #fresh - LOG_BURST + 1);
    for i = 1, start - 1 do
        if fresh[i].kind == 'say' and not nativeEcho(fresh[i]) then skipped = skipped + 1; end
    end
    if skipped > 0 and S.settings.log then tell(skipped .. ' earlier line(s): /altona to read them.'); end
    for i = start, #fresh do logLine(fresh[i]); end
end

local function leave()
    if link then link.stop(); end
    S.active, S.open[1], S.input[1], S.code[1], S.lines, S.echoes = nil, false, '', '', {}, {};
end
local function say(text, native)
    text = clean(text);
    if text == '' then return; end
    if native and text:match('^[/!#]') then return tell('That line was not sent. For shell commands use /altona say ' .. text); end
    if link.say(text) then
        if native then
            table.insert(S.echoes, { at = now(), text = text });
            if #S.echoes > 32 then table.remove(S.echoes, 1); end
        end
    elseif link.state == 'code' then
        tell('Your line was not sent. Type /altona join CODE first.');
    else
        tell('Your line was not sent: not connected yet.');
    end
end

-- ---------------------------------------------------------------- the panel
local WHITE, GOLD, SOFT, DIM = { 1, 1, 1, 1 }, { 0.95, 0.82, 0.45, 1 }, { 0.78, 0.80, 0.86, 1 }, { 0.55, 0.58, 0.66, 1 };
local function colored(rgba, text)
    imgui.PushStyleColor(ImGuiCol_Text, rgba);
    imgui.TextWrapped((text:gsub('%%', '%%%%')));
    imgui.PopStyleColor(1);
end
local RACES = { 'Hum', 'Hum', 'Elv', 'Elv', 'Tar', 'Tar', 'Mit', 'Gal' };
local NATIONS = { [0] = { "S", { 1.0, 0.55, 0.50, 1 } }, { "B", { 0.55, 0.72, 1.0, 1 } }, { "W", { 0.55, 0.92, 0.60, 1 } } };
local names = {};
local function gameName(list, id)
    local key = list .. id;
    if not names[key] then
        local ok, text = pcall(function() return AshitaCore:GetResourceManager():GetString(list, id); end);
        text = ok and type(text) == 'string' and clean(text) or '';
        names[key] = text ~= '' and text or '?';
    end
    return names[key];
end
-- One row for the list from what the server sent: { name, job, race, nation letter and rank, colour, zone }
local function memberRow(raw)
    local row = { name = clean(raw[1]):sub(1, 15), job = '-', race = '', rank = '', color = DIM, zone = '' };
    local n = {};
    for i = 1, 8 do
        n[i] = tonumber(raw[i + 1]);
        if not n[i] then return row; end                 -- hidden, or an older add-on
    end
    row.job = gameName('jobs.names_abbr', n[1]) .. n[2];
    if n[3] > 0 and n[4] > 0 then row.job = row.job .. '/' .. gameName('jobs.names_abbr', n[3]) .. n[4]; end
    local nation = NATIONS[n[6]];
    row.race, row.zone = RACES[n[5]] or '', gameName('zones.names', n[8]);
    if nation then row.rank, row.color = nation[1] .. n[7], nation[2]; end
    return row;
end
local function cell(rgba, text)
    imgui.TableNextColumn();
    imgui.TextColored(rgba, (text:gsub('%%', '%%%%')));
end
local function members()
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingFixedFit);
    if not imgui.BeginTable('##altona_members', 5, flags, { 0, 0 }) then return; end
    imgui.TableSetupScrollFreeze(0, 1);
    for _, c in ipairs({ 'Job', 'Race', 'Rank', 'Name' }) do imgui.TableSetupColumn(c, ImGuiTableColumnFlags_WidthFixed, 0, 0); end
    imgui.TableSetupColumn('Zone', ImGuiTableColumnFlags_WidthStretch, 0, 0);
    imgui.TableHeadersRow();
    for _, raw in ipairs(link.roster) do
        if type(raw) == 'table' then
            local row = memberRow(raw);
            imgui.TableNextRow();
            cell(SOFT, row.job); cell(SOFT, row.race); cell(row.color, row.rank);
            cell(row.name == link.me and WHITE or GOLD, row.name); cell(SOFT, row.zone);
        end
    end
    imgui.EndTable();
end
local function render(slot)
    if not imgui or not S.open[1] then return; end
    imgui.SetNextWindowSize({ 440, 260 }, ImGuiCond_FirstUseEver);
    imgui.PushStyleColor(ImGuiCol_WindowBg, { 0.05, 0.08, 0.22, 0.92 });
    if imgui.Begin(NAME .. '  LS' .. slot .. '###altonashell', S.open, ImGuiWindowFlags_NoCollapse) then
        if link.state == 'code' then
            colored(GOLD, 'Enter the join code you got on the Altonis Discord. You only need it once.');
            local enter = imgui.InputText('##altona_code', S.code, 20, ImGuiInputTextFlags_EnterReturnsTrue);
            imgui.SameLine();
            if (imgui.Button('Join') or enter) and S.code[1] ~= '' then link.join(S.code[1], now()); S.code[1] = ''; end
        elseif link.state == 'on' then
            if imgui.Button('Chat') then S.page = 'chat'; end
            imgui.SameLine();
            if imgui.Button('Members (' .. #link.people .. ')###altona_members_button') then S.page = 'members'; end
        end
        if link.state == 'on' and S.page == 'members' then
            imgui.Separator();
            members();
            imgui.End();
            imgui.PopStyleColor(1);
            return;
        end
        if link.state ~= 'code' then
            colored(link.state == 'on' and GOLD or DIM, link.state == 'on' and (#link.people .. ' online: ' .. table.concat(link.people, ', ')) or 'Connecting...');
        end
        imgui.Separator();
        imgui.BeginChild('altona_chat', { 0, -28 }, 0);
        for _, line in ipairs(S.lines) do
            if line.kind == 'say' then colored(line.screen == link.me and WHITE or GOLD, '<' .. line.screen .. '> ' .. line.text);
            else colored(line.kind == 'system' and SOFT or DIM, line.text); end
        end
        if S.scroll then imgui.SetScrollHereY(1.0); S.scroll = false; end
        imgui.EndChild();
        local enter = imgui.InputText('##altona_say', S.input, 200, ImGuiInputTextFlags_EnterReturnsTrue);
        imgui.SameLine();
        if (imgui.Button('Say') or enter) and S.input[1] ~= '' then
            say(S.input[1]);
            S.input[1] = '';
            imgui.SetKeyboardFocusHere(-1);
        end
    end
    imgui.End();
    imgui.PopStyleColor(1);
end

-- ---------------------------------------------------------------- the game
local function resetSlots()
    leave();
    S.slots, S.group, S.name, S.readyAt, S.pending, S.attempts = {}, nil, nil, nil, nil, 0;
    S.downAt, S.warned = nil, nil;
end
-- The game's own Linkshell menu: hands the others' lines to altonalink.dll, which adds them to this world's list.
local function gameMenu(t)
    local id, rows = 0, {};
    if S.settings.menu and S.active and S.group and S.group > 0 and link.state == 'on' then
        id = S.group;
        for _, raw in ipairs(link.roster) do
            local name = type(raw) == 'table' and type(raw[1]) == 'string' and raw[1]:match('^%a+$');
            if name and name ~= link.me then
                for i = 2, 9 do
                    local n = tonumber(raw[i]);
                    if not n then break; end                -- hidden, or an older add-on: only the name
                    name = name .. (',%d'):format(n);
                end
                rows[#rows + 1] = name;
            end
        end
    end
    rows = table.concat(rows, '\n');
    if rows == S.menuRows and id == S.menuId and t < S.menuAt then return; end
    S.menuRows, S.menuId, S.menuAt = rows, id, t + 2;
    S.menuOn = net.menu(id, rows);
end
-- Forever's private add-on channel: runs a server command without a chat line
local function request(action)
    note('asked the world (' .. action .. ')');
    local text = '!altonashell ' .. action;
    local size = math.ceil((8 + #text + 1) / 4) * 4;
    local bytes = { 0xF0, 1 + size / 2, 0, 0, 1, 0, 0, 0 };
    for i = 9, size do bytes[i] = text:byte(i - 8) or 0; end
    local pm = AshitaCore:GetPacketManager();
    if not pcall(pm.AddOutgoingPacket, pm, 0x1F0, bytes) then pcall(pm.AddOutgoingPacket, pm, 0x1F0, size, bytes); end
end

ashita.events.register('packet_in', 'altonashell_packet_in', function (e)
    if e.blocked or e.injected or type(e.data) ~= 'string' then return; end
    local data = e.data;
    if e.id == 0x00B or e.id == 0x00A then              -- leaving a zone, entering one
        resetSlots();
        S.zoning, S.zoneAt = e.id == 0x00B, now();
        if S.zoning and data:byte(5) ~= 2 then S.login, S.home = nil, nil; end
        note(S.zoning and 'left a zone' or 'entered a zone');
    elseif e.id == 0x0E0 then                           -- which bag slot each linkshell slot wears
        local slot, index, bag = data:byte(5, 7);
        if slot == 1 or slot == 2 then
            if slot == S.pending then S.pending = nil; end
            S.slots[slot] = index ~= 0 and { bag, index } or nil;
            if slot == S.home and index == 0 then     -- taken off, or a hiccup: ask before believing it
                note('the world took the pearl off slot ' .. slot);
                S.readyAt, S.attempts = now() + 1, 0;
            end
        end
    elseif e.id == 0x017 and data:byte(5) == 6 then     -- the server module's answer
        local slot, index, id, bag = (data:sub(24):match('^[^%z]*')):match('^altonaslot:([012])|(%d+)|(%d+)|?(%d*)$');
        if not slot then return; end
        e.blocked = true;
        if not S.name or data:sub(9, 23):match('^[^%z]*') ~= S.name or S.zoning then return; end
        S.login, S.readyAt, S.attempts, S.group, S.slots = S.name, nil, 0, tonumber(id), {};
        note(('the world answered: slot %s, bag %s'):format(slot, bag ~= '' and bag or '0'));
        if slot ~= '0' and tonumber(slot) ~= S.pending then
            S.slots[tonumber(slot)] = { tonumber(bag) or 0, tonumber(index) };
            S.home = S.group ~= 0 and tonumber(slot) or nil;
        elseif slot == '0' and S.home then
            S.home = nil;
            tell('Your ' .. NAME .. ' pearl is no longer equipped, so you have left the shell. Equip it again to come back.');
        end
    end
end);

-- My own /l or /l2 with the AltonaShell pearl goes to the shell instead of this world. Every other linkshell is left alone.
ashita.events.register('packet_out', 'altonashell_packet_out', function (e)
    if e.blocked or type(e.data) ~= 'string' then return; end
    if e.id == 0x0C4 then                               -- putting a pearl on or off
        local target = e.data:byte(28);
        if target == S.active or target == equipped() then
            S.pending, S.checkAt = target, now() + 3;
            leave();
        end
        if target == S.home then S.home = nil; end
        if target == 1 or target == 2 then S.slots[target] = nil; else S.slots, S.readyAt, S.attempts = {}, now() + 1, 0; end
        return;
    end
    if e.injected or e.id ~= 0x0B5 then return; end
    local kind = e.data:byte(5);
    local slot = kind == 5 and 1 or kind == 27 and 2;
    if not slot then return; end
    local ready = slot == equipped();
    if not ready then
        local ok, there = pcall(look, S.slots[slot]);
        if slot ~= S.home or ok and there == 'other' then return; end
    end
    local data = e.data_modified or e.data;
    if type(data) ~= 'string' or data:byte(5) ~= kind then return; end
    local line = data:sub(7, 134):match('^[^%z]*');
    if line:match('^%s*[!#]') then return; end          -- a server command, not talk
    e.blocked = true;
    if ready then return say(line, true); end
    -- Our pearl, but not confirmed yet. Without this the line would go to this world's own empty linkshell and look sent.
    tell('Your line was not sent: still reconnecting. Try again in a moment, or type /altona pearl.');
    S.readyAt = S.readyAt or now();
end);

ashita.events.register('load', 'altonashell_load', function ()
    loadSettings();
    local ok;
    ok, net = pcall(function () return require('altona_net')(((addon.path .. '/altonalink.dll'):gsub('[\\/]+', '\\'))); end);
    if not ok then return tell('altonalink.dll could not be loaded. Reinstall AltonaShell from the Mods page.'); end
    local key = (readFile('key.txt') or ''):match('^%x+');
    if not key or #key ~= 32 then
        key = net.key();
        if not key or not writeFile('key.txt', key .. '\n') then return tell('Could not save your key in config/addons/altonashell.'); end
    end
    local url = (readFile('server.txt') or ''):match('^%s*(%S+)') or URL;
    link = require('altona_link')(net, url, key:lower(), on);
end);
ashita.events.register('unload', 'altonashell_unload', function () leave(); if link then net.menu(0, ''); end end);

ashita.events.register('d3d_present', 'altonashell_present', function ()
    if not link then return; end
    local t = now();
    if S.zoning then                                    -- a missed "entered a zone" must not keep us quiet for good
        if t - S.zoneAt < 20 or not myName() then return; end
        S.zoning = false;
        note('zone ended without a sign');
    end
    if t - S.lastTick >= 0.25 then
        S.lastTick = t;
        local name = myName();
        if name ~= S.name then
            if S.name then resetSlots(); end
            S.name, S.readyAt, S.attempts = name, t + 2.6, 0;
            if name and S.login and S.login ~= name then S.home = nil; end
        end
        if S.pending and t >= S.checkAt then            -- the change was refused: ask what I really wear
            S.pending, S.readyAt, S.attempts = nil, t, 0;
        end
        if name and S.readyAt and t >= S.readyAt then
            -- The world throws away an add-on's request within 0.2 s of another add-on's, and Stinkshell asks after 2, 7 and 12 s:
            -- so not at those times. A world that has answered before gets asked until it does. One that never has may not be an
            -- Altonis world: three tries, then once a minute.
            S.attempts = S.attempts + 1;
            S.readyAt = t + (S.attempts < 3 and 3 or S.login == name and 9.3 or 60);
            request(S.login == name and 'sync' or 'login');
        end
        local slot = equipped();
        if slot then
            S.active, S.home, S.downAt, S.warned = slot, slot, nil, nil;
            if t >= S.infoAt or link.state == 'off' then S.infoAt = t + 2; link.info(myInfo()); end
            link.start(name, t);
            link.tick(t);
        elseif S.active then                            -- not a zone and not taken off by the player
            note('lost the pearl in slot ' .. S.active);
            leave();
            S.readyAt, S.attempts = S.readyAt or t, 0;
        end
        if S.home and name and not slot then
            S.downAt = S.downAt or t;
            if t - S.downAt >= 20 and not S.warned then
                S.warned = true;
                tell('Not connected: this world has not confirmed your pearl yet. Still trying. Lines you type there are not sent.');
            end
        end
    end
    gameMenu(t);
    if S.active then render(S.active); end
end);

local COMMANDS = {};
function COMMANDS.join(rest)
    if not needPearl() then return; end
    if not rest:match('%w') then return tell('Type /altona join CODE. Ask for a code in the Altonis Discord.'); end
    if not link.join(rest, now()) then tell(link.state == 'on' and 'You are already in.' or 'Not ready for a code yet. Try again in a moment.'); end
end
function COMMANDS.say(rest) if needPearl() then say(rest); end end
function COMMANDS.who() if needPearl() then say('/who'); end end
function COMMANDS.members() if needPearl() then S.open[1], S.page = true, 'members'; end end
function COMMANDS.pearl() if myName() then request('pearl'); else tell('Log in to a character first.'); end end
function COMMANDS.status()
    local t, slot = now(), equipped();
    tell(('%s %s. Pearl: %s. Chat server: %s.'):format(NAME, addon.version,
        slot and 'Linkshell ' .. slot or S.home and 'waiting for this world, Linkshell ' .. S.home or 'not equipped',
        ({ on = 'connected', code = 'needs a join code', hello = 'connecting', retry = 'trying again', off = 'off', banned = 'banned' })[link.state] or link.state));
    local calls, lists, more, odd = net.menuState();
    tell(('Linkshell menu: %s. The game asked %d times, %d lists filled, %d players added last time, %d passed on as they were.'):format(
        not S.settings.menu and 'off' or S.menuOn and 'ready' or S.menuRows ~= '' and 'not possible in this game version' or 'nobody to add', calls, lists, more, odd));
    for _, e in ipairs(S.events) do tell(('  %d s ago: %s'):format(t - e.at, e.text)); end
end
function COMMANDS.ignore(rest)
    local name = rest:match('^<?(%w+)>?$');
    if not name then
        local names = ignoreNames();
        return tell(#names > 0 and ('Ignored: ' .. table.concat(names, ', ') .. '.') or 'Nobody is on your ignore list.');
    end
    S.ignore[name:lower()] = name;
    saveSettings();
    tell(name .. "'s lines no longer reach you.");
end
function COMMANDS.unignore(rest)
    local name = rest:match('^<?(%w+)>?$') or '';
    if not S.ignore[name:lower()] then return tell((name ~= '' and name or 'That name') .. ' is not on your ignore list.'); end
    S.ignore[name:lower()] = nil;
    saveSettings();
    tell(name .. ' is off your ignore list.');
end
for key, what in pairs({ log = 'Shell lines in your chat log: ', joins = 'Joins and leaves in your chat log: ',
    share = 'Your job, level and zone on the member list: ', menu = 'Everyone on the shell in the game\'s Linkshell menu: ' }) do
    COMMANDS[key] = function (rest)
        if rest == 'on' or rest == 'off' then S.settings[key] = rest == 'on'; else S.settings[key] = not S.settings[key]; end
        saveSettings();
        S.infoAt = 0;
        tell(what .. (S.settings[key] and 'on.' or 'off.'));
    end
end
ashita.events.register('command', 'altonashell_command', function (e)
    if e.blocked then return; end
    local word, rest = e.command:match('^(/%a+)%s*(.-)%s*$');
    word = word and word:lower();
    if word ~= '/altona' and word ~= '/altonashell' then return; end
    e.blocked = true;
    if not link then return tell('AltonaShell did not start.'); end
    local sub, more = rest:match('^(%a*)%s*(.*)$');
    if sub == '' then
        if needPearl() then S.open[1] = not S.open[1]; end
    elseif COMMANDS[sub:lower()] then
        COMMANDS[sub:lower()](more);
    else
        tell('Commands: /altona, join CODE, say TEXT, who, members, menu on|off, share on|off, pearl, ignore Name, unignore Name, log on|off, joins on|off, status');
    end
end);
