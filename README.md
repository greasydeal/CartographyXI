# CartographyXI

An [Ashita v4](https://www.ashitaxi.com/) addon for Final Fantasy XI. It shows the map of your current zone, with your position and facing, in a window you can resize, zoom and make see-through.

Maps come from the game's own files, so there is nothing else to download. The addon only reads from the game; it changes nothing and sends nothing.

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
| Mouse wheel over the map | Zoom |
| Left-drag the map | Look around (stops following you) |
| **Settings** button, or `/cxi settings` | Open the settings window: transparency, window size, zoom, follow yourself, show the whole map, player marker (shape, size, fill, outline), reset |
| `/cxi` | Show or hide the map |
| `/cxi reset` | Put the window back where it started |

Settings are saved for each character.

## Tests

    luajit tests/run.lua

The tests run the addon outside the game with stand-ins for Ashita.
