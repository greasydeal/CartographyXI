# CartographyXI

**Your map, always where you want it.** An [Ashita v4](https://www.ashitaxi.com/) addon for Final Fantasy XI that puts a live map of your zone on screen, so you can keep playing while you find your way.

![The map window, with the toolbar above the map](docs/map-window.png)

## Why you'll like it

- **Never lose your place.** You are on the map at all times, and it follows you as you move, zone and change floors. Pick the arrow marker to see which way you face.
- **Fits your screen.** Resize it, zoom it, make it see-through, or hide the toolbar for a clean map.
- **Make it your own.** Drop markers on that rare spawn or hard-to-find door, and keep a notepad for every map and floor.
- **Look ahead.** Browse any other map by region, or pin one open in its own window while you travel.
- **Find your friends.** See nearby party and alliance members, or switch on finding them anywhere in your zone. Hover to see who's who.
- **Keyboard or controller.** Open the map with one press, using whatever keys or buttons suit you.
- **Your maps, your style.** Uses the game's own maps, or your XIPivot map pack. Switch with a click.
- **Nothing extra to download.** Nothing is sent to the server unless you switch on **Show members anywhere in the zone**, which makes the same position request as the game's own map, at most every 5 seconds.

## Map markers

Right-click anywhere on the map to leave yourself a note. Pick a shape and color, and choose whether the note stays on screen or waits until you hover. Right-click a marker again to change or remove it.

<img src="docs/map-marker.png" alt="Adding a map marker with a note" width="520">

## A notepad for every map

Keep your camp notes, drop lists and hard-won lessons where you'll need them. Press **Notepad** and write whatever you like. Each map and floor remembers its own page.

<img src="docs/notepad.png" alt="The notepad for Buburimu Peninsula" width="385">

## Every map, wherever you are

Planning your next trip? Browse any zone by region without leaving where you stand. Keep the ones you need open side by side in their own windows.

![The list of other maps, with two more maps open in their own windows](docs/other-maps.png)

## Settings

Set it up once, just the way you like it: toolbar on top or bottom, see-through backgrounds, window size, your own player marker, party and alliance colors, and key or controller binds. Changed your mind? Reset to defaults any time.

<img src="docs/settings-window.png" alt="The settings window" width="450">

## Install

1. Copy the `cartographyxi` folder into the `addons` folder of your Ashita install.
2. In game, type `/addon load cartographyxi`.

It is made for Ashita 4.30.

## Quick controls

**M** opens and closes the map. The addon takes a key only when you press it exactly as bound. With **M** bound, **Ctrl + M**, **Alt + M** and **Shift + M** still do what they normally do in the game. What is bound is used by the addon only (if you bind a combination such as Ctrl + M, the game still sees Ctrl on its own).

While the map is open, **.** zooms in and **/** zooms out. To type a command that starts with **/**, press Space to open the chat line first.

| Do this | To |
| --- | --- |
| Drag the title bar | Move the window |
| Drag an edge or corner | Resize it |
| Mouse wheel over the map, or the zoom slider and buttons | Zoom |
| Opacity slider | Make the map see-through |
| **Follow me** | Keep the map centered on you |
| **Show whole map** | Fit the full map in the window |
| Left-drag the map | Look around (stops following you) |
| Right-click the map | Add a marker with a note there, or change the marker under the mouse |
| **Map 1**, **Map 2**, ... top of the map | Switch between the maps of a zone that has several |
| **Other maps**, bottom left of the map | Look at any zone's map, listed by region. The small window icon beside a zone opens it in its own window, with its own **Show whole map**, **1x**, **3x** and **5x** buttons |
| **My map**, beside it | Go back to the map you are on |
| **Notepad** button, or `/cxi notepad` | Open a notepad for the current map |
| **Party**, **Alliance**, **Markers** | Show or hide party members, alliance members and your own markers |
| **Hide toolbar** / **Show toolbar**, top left of the map | Hide or bring back the controls. While they are hidden and the map isn't following you, a **Follow me** button appears underneath |
| **Settings** button, or `/cxi settings` | Open the settings window |
| `/cxi` | Show or hide the map |
| `/cxi reset` | Put the window back where it started |

Your markers and notes are shared by all your characters and stay put if you reset your settings.

## Tests

    luajit tests/run.lua

The tests run the addon outside the game with stand-ins for Ashita.
