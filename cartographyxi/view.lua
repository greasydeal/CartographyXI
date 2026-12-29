--[[
* Pan, zoom and coordinate maths for the map window.
*
* Positions on a map are in "map units": every map is 512 x 512 units, whatever the size of its image.
* The view stores the map point shown at the middle of the window, so resizing keeps that point centred.
--]]

local view = {};

view.MAP_SIZE = 512;
view.MIN_ZOOM = 0.25;
view.MAX_ZOOM = 8.0;
view.ZOOM_STEP = 1.15;

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v));
end

---Returns how many map units one yalm covers. It differs between maps, as they show areas of different sizes.
function view.units_per_yalm(entry)
    return math.abs(entry.scale) / 5;
end

---Converts a world position to map units. `y` is the horizontal north/south axis (north is positive).
function view.world_to_map(entry, x, y)
    local scale = view.units_per_yalm(entry);
    return x * scale - entry.offset_x, -y * scale - entry.offset_y;
end

---@param zoom number|nil Screen pixels per map unit.
function view.new(zoom)
    return {
        x = view.MAP_SIZE / 2,
        y = view.MAP_SIZE / 2,
        zoom = clamp(zoom or 1.5, view.MIN_ZOOM, view.MAX_ZOOM),
        follow = true,
    };
end

function view.center_on(v, x, y)
    v.x = clamp(x, 0, view.MAP_SIZE);
    v.y = clamp(y, 0, view.MAP_SIZE);
end

---Converts map units to screen pixels. `area` is the map's rectangle on screen: { x, y, w, h }.
function view.map_to_screen(v, area, x, y)
    return area.x + area.w / 2 + (x - v.x) * v.zoom, area.y + area.h / 2 + (y - v.y) * v.zoom;
end

function view.screen_to_map(v, area, x, y)
    return v.x + (x - area.x - area.w / 2) / v.zoom, v.y + (y - area.y - area.h / 2) / v.zoom;
end

---Moves the map by a mouse drag, in pixels, and stops following the player.
function view.pan(v, dx, dy)
    if (dx == 0 and dy == 0) then
        return;
    end
    v.follow = false;
    view.center_on(v, v.x - dx / v.zoom, v.y - dy / v.zoom);
end

---Zooms around the middle of the window.
function view.set_zoom(v, zoom)
    v.zoom = clamp(zoom, view.MIN_ZOOM, view.MAX_ZOOM);
end

---Zooms by mouse wheel notches. The map point under the cursor stays put, unless the view follows the player.
function view.zoom_at(v, area, notches, sx, sy)
    local mx, my = view.screen_to_map(v, area, sx, sy);
    view.set_zoom(v, v.zoom * view.ZOOM_STEP ^ notches);
    if (not v.follow) then
        local nx, ny = view.screen_to_map(v, area, sx, sy);
        view.center_on(v, v.x + mx - nx, v.y + my - ny);
    end
end

---Keeps the player in the middle, or centers the map itself while all of it fits in the window.
function view.follow(v, area, x, y)
    local size = view.MAP_SIZE;
    if (size * v.zoom <= math.min(area.w, area.h) + 0.5) then
        x, y = size / 2, size / 2;
    end
    view.center_on(v, x, y);
end

---Shows the whole map in the window. Following stays on, so zooming back in goes to the player.
function view.fit(v, area)
    view.set_zoom(v, math.min(area.w, area.h) / view.MAP_SIZE);
    view.center_on(v, view.MAP_SIZE / 2, view.MAP_SIZE / 2);
end

---Returns the three corners of an arrow at a screen position.
---The game's heading is 0 for east and grows clockwise, which matches screen axes (y points down).
function view.arrow(sx, sy, yaw, size)
    local c, s = math.cos(yaw), math.sin(yaw);
    local function point(forward, side)
        return { sx + forward * c - side * s, sy + forward * s + side * c };
    end
    return point(size, 0), point(-size * 0.7, size * 0.65), point(-size * 0.7, -size * 0.65);
end

---Returns the four corners of a square, or of a diamond, around a screen position.
function view.quad(sx, sy, size, diamond)
    if (diamond) then
        return { sx, sy - size }, { sx + size, sy }, { sx, sy + size }, { sx - size, sy };
    end
    local s = size * 0.8;
    return { sx - s, sy - s }, { sx + s, sy - s }, { sx + s, sy + s }, { sx - s, sy + s };
end

return view;
