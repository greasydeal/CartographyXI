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

---Returns the party and alliance members the game has positions for: { name, alliance, x, y, z }.
---The game only knows where members are while they are close enough to be loaded.
function mapdata.members(zone)
    local mm = AshitaCore:GetMemoryManager();
    local party, entity = mm:GetParty(), mm:GetEntity();
    local result = {};
    for i = 1, LAST_MEMBER do
        if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberZone(i) == zone) then
            local target = party:GetMemberTargetIndex(i);
            -- A member who is out of range leaves old data behind, possibly of someone else.
            if (target ~= 0 and entity:GetRawEntity(target) ~= nil
                and entity:GetServerId(target) == party:GetMemberServerId(i)
                and bit.band(entity:GetRenderFlags0(target), RENDERED) ~= 0) then
                table.insert(result, {
                    name = party:GetMemberName(i),
                    alliance = i >= PARTY_SIZE,
                    x = entity:GetLocalPositionX(target),
                    y = entity:GetLocalPositionY(target),
                    z = entity:GetLocalPositionZ(target),
                });
            end
        end
    end
    return result;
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

local function build_index()
    local mem = ashita.memory;
    index = {};
    for i = 0, ENTRY_LIMIT - 1 do
        local base = table_ptr + i * ENTRY_SIZE;
        local zone = mem.read_uint16(base);
        if (zone > 0 and zone < MAX_ZONE) then
            local floor = mem.read_uint8(base + 2);
            local key = zone * 256 + floor;
            local scale = s8(mem.read_uint8(base + 5));
            local dat_base = DAT_BASE[bit.band(mem.read_uint8(base + 4), 0x0F)];
            if (index[key] == nil and scale ~= 0 and dat_base ~= nil) then
                index[key] = {
                    zone = zone,
                    floor = floor,
                    scale = scale,
                    dat = dat_base + mem.read_uint16(base + 8),
                    offset_x = s16(mem.read_uint16(base + 10)),
                    offset_y = s16(mem.read_uint16(base + 12)),
                };
            end
        end
    end
end

---Returns the map entry for a zone and floor, or nil if the game has no map for it.
function mapdata.entry(zone, floor)
    if (table_ptr == 0 or floor < 0 or floor > 255) then
        return nil;
    end
    if (index == nil) then
        build_index();
    end
    return index[zone * 256 + floor];
end

---Returns every map the game has, ordered by zone and floor.
function mapdata.list()
    if (table_ptr == 0) then
        return {};
    end
    if (index == nil) then
        build_index();
    end
    local result = {};
    for _, entry in pairs(index) do
        table.insert(result, entry);
    end
    table.sort(result, function (a, b) return a.zone * 256 + a.floor < b.zone * 256 + b.floor; end);
    return result;
end

return mapdata;
