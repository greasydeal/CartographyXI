--[[
* Loads a map image from one of the game's DAT files into a Direct3D texture.
--]]

local ffi = require 'ffi';
local bit = require 'bit';
local d3d8 = require 'd3d8';
local C = ffi.C;

local mapimage = {};

-- Offsets into a map DAT. The image header is 44 bytes and starts at 0x41.
local HEADER = 0x41;
local PIXELS = HEADER + 44;
local MAX_SIZE = 4096;

local BITMAP = 0x0A;
local DXT = {
    [0x44585431] = { format = 'D3DFMT_DXT1', block = 8 },
    [0x44585432] = { format = 'D3DFMT_DXT2', block = 16, explicit = true },
    [0x44585433] = { format = 'D3DFMT_DXT3', block = 16, explicit = true },
    [0x44585434] = { format = 'D3DFMT_DXT4', block = 16 },
    [0x44585435] = { format = 'D3DFMT_DXT5', block = 16 },
};

local function u16(s, o)
    local a, b = s:byte(o + 1, o + 2);
    return a + b * 0x100;
end

local function u32(s, o)
    return u16(s, o) + u16(s, o + 2) * 0x10000;
end

---Reads the image header and checks that the file holds all of the pixels it promises.
function mapimage.parse(data)
    if (#data < PIXELS) then
        return nil, 'the file is too short';
    end

    local h = {
        width = u32(data, HEADER + 4),
        height = u32(data, HEADER + 8),
        bits = u16(data, HEADER + 14),
        type = u32(data, HEADER + 40),
    };
    if (h.width == 0 or h.height == 0 or h.width > MAX_SIZE or h.height > MAX_SIZE) then
        return nil, 'the image size is not valid';
    end

    local dxt = DXT[h.type];
    if (dxt ~= nil) then
        h.dxt = dxt;
        h.offset = PIXELS + 8;
        h.row_bytes = math.ceil(h.width / 4) * dxt.block;
        h.rows = math.ceil(h.height / 4);
    elseif (h.type == BITMAP and (h.bits == 8 or h.bits == 16 or h.bits == 24 or h.bits == 32)) then
        h.offset = PIXELS + (h.bits == 8 and 1024 or 0);
        h.row_bytes = h.width * h.bits / 8;
        h.rows = h.height;
    else
        return nil, ('the image type is not supported (0x%08X, %d bits)'):format(h.type, h.bits);
    end

    if (#data < h.offset + h.row_bytes * h.rows) then
        return nil, 'the image is cut short';
    end
    return h;
end

---Writes the image into a locked texture. Bitmaps are stored bottom row first and become 32-bit BGRA.
---Every pixel is made solid: the game stores full opacity as half of what Direct3D expects (128 of 255), so
---the map would show through at 100% opacity.
function mapimage.copy(data, h, dest, pitch)
    local bytes = ffi.cast('const uint8_t*', data);
    local src = bytes + h.offset;
    dest = ffi.cast('uint8_t*', dest);

    if (h.dxt ~= nil) then
        for row = 0, h.rows - 1 do
            local d = dest + row * pitch;
            ffi.copy(d, src + row * h.row_bytes, h.row_bytes);
            -- 16-byte blocks hold their transparency in the first 8 bytes.
            if (h.dxt.block == 16) then
                for block = 0, h.row_bytes - 16, 16 do
                    if (h.dxt.explicit) then
                        ffi.fill(d + block, 8, 0xFF);
                    else
                        -- Both end points solid, and every pixel using the first one.
                        ffi.fill(d + block, 2, 0xFF);
                        ffi.fill(d + block + 2, 6, 0);
                    end
                end
            end
        end
        return;
    end

    local palette = bytes + PIXELS;
    for y = 0, h.height - 1 do
        local s = src + (h.height - 1 - y) * h.row_bytes;
        local d = dest + y * pitch;
        for x = 0, h.width - 1 do
            local b, g, r;
            if (h.bits == 8) then
                local p = palette + s[x] * 4;
                b, g, r = p[0], p[1], p[2];
            elseif (h.bits == 16) then
                local v = s[x * 2] + s[x * 2 + 1] * 256;
                b = bit.band(v, 0x1F) * 255 / 31;
                g = bit.band(bit.rshift(v, 5), 0x3F) * 255 / 63;
                r = bit.rshift(v, 11) * 255 / 31;
            elseif (h.bits == 24) then
                b, g, r = s[x * 3], s[x * 3 + 1], s[x * 3 + 2];
            else
                b, g, r = s[x * 4], s[x * 4 + 1], s[x * 4 + 2];
            end
            d[x * 4], d[x * 4 + 1], d[x * 4 + 2], d[x * 4 + 3] = b, g, r, 255;
        end
    end
end

---Loads a DAT by its file id. Returns { texture, id }, or nil and a message. Free it with mapimage.release.
function mapimage.load(dat)
    -- The path can come back padded with null characters, which would cut messages short.
    local path = (AshitaCore:GetResourceManager():GetFilePath(dat) or ''):match('^%Z*');
    if (path == '') then
        return nil, ('The game has no file for map %d.'):format(dat);
    end

    local file = io.open(path, 'rb');
    if (file == nil) then
        return nil, ('Could not open %s'):format(path);
    end
    local data = file:read('*a');
    file:close();

    local h, err = mapimage.parse(data);
    if (h == nil) then
        return nil, ('Could not read %s: %s.'):format(path, err);
    end

    local format = h.dxt ~= nil and C[h.dxt.format] or C.D3DFMT_A8R8G8B8;
    local result, texture = d3d8.get_device():CreateTexture(h.width, h.height, 1, 0, format, C.D3DPOOL_MANAGED);
    if (result ~= C.S_OK or texture == nil) then
        return nil, 'Could not create a texture for the map.';
    end

    local locked, rect = texture:LockRect(0, nil, 0);
    if (locked ~= C.S_OK or rect == nil or rect.pBits == nil) then
        texture:Release();
        return nil, 'Could not write to the map texture.';
    end
    mapimage.copy(data, h, rect.pBits, rect.Pitch);
    texture:UnlockRect(0);

    return { texture = texture, id = tonumber(ffi.cast('uint32_t', texture)) };
end

function mapimage.release(image)
    if (image ~= nil and image.texture ~= nil) then
        image.texture:Release();
        image.texture = nil;
    end
end

return mapimage;
