--[[
* Reads the player's position and the game's own table of maps. Read-only: nothing is written to the game.
--]]

local ffi = require 'ffi';
local bit = require 'bit';

ffi.cdef[[
    typedef int32_t (__thiscall* cxi_get_floor_f)(void* self, float x, float height, float y);
]];

local mapdata = {};

local MODULE = 'FFXiMain.dll';
local ENTRY_SIZE = 14;
-- The table does not store its length, so scan past its end and match on zone id.
local ENTRY_LIMIT = 3000;
local MAX_ZONE = 1000;
-- Member 0 is the player, 1 to 5 their party, and 6 to 17 the rest of the alliance.
local PARTY_SIZE, LAST_MEMBER = 6, 17;
local RENDERED = 0x200;

-- DAT file id bases, chosen by the low four bits of an entry's flags.
local DAT_BASE = { [0] = 5312, [1] = 53295, [2] = 54295 };

local table_ptr = 0;
local floor_func = nil;
local floor_self_ptr = 0;
local index = nil;
local maps_of = {}; -- The different maps of each zone, in order.

local function s8(v) return v >= 0x80 and v - 0x100 or v; end
local function s16(v) return v >= 0x8000 and v - 0x10000 or v; end

---Finds the game's map table and floor lookup. Returns false and a message if a game update moved them.
function mapdata.init()
    local mem = ashita.memory;
    local tbl = mem.find(MODULE, 0, '8A0D????????5333C05684C95774??8A5424188B7424148B7C2410B9', 0x1C, 0);
    local func = mem.find(MODULE, 0, '8B542408568D4424108BF18B4C2410508B44240C', 0, 0);
    local self = mem.find(MODULE, 0, '8B7424148B4424108B7C240C8B0D', 0x0E, 0);
    if (tbl == 0 or func == 0 or self == 0) then
        return false, 'Could not find the map data in the game. A game update may have moved it.';
    end

    table_ptr = mem.read_uint32(tbl);
    floor_self_ptr = mem.read_uint32(self);
    if (table_ptr == 0 or floor_self_ptr == 0) then
        return false, 'The map data in the game is empty.';
    end

    floor_func = ffi.cast('cxi_get_floor_f', func);
    return true;
end

---Returns { zone, x, y, z, yaw }, or nil while zoning or logged out. `z` is height.
function mapdata.player()
    local mm = AshitaCore:GetMemoryManager();
    local player, party, entity = mm:GetPlayer(), mm:GetParty(), mm:GetEntity();
    if (player == nil or party == nil or entity == nil or player:GetIsZoning() ~= 0) then
        return nil;
    end

    local zone = party:GetMemberZone(0);
    local target = party:GetMemberTargetIndex(0);
    if (zone == 0 or target == 0 or GetPlayerEntity() == nil) then
        return nil;
    end

    return {
        zone = zone,
        x = entity:GetLocalPositionX(target),
        y = entity:GetLocalPositionY(target),
        z = entity:GetLocalPositionZ(target),
        yaw = entity:GetLocalPositionYaw(target),
    };
end

-- Where the server last said members are, by their server id.
local reports = {};
-- A report is shown for this long, which allows for a couple of lost replies.
local REPORT_SECONDS = 15;

---Takes the server's answer to a map request: where one member is. `z` is height.
function mapdata.report(id, zone, x, y, z)
    reports[id] = { zone = zone, x = x, y = y, z = z, time = os.clock() };
end

---Returns the active members of the party and alliance in a zone: { index, alliance, target }. `target` is
---their entity while they are close enough for the game to have them loaded, else nil.
local function in_zone(zone)
    local mm = AshitaCore:GetMemoryManager();
    local party, entity = mm:GetParty(), mm:GetEntity();
    local result = {};
    for i = 1, LAST_MEMBER do
        if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberZone(i) == zone) then
            local target = party:GetMemberTargetIndex(i);
            -- A member who is out of range leaves old data behind, possibly of someone else.
            local loaded = target ~= 0 and entity:GetRawEntity(target) ~= nil
                and entity:GetServerId(target) == party:GetMemberServerId(i)
                and bit.band(entity:GetRenderFlags0(target), RENDERED) ~= 0;
            table.insert(result, { index = i, alliance = i >= PARTY_SIZE, target = loaded and target or nil });
        end
    end
    return result;
end

