---
version: alpha
name: Roost
description: Every Mac is a nest box on a painted garden wall. The bird inside tells you whether the Mac is awake. Flat, hand-cut shapes in matchbox-label colours, with Liquid Glass for everything you press.

colors:
  leaf: "#2F6B4F"
  moss: "#1A3F2F"
  cream: "#FBF3E1"
  sand: "#DCCBA3"
  ink: "#17140F"
  hollow: "#413220"
  bark: "#5A5343"
  roof: "#E4572E"
  brick: "#A93414"
  yolk: "#F2B632"

typography:
  signboard:
    fontFamily: SF Pro Condensed
    fontSize: 34px
    fontWeight: 900
    letterSpacing: 1px
  section:
    fontFamily: SF Pro Condensed
    fontSize: 20px
    fontWeight: 900
  mac-name:
    fontFamily: SF Pro
    fontSize: 17px
    fontWeight: 800
  row:
    fontFamily: SF Pro
    fontSize: 17px
    fontWeight: 600
  note:
    fontFamily: SF Pro
    fontSize: 13px
    fontWeight: 400
  readout:
    fontFamily: SF Pro
    fontSize: 12px
    fontWeight: 500
    fontFeature: '"tnum"'

rounded:
  key: 8px
  board: 12px
  deck: 20px
  full: 9999px

spacing:
  xs: 4px
  s: 8px
  m: 12px
  l: 16px
  xl: 24px

components:
  wall:
    backgroundColor: "{colors.leaf}"
    textColor: "{colors.cream}"
    typography: "{typography.signboard}"
  mac-box:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.ink}"
    typography: "{typography.mac-name}"
  mac-box-note:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.bark}"
    typography: "{typography.note}"
  mac-box-warning:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.brick}"
  nearby-box:
    backgroundColor: "{colors.sand}"
    textColor: "{colors.ink}"
  nearby-box-note:
    backgroundColor: "{colors.sand}"
    textColor: "{colors.bark}"
  board:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.ink}"
    typography: "{typography.row}"
    rounded: "{rounded.board}"
    padding: 12px 16px
  plank-button:
    backgroundColor: "{colors.yolk}"
    textColor: "{colors.ink}"
    rounded: "{rounded.key}"
    height: 44px
  plank-button-disabled:
    backgroundColor: "{colors.sand}"
    textColor: "{colors.bark}"
  peg-button:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.ink}"
    rounded: "{rounded.full}"
    size: 44px
  peg-button-disconnect:
    backgroundColor: "{colors.roof}"
    textColor: "{colors.ink}"
  choice-selected:
    backgroundColor: "{colors.leaf}"
    textColor: "{colors.cream}"
    rounded: "{rounded.key}"
  keycap:
    backgroundColor: "{colors.cream}"
    textColor: "{colors.ink}"
    rounded: "{rounded.key}"
  keycap-held:
    backgroundColor: "{colors.yolk}"
    textColor: "{colors.ink}"
  trackpad:
    backgroundColor: "{colors.moss}"
    textColor: "{colors.cream}"
    rounded: "{rounded.deck}"
---

# Roost design

