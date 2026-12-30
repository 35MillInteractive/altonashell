-----------------------------------
-- AltonaShell (Kingdom of Altonis): gives the add-on's player this world's pearl white AltonaShell linkpearl.
-- No automatic equip, network requests or changes to player trades here.
-- Adapted 2026-12-24 from Stinkshell of XI: Forever Offline (GPLv3, modules/custom/late/stinkshell.lua). GPLv3 as well.
-----------------------------------
require('modules/module_utils')
-----------------------------------
-- Command-only module, as in Forever's stinkshell.lua.

local NAME       = 'AltonaShell'
local WORLD_ID   = '[Altona]LS'
local PEARL      = 0xFEFF -- A, B, G, R: white with a warm pearl tint
local GROUP_KEY  = 0x4153 -- distinguishes this pearl from ordinary white pearls in the add-on
local PEARL_RANK = 3      -- LSTYPE_LINKPEARL, including for GMs
local NOTICE     = xi.msg.channel.SYSTEM_3
local PUBLIC     = 'AltonaShell reaches Altonis players in every world over the internet. Do not share private details on it.'

local function matches(item, id)
    if not item or item:getID() ~= xi.item.LINKPEARL or id <= 0 then
        return false
    end

    local ex = item:getExData()
    local c  = ex and ex.color
    return c and ex.groupId == id and ex.name == NAME and ex.groupKey == GROUP_KEY and ex.flag == PEARL_RANK and
        c.r == 15 and c.g == 15 and c.b == 14 and c.a == 15
end

local function request(player, action)
    local id = GetServerVariable(WORLD_ID)
    if id > 0 then
        for link, slot in ipairs({ xi.slot.LINK1, xi.slot.LINK2 }) do
            local item = player:getEquippedItem(slot)
            if matches(item, id) then -- worn from the inventory, a satchel, a sack or a case: all the same
                if action == 'pearl' then
                    player:printToPlayer(string.format('AltonaShell is already equipped in Linkshell %d.', link), NOTICE)
                    player:printToPlayer(PUBLIC, NOTICE)
                end

                return id, link, item:getSlotID(), item:getLocationID()
            end
        end

        -- Visitors leave pearls behind when travelling. Check actual items in
        -- this world so that a genuinely lost pearl can be replaced.
        for bag = xi.inv.INVENTORY, xi.inv.RECYCLE_BIN do
            for _, item in ipairs(player:getItems(bag)) do
                if matches(item, id) then
                    if action == 'pearl' then
                        player:printToPlayer(PUBLIC, NOTICE)
                    end

                    if action ~= 'sync' then
                        if bag == xi.inv.RECYCLE_BIN then
                            player:printToPlayer('Recover your AltonaShell pearl from the Recycle Bin.', NOTICE)
                        elseif bag ~= xi.inv.INVENTORY then
                            player:printToPlayer('Your AltonaShell pearl is in storage. Move it back to your inventory to equip it.', NOTICE)
                        elseif action == 'pearl' then
                            player:printToPlayer('You already have an AltonaShell pearl. Equip it in Linkshell 1 or 2.', NOTICE)
                        end
                    end

                    return id
                end
            end
        end
    end

    if action == 'sync' then
        return 0
    end

    if id < 0 then
        player:printToPlayer('Invalid AltonaShell ID. Ask the world host for help.', NOTICE)
        return 0
    end

    if player:getFreeSlotsCount() < 1 then
        player:printToPlayer('Free an inventory slot, then try !altonashell again.', NOTICE)
        return 0
    end

    if id == 0 then
        -- Only a freshly registered shell may become this world's relay. Never
        -- join an existing private linkshell just because its name matches.
        id = BotMakeLinkshell and BotMakeLinkshell(NAME, PEARL) or 0
        if id <= 0 then
            player:printToPlayer('Could not create AltonaShell. The name may be taken. Ask the world host for help.', NOTICE)
            return 0
        end

        SetServerVariable(WORLD_ID, id)
        if GetServerVariable(WORLD_ID) ~= id then
            player:printToPlayer('Could not save the AltonaShell ID. Ask the world host for help.', NOTICE)
            return 0
        end
    end

    -- The standard addLinkpearl helper grants a pearlsack to GMs and looks up
    -- the shell by name. Give an ordinary marked pearl by world ID instead.
    local pearl = player:addItem({
        id     = xi.item.LINKPEARL,
        exdata =
        {
            groupId  = id,
            groupKey = GROUP_KEY,
            flag     = PEARL_RANK,
            name     = NAME,
            color    = { r = 15, g = 15, b = 14, a = 15 },
        },
    })

    if not matches(pearl, id) then
        player:printToPlayer('Could not add the pearl. Finish any open trade and try !altonashell again.', NOTICE)
        return 0
    end

    player:printToPlayer(PUBLIC, NOTICE)
    player:printToPlayer('Equip the pearl white AltonaShell pearl in Linkshell 1 (/l) or Linkshell 2 (/l2). Unequip it to stop using that slot for AltonaShell.', NOTICE)
    return id
end

local command = {}
command.cmdprops = { permission = 0, parameters = 's' }

command.onTrigger = function(player, action)
    if BotIsBot and BotIsBot(player:getID()) then
        return
    end

    action = string.lower(action or '')
    if action == '' then
        action = 'pearl'
    end

    if action ~= 'pearl' and action ~= 'sync' and action ~= 'login' then
        player:printToPlayer('Use !altonashell to request a pearl white AltonaShell linkpearl.', NOTICE)
        return
    end

    -- An unequipped pearl still pins the world ID for later equipment packets.
    -- Sync is read-only. Only the requesting character receives this reply.
    -- The bag is added only when it is not the inventory: add-ons before 0.3.2 do not know it.
    local id, link, index, bag = request(player, action)
    local place = (bag or 0) > 0 and string.format('|%d', bag) or ''
    player:printToPlayer(string.format('altonaslot:%d|%d|%d', link or 0, index or 0, id) .. place, xi.msg.channel.SYSTEM_1)
end

xi.module.registerCommand('altonashell', command)