---Returns the party and alliance members there is a position for: { name, alliance, x, y, z }. It comes from
---the game while they are loaded, and otherwise from the server's last report, if that is recent.
function mapdata.members(zone)
    local mm = AshitaCore:GetMemoryManager();
    local party, entity = mm:GetParty(), mm:GetEntity();
    local result = {};
    for _, member in ipairs(in_zone(zone)) do
        local at = nil;
        if (member.target ~= nil) then
            at = {
                x = entity:GetLocalPositionX(member.target),
                y = entity:GetLocalPositionY(member.target),
                z = entity:GetLocalPositionZ(member.target),
            };
        else
            local report = reports[party:GetMemberServerId(member.index)];
            if (report ~= nil and report.zone == zone and os.clock() - report.time <= REPORT_SECONDS) then
                at = report;
            end
        end
        if (at ~= nil) then
            table.insert(result, {
                name = party:GetMemberName(member.index),
                alliance = member.alliance,
                x = at.x, y = at.y, z = at.z,
            });
        end
    end
    return result;
end

---Whether a party or alliance member of interest is in the zone without being loaded, so that only the server
---knows where they are.
function mapdata.distant(zone, party, alliance)
    for _, member in ipairs(in_zone(zone)) do
        local wanted = party;
        if (member.alliance) then
            wanted = alliance;
        end
        if (wanted and member.target == nil) then
            return true;
        end
    end
    return false;
end

---Asks the game which floor a position is on. Returns nil when the zone's map data is not loaded yet.
function mapdata.floor(p)
    if (floor_func == nil) then
        return nil;
    end
    local self = ashita.memory.read_uint32(floor_self_ptr);
    if (self == 0) then
        return nil;
    end
    return floor_func(ffi.cast('void*', self), p.x, p.z, p.y);
end

---Reads one row of the game's table.
local function read_row(i)
    local mem = ashita.memory;
    local base = table_ptr + i * ENTRY_SIZE;
    return {
        zone = mem.read_uint16(base),
        floor = mem.read_uint8(base + 2),
        flags = mem.read_uint8(base + 4),
        scale = s8(mem.read_uint8(base + 5)),
        dat_offset = mem.read_uint16(base + 8),
        offset_x = s16(mem.read_uint16(base + 10)),
        offset_y = s16(mem.read_uint16(base + 12)),
    };
end

local function build_index()
    index = {};
    local floors = {}; -- The entries of each zone, one per floor.
    for i = 0, ENTRY_LIMIT - 1 do
        local row = read_row(i);
        if (row.zone > 0 and row.zone < MAX_ZONE) then
            local key = row.zone * 256 + row.floor;
            local dat_base = DAT_BASE[bit.band(row.flags, 0x0F)];
            if (index[key] == nil and row.scale ~= 0 and dat_base ~= nil) then
                index[key] = {
                    zone = row.zone,
                    floor = row.floor,
                    scale = row.scale,
                    dat = dat_base + row.dat_offset,
                    offset_x = row.offset_x,
                    offset_y = row.offset_y,
                };
                floors[row.zone] = floors[row.zone] or {};
                table.insert(floors[row.zone], index[key]);
            end
        end
    end

    -- The floor numbers are the game's own, with gaps. Some floors also use one and the same map. So the maps of a
    -- zone are the different ones, counted in floor order, and every floor that shares a map leads to it.
    maps_of = {};
    for zone, entries in pairs(floors) do
        table.sort(entries, function (a, b) return a.floor < b.floor; end);
        local maps, seen = {}, {};
        for _, entry in ipairs(entries) do
            local same = ('%d %d %d %d'):format(entry.dat, entry.scale, entry.offset_x, entry.offset_y);
            if (seen[same] == nil) then
                seen[same] = entry;
                table.insert(maps, entry);
                entry.number = #maps;
            end
            index[zone * 256 + entry.floor] = seen[same];
        end
        maps_of[zone] = maps;
    end
end

local function ready()
    if (table_ptr ~= 0 and index == nil) then
        build_index();
    end
    return table_ptr ~= 0;
end

---Returns the map entry for a zone and floor, or nil if the game has no map for it.
function mapdata.entry(zone, floor)
    if (not ready() or floor < 0 or floor > 255) then
        return nil;
    end
    return index[zone * 256 + floor];
end

---Returns the maps of a zone, in order. Empty when it has none.
function mapdata.zone_maps(zone)
    return ready() and maps_of[zone] or {};
end

---Returns every zone that has a map.
function mapdata.zones()
    local result = {};
    if (ready()) then
        for zone in pairs(maps_of) do
            table.insert(result, zone);
        end
        table.sort(result);
    end
    return result;
end

---Returns everything the game's table lists for a zone, including rows that are not shown, to help find out why a
---map is missing.
function mapdata.rows(zone)
    local result = {};
    if (table_ptr ~= 0) then
        for i = 0, ENTRY_LIMIT - 1 do
            local row = read_row(i);
            if (row.zone == zone) then
                table.insert(result, row);
            end
        end
    end
    return result;
end

return mapdata;