The format follows [awesome-design-md](https://github.com/VoltAgent/awesome-design-md). The values in the block above match `App/Shared/Theme.swift`; change both together.

## Overview

Roost is a wall of nest boxes. Each saved Mac is a box, and a bird lives in it. The app icon is the same box standing on a Mac's display foot.

- The bird carries information. Eyes open means the Mac answered. Asleep means it didn't, and the box says so in words.
- Knocking on a box connects. The roof lifts and the bird leans out while a finger is down.
- The Mac's screen arrives through the hole, which widens until it fills the display.
- The wall, the boxes, the birds and the boards are painted and drawn here. They are the content. Buttons, menus, keys, switches and sliders are Liquid Glass, so what you press never looks like part of the wall.

## Colors

- **Leaf** `{colors.leaf}`: the wall, and a switch or slider that is on.
- **Moss** `{colors.moss}`: the trackpad and the options peg on a box.
- **Cream** `{colors.cream}`: boxes, boards, and text on the wall.
- **Sand** `{colors.sand}`: unpainted wood, for boxes not yet saved, and the quieter button in a notice.
- **Ink** `{colors.ink}`: text on cream, sand, yolk and roof.
- **Hollow** `{colors.hollow}`: the inside of a hole.
- **Bark** `{colors.bark}`: notes on cream and sand.
- **Roof** `{colors.roof}`: roofs, Disconnect, right-click and hold feedback.
- **Brick** `{colors.brick}`: icons and warnings on cream, where Roof is too light to read.
- **Yolk** `{colors.yolk}`: beaks, and the glass tint of the main button, a held key and High Performance running.

## Typography

SF Pro through the iOS text styles, so sizes follow Dynamic Type. `Signboard` sets screen titles in black condensed capitals, printed slightly dry by the `inkStamp` shader. Section headings use the same letters without the shader.

## Materials

The shaders are in `App/Roost/Print.metal`.

| Shader | Does | Used on |
|---|---|---|
| `wallBoards` | Upright boards with grooves, grain and specks | Every background |
| `paintedWood` | Grain showing through flat paint | Boxes, roofs, boards, the trackpad |
| `handCut` | Bends edges slightly, as if cut by hand | Boxes, boards, dividers |
| `inkStamp` | Dry patches in printed letters | Screen titles |

Text is never drawn through `paintedWood` or `handCut`. Painted things have one flat, hard shadow, never a blur.

Controls use none of these shaders. They are Liquid Glass: untinted unless the colour says something, and tinted with Yolk, Roof, Moss or Sand when it does. Glass never sits on glass, so keys inside a menu are plain fills.

## Layout

- `WallLayout` hangs boxes in columns 150 to 260 pt wide, up to four, and an even number once the boxes need more than one row. The first row runs left to right, then each box goes in the shortest column. Every second column starts 28 pt lower. At large text sizes it becomes one column.
- `Board` takes ordinary SwiftUI sections and draws them as planks nailed to the wall, at most 600 pt wide.
- Gaps come from `Space`: 4, 8, 12, 16, 24.

### Screen by screen

This section takes Apple's [Human Interface Guidelines: Layout](https://developer.apple.com/design/human-interface-guidelines/layout) and settles what it means here. If this file and that page disagree, Apple's page wins: fix this file in the same change.

| Screen | What leads | Controls | When the space changes |
|---|---|---|---|
| Wall | The first saved Mac, at top leading. Macs found nearby come after the saved ones | Settings and Add Mac at top trailing. Options on each box's top trailing corner | One to four columns, set by width alone. One column at large text sizes |
| Session | The Mac's picture | Disconnect alone at top leading, away from the rest. Touch Mode, Keyboard, Keys, High Performance and Mac Controls together at top trailing | High Performance is the last to leave the bar. In a short window, Keys moves into Mac Controls |
| Session, folded or narrow | The picture, on the upper or leading part | A trackpad on the other part, with the key strip above it | The picture is the same view in every arrangement, so it never reloads |
| Settings, Add Mac | The first thing people need: how touch starts, or the Mac's name and address | Cancel at top leading, Save or Done at top trailing | One column of planks, at most 600 wide |
| Notice | The bird, then what happened | The safe answer first, then the other | One column of planks. It scrolls when the text is long |

- **What runs to the edges:** the wall, and the Mac's picture when it fills the screen. Boxes, boards, keys and buttons stay inside the safe area and off the fold.
- **What may cover the picture:** only glass buttons and small `Plate` readouts, at the edges. The middle belongs to the Mac.
- **Large text:** the wall becomes one column, a choice becomes a menu, and rows grow taller. Nothing is shortened to fit.
- **Grouping:** one `Board` section holds one subject. A row and its explanation share a label, with the explanation under the name.
- **Right to left:** the wall and the bars mirror. The Mac's picture and the arrow keys never do.
- **Bars:** the wall and the boards scroll under the bar with the system's edge effect. The screen title is painted lettering in the bar and has no glass, because it isn't a control.

**Adding a session control?** Put it in Mac Controls. It earns a place in the bar only if people need it while their other hand is on the picture, and then another has to leave.

Before finishing, look at the smallest iPhone, an iPhone Duo in each pose, an iPad, the largest accessibility text size, and a right-to-left language.

## iPhone Duo

Follows Apple's [Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo) and [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo).

- Layout reads size classes and the fold's reserved region, never the hinge angle or a device name.
- `DuoLayout` has three arrangements: the picture alone, the picture over a trackpad in a narrow window, and one on each side of the fold. The picture is the same view in all three.
- Buttons are toolbar items with `.axisBehavior(.verticalPreferred)`, so they move to the side with the camera. Close comes first. `signed(_:)` puts the screen title in the bar, or above the content when the bar is on the side.
- Five controls fit beside the outer display in landscape, so the keys move into Mac Controls there. While typing, only the controls that fit stay.
- The ellipsis belongs to the system's overflow menu. No toolbar item uses it.
- `WallLayout` and `ClearOfFold` keep boxes and notices off the fold.

## Components

| Part | Code |
|---|---|
| Mac, and its bird | `MacBox`, `BlinkingHole`, `NestHole` |
| A Mac found nearby but not saved | `EmptyBox`: bare wood, empty hole, plus sign |
| Main button | `PlankButtonStyle`: glass tinted Yolk |
| Round button | `PegButtonStyle`: a glass circle |
| Switch | `PerchToggleStyle`: the system switch in Leaf |
| Slider | `PerchSlider`: the system slider in Leaf |
| Pick one of a few | `ChoicePegs`: a segmented control, or a menu when the names don't fit |
| Keys | `KeycapStyle`: glass, tinted Yolk while held |
| First connection | `ArrivalWall`, removed by `IrisTransition` |
| Reconnecting | `ReturnCard`, over the last picture |
| Info over the Mac's picture | `Plate` |
| Menu from a round button | `PegMenu`: a system popover with `MenuPlank` rows |
| Error or question | `notice`, asleep bird, one or two planks |
| Tip | `BoardTipStyle` |

## Motion

| Token | Curve | Used for |
|---|---|---|
| `Motion.hop` | spring, 0.35 s, some bounce | Birds, roofs |
| `Motion.iris` | slow-fast-slow, 0.6 s | The hole opening onto the Mac |
| `Motion.arrive` | spring, 0.3 s, no bounce | Panels appearing |
| `Motion.leave` | ease out, 0.2 s | Panels leaving |
| `Motion.swap` | snappy, 0.2 s | Symbol changes |

With Reduce Motion on, birds stay still, roofs stay down and the hole becomes a fade.

## Do and don't

- Do say in words anything the bird says with its eyes.
- Do keep touch targets at 44 pt.
- Don't put white or cream text on Roof or Yolk.
- Don't paint a control, or put glass on a box, a board or the wall.
- Don't put a bar or a fill under a row of controls.
- Don't use a stock `List` or `Form`. `Board` lays out the same sections as painted planks.

## Known gaps

- The keyboard, share sheet, Paste button and Shortcuts button are the system's own. Apple requires its own Paste button to read the clipboard without asking.
- There is one appearance, for day and night.
- Checked in the iOS Simulator, in every Duo pose, and on an iPhone and an iPad, with a stand-in session. A live session and Split View have not been checked.
- Icons in round buttons stop growing at xxLarge (`PegButtonStyle`), short of the accessibility sizes.
- The glass controls haven't been built or seen on a device. Check them over a white and a black Mac screen, and check ink on Yolk, Roof and Sand.
