# CartographyXI

An [Ashita v4](https://www.ashitaxi.com/) addon for Final Fantasy XI. It shows the map of your current zone, with your position and facing, in a window you can resize, zoom and make see-through.

![The map window, with the toolbar above the map](docs/map-window.png)

Maps come from the game's own files, so there is nothing else to download. If you use XIPivot, its replacement maps are used in the order you set there. You can switch to the original maps for everything in the settings window, or for a single map with the buttons above it. The addon only reads from the game; it changes nothing and sends nothing.

**Status:** the map and your position work in the game.

## Install

1. Copy the `cartographyxi` folder into the `addons` folder of your Ashita install.
2. In game, type `/addon load cartographyxi`.

It is written for Ashita 4.30.

## Use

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
| **Notepad** button, or `/cxi notepad` | Open a notepad for the current map |
| **Party**, **Alliance**, **Markers** | Show or hide party members, alliance members and your own markers |
| **Hide toolbar** / **Show toolbar**, top left of the map | Hide or bring back the controls. While they are hidden and the map isn't following you, a **Follow me** button appears underneath |
| **Settings** button, or `/cxi settings` | Open the settings window: toolbar position (top or bottom), toolbar and map background opacity, window size, map images, whether **Follow me** turns back on when you open the map, zoom on new maps, player marker (shape, size, fill, outline), **Default** buttons for window size, background opacity and the player marker, party and alliance colors, key and controller binds, reset |
| `/cxi` | Show or hide the map |
| `/cxi reset` | Put the window back where it started |

### Settings window

<img src="docs/settings-window.png" alt="The settings window" width="450">

### Map markers

Right-click the map to add a marker with a note.

<img src="docs/map-marker.png" alt="Adding a map marker with a note" width="430">

### Details

The map opens the first time you load the addon, and after that it stays open or closed as you left it. Each time the addon loads, the chat log says how to show or hide it. **M** shows or hides the map. You can change that key, and set keys for zooming in and out. In the settings window, press **Set**, hold the keys you want (up to four, such as Ctrl + M), then let go. Binds are ignored while you type in chat. A bound key does its job in the addon and is kept from the game, so M no longer does anything in the game itself. In a combination such as Ctrl + M, the game still sees the Ctrl, Alt or Shift. Zoom keys go to the game while the map is hidden.

Controller binds work the same way and start out empty. Xbox (XInput) and other (DirectInput) controllers both work, except for the sticks. A bind only goes off when no other button is held, so it won't clash with macros. The button that completes a combination is kept from the game; the ones pressed before it are not.

The zoom number stays the same when you change maps. In the settings window you can instead have each map, including each floor of a dungeon, remember its own zoom, or match real distances. Matching changes the number a lot between towns and outdoor zones: the Buburimu Peninsula map covers four times the distance across that the Mhaura map does, so 1.4x becomes 5.6x.

Party and alliance members show up while they are close enough for the game to load them, and only on the map you are looking at. Hold the mouse over one to see the name.

Settings are saved for each character. Markers and notepad text are shared by all your characters, and resetting the settings leaves them alone. Each map, including each floor of a dungeon, has its own plain text files in `config\addons\cartographyxi`, under `markers` and `notepad`.

## Tests

    luajit tests/run.lua

The tests run the addon outside the game with stand-ins for Ashita.
