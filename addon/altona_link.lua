--[[ AltonaShell's conversation with the chat server. Knows nothing about the game: the add-on tells it who is wearing the
pearl and it hands back lines, people and problems. The waiting is done by altonalink.dll (net). GPLv3. ]]
local json = require('json');

return function (net, url, key, on)
    local L = { state = 'off', people = {}, roster = {}, me = nil };
    local name, code, cursor, epoch, retryAt, wait = nil, nil, 0, nil, 0, 2;
    local said, turn, waiting = {}, 0, {};           -- turn: answers from before a leave or rejoin are thrown away
    local told = nil;
    local heard = 0;                                 -- when the chat server last answered
    local info, sent, rv = nil, nil, 0;              -- my job, level, race... (nil = hidden), and the list's version
    local function key8(t) return t and table.concat(t, ',') or ''; end

    local function send(lane, kind, body)
        turn = turn + 1;
        body.name = name;
        if net.send(lane, turn, '/' .. kind, json.encode(body)) then
            waiting[turn] = { kind = kind, code = body.code };
            return true;
        end
        return false;
    end
    local function problem(text)
        if told ~= text then told = text; on.system(text); end
    end
    local function hello()
        L.state, heard = 'hello', L.now;
        sent, rv = key8(info), 0;
        if not send(1, 'hello', { code = code, info = info }) then L.state, retryAt = 'retry', L.now + wait; end
    end
    local function poll() if not send(0, 'poll', { since = cursor, rv = rv }) then L.state, retryAt = 'retry', L.now + wait; end end
    local function lost(text)
        L.state, L.people, L.roster = 'retry', {}, {};
        problem(text);
        retryAt = L.now + wait;
        wait = math.min(60, wait * 2);
    end

    local function answer(job, status, text)
        local ok, a = pcall(json.decode, text);
        if status == 0 or not ok or type(a) ~= 'table' or (status ~= 200 and type(a.error) ~= 'string') then
            if job.kind == 'say' then on.system('Your line could not be sent (no connection).'); end
            if job.kind ~= 'leave' and job.kind ~= 'info' and L.state ~= 'retry' then
                lost(status == 0 and text == 'certificate' and "AltonaShell's secure connection could not be verified. Not connecting."
                     or "AltonaShell can't be reached right now. Trying again...");
            end
            return;
        end
        if job.kind == 'leave' or job.kind == 'info' then return; end
        if status ~= 200 then return lost(tostring(a.error)); end
        if a.banned then L.state, L.people = 'banned', {}; return problem(a.error); end
        if job.kind == 'say' then
            if a.error then on.system(tostring(a.error)); end
            return;
        end
        if job.kind == 'hello' then
            if a.need == 'code' then
                if code and code ~= job.code then return hello(); end      -- typed while we were still asking
                L.state, code = 'code', nil;
                return on.system(a.error .. ' Type /altona join CODE. Ask for a code in the Altonis Discord.');
            end
            if type(a.screen) ~= 'string' then return lost('AltonaShell gave an answer I did not understand.'); end
            code = nil;
            local start = tonumber(a.seq) or 0;
            if a.epoch ~= epoch then epoch, cursor = a.epoch, start; else cursor = math.max(cursor, start); end
            L.me, L.state, wait, told = a.screen, 'on', 2, nil;
            on.joined(a.screen);
            return poll();
        end
        -- poll
        if a.gone then return hello(); end
        if a.error then return lost(tostring(a.error)); end
        if type(a.people) == 'table' then L.people = a.people; end
        if type(a.roster) == 'table' and tonumber(a.rv) then L.roster, rv = a.roster, tonumber(a.rv); end
        local fresh = {};
        for _, line in ipairs(type(a.lines) == 'table' and a.lines or {}) do
            if type(line) == 'table' and (tonumber(line.seq) or 0) > cursor then
                cursor = tonumber(line.seq);
                table.insert(fresh, { kind = tostring(line.kind), screen = tostring(line.screen), text = tostring(line.text) });
            end
        end
        if #fresh > 0 then on.lines(fresh); end
        poll();
    end

    function L.start(who, now)
        if name == who then return; end
        L.now = now;
        if name then L.stop(); end
        if not net.open(url, key) then L.state = 'broken'; return problem('AltonaShell could not start its connection.'); end
        name, wait, told, waiting = who, 2, nil, {};
        hello();
    end
    function L.stop()
        if not name then return; end
        local there = L.state == 'on';
        net.close();                                  -- drops the long poll at once
        waiting = {};
        if there and net.open(url, key) then send(1, 'leave', {}); end
        name, L.state, L.me, L.people, L.roster, waiting = nil, 'off', nil, {}, {}, {};
    end
    function L.join(c, now)
        L.now = now;
        if not name or L.state == 'on' or L.state == 'banned' then return false; end
        code = c;
        if L.state == 'code' then hello(); end          -- otherwise it goes along with the next try
        return true;
    end
    function L.info(mine)                               -- called often; only a change is sent
        info = mine;
        if L.state == 'on' and key8(info) ~= sent and send(1, 'info', { info = info }) then sent = key8(info); end
    end
    function L.say(text) return L.state == 'on' and send(1, 'say', { text = text }); end
    function L.tick(now)
        L.now = now;
        for _ = 1, 8 do
            local tag, status, text = net.next();
            if not tag then break; end
            local job = waiting[tag];
            waiting[tag] = nil;
            if job then heard = now; end
            if job and name then answer(job, status, text); end
        end
        -- Every question ends within 40 s, answered or not. If nothing has for much longer, the connection is stuck: start it again.
        if name and (L.state == 'on' or L.state == 'hello') and now - heard > 90 then
            net.close();
            waiting = {};
            net.open(url, key);
            lost('AltonaShell stopped answering. Trying again...');
        end
        if name and L.state == 'retry' and now >= retryAt then hello(); end
    end
    return L;
end
