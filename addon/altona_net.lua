--[[ altonalink.dll, made easy to use from Lua. GPLv3. ]]
local ffi = require('ffi');
pcall(ffi.cdef, [[
    int  __cdecl alt_open(const char* url, const char* key);
    int  __cdecl alt_send(int lane, int tag, const char* path, const char* body);
    int  __cdecl alt_next(int* tag, int* status, char* out, int room);
    int  __cdecl alt_key(char* out);
    void __cdecl alt_close(void);
]]);
return function (path)
    local dll = ffi.load(path);
    local tag, status, buf = ffi.new('int[1]'), ffi.new('int[1]'), ffi.new('char[?]', 65537);
    return {
        open  = function (url, key) return dll.alt_open(url, key) == 1; end,
        send  = function (lane, t, p, body) return dll.alt_send(lane, t, p, body) == 1; end,
        close = function () dll.alt_close(); end,
        key   = function () return dll.alt_key(buf) == 1 and ffi.string(buf) or nil; end,
        next  = function ()
            local n = dll.alt_next(tag, status, buf, 65537);
            if n < 0 then return nil; end
            return tag[0], status[0], ffi.string(buf, n);
        end,
    };
end
