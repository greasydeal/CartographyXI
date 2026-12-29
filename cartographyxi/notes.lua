--[[
* Stores what the player writes on each map: markers, and the notepad text.
*
* Each map has its own files, kept apart from the settings so that resetting those never deletes notes.
* The notepad is a plain text file. The markers file has one marker per line, with tabs between:
* x, y (in map units), shape, color (RRGGBB), 1 to show the note on the map or 0 to hide it, note.
--]]

local notes = {};

local function folder(kind)
    return ('%s/config/addons/cartographyxi/%s'):format(AshitaCore:GetInstallPath(), kind);
end

local function read(kind, id)
    local file = io.open(('%s/%s.txt'):format(folder(kind), id), 'r');
    if (file == nil) then
        return '';
    end
    local text = file:read('*a');
    file:close();
    return text or '';
end

---Returns true, or false and a message.
local function write(kind, id, text)
    local dir = folder(kind);
    local path = ('%s/%s.txt'):format(dir, id);
    if (not ashita.fs.exists(dir)) then
        ashita.fs.create_dir(dir);
    end
    local file, err = io.open(path, 'w');
    if (file == nil) then
        return false, ('Could not save your notes. (%s)'):format(err);
    end
    local ok = file:write(text);
    ok = file:close() and ok;
    if (not ok) then
        return false, ('Could not save your notes. (%s)'):format(path);
    end
    return true;
end

function notes.load_text(id)
    return read('notepad', id);
end

function notes.save_text(id, text)
    return write('notepad', id, text);
end

function notes.load_markers(id)
    local markers = {};
    for line in read('markers', id):gmatch('[^\r\n]+') do
        local x, y, shape, r, g, b, show, note = line:match('^(%S+)\t(%S+)\t(%a+)\t(%x%x)(%x%x)(%x%x)\t([01])\t(.*)$');
        x, y = tonumber(x), tonumber(y);
        if (x ~= nil and y ~= nil) then
            table.insert(markers, {
                x = x,
                y = y,
                shape = shape,
                color = { tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255, 1 },
                show = show == '1',
                note = note,
            });
        end
    end
    return markers;
end

function notes.save_markers(id, markers)
    local function byte(v)
        return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5);
    end
    local lines = {};
    for _, m in ipairs(markers) do
        local note = m.note:gsub('%c', ' ');
        table.insert(lines, ('%.2f\t%.2f\t%s\t%02X%02X%02X\t%d\t%s\n'):format(
            m.x, m.y, m.shape, byte(m.color[1]), byte(m.color[2]), byte(m.color[3]), m.show and 1 or 0, note));
    end
    return write('markers', id, table.concat(lines));
end

return notes;
