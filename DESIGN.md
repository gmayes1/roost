---
version: alpha
name: Roost
description: Every Mac is a nest box on a painted garden wall. The bird inside tells you whether the Mac is awake. Flat, hand-cut shapes in matchbox-label colours, with nothing left at the system's default look.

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
- Nothing ships with the system's default look. SwiftUI's own building blocks are used for behaviour and accessibility, and every visible part is drawn here.

## Colors

- **Leaf** `{colors.leaf}`: the wall, and anything switched on or chosen.
- **Moss** `{colors.moss}`: the trackpad and the options peg on a box.
- **Cream** `{colors.cream}`: boxes, boards, keys, and text on the wall.
- **Sand** `{colors.sand}`: unpainted wood, for boxes not yet saved, tracks, and disabled buttons.
- **Ink** `{colors.ink}`: text on cream, sand, yolk and roof.
- **Hollow** `{colors.hollow}`: the inside of a hole.
- **Bark** `{colors.bark}`: notes on cream and sand.
- **Roof** `{colors.roof}`: roofs, Disconnect, right-click and hold feedback.
- **Brick** `{colors.brick}`: icons and warnings on cream, where Roof is too light to read.
- **Yolk** `{colors.yolk}`: beaks, the main button, a held key, High Performance running.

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

Text is never drawn through `paintedWood` or `handCut`. Depth is one flat, hard shadow below the shape, never a blur.

## Layout

- `WallLayout` hangs boxes in columns 150 to 260 pt wide, up to four, and an even number once the boxes need more than one row. The first row runs left to right, then each box goes in the shortest column. Every second column starts 28 pt lower. At large text sizes it becomes one column.
- `Board` takes ordinary SwiftUI sections and draws them as planks nailed to the wall, at most 600 pt wide.
- Gaps come from `Space`: 4, 8, 12, 16, 24.

### Apple's layout rules

This app follows Apple's [Human Interface Guidelines: Layout](https://developer.apple.com/design/human-interface-guidelines/layout), as revised on 9 September 2026. The rules above are how Roost applies it. Where they are silent, Apple's page decides.

- **Hierarchy.** The most important thing sits near the top and the leading edge. Use leading and trailing, never left and right.
- **Grouping.** Space first, then a shape or a separator. Align items, and indent to show what belongs to what.
- **Size classes.** Choose a layout from the size classes and the space available, never from the device model or the orientation. Handle all four combinations.
- **Same features everywhere.** A smaller size may show less at once, but it can't remove something.
- **Safe areas.** Content and controls stay inside them. Only backgrounds run past them.
- **Text size.** Items stack and rows grow as text does. Nothing is cut off.
- **Art.** Scale it to fill without changing its proportions.
- **Controls over content.** Apple sets them apart with Liquid Glass and scroll edge effects. Roost uses solid wood and paint instead, on purpose.

Before finishing, preview the smallest and largest sizes, the largest accessibility text size, and a right-to-left language.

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
| Main button | `PlankButtonStyle` |
| Round button | `PegButtonStyle` |
| Switch, with the bird as its knob | `PerchToggleStyle` |
| Slider, with the bird as its handle | `PerchSlider` |
| Pick one of a few | `ChoicePegs` |
| Keys | `KeycapStyle`, which sinks and stays down while held |
| First connection | `ArrivalWall`, removed by `IrisTransition` |
| Reconnecting | `ReturnCard`, over the last picture |
| Info over the Mac's picture | `Plate` |
| Menu from a round button | `PegMenu` with `MenuPlank` rows |
| Error or question | `notice`, asleep bird, one or two planks |
| Tip | `BoardTipStyle` |

Custom controls describe themselves to VoiceOver as the system switch or slider they replace.

## Motion

| Token | Curve | Used for |
|---|---|---|
| `Motion.hop` | spring, 0.35 s, some bounce | Birds, roofs, switches |
| `Motion.iris` | slow-fast-slow, 0.6 s | The hole opening onto the Mac |
| `Motion.arrive` | spring, 0.3 s, no bounce | Panels appearing |
| `Motion.leave` | ease out, 0.2 s | Panels leaving |
| `Motion.swap` | snappy, 0.2 s | Presses and symbol changes |

With Reduce Motion on, birds stay still, roofs stay down and the hole becomes a fade.

## Do and don't

- Do say in words anything the bird says with its eyes.
- Do keep touch targets at 44 pt.
- Don't put white or cream text on Roof or Yolk.
- Don't use glass, blur, gradients or glows.
- Don't put a stock `List`, `Form`, `Toggle`, `Slider` or bordered button on screen.

## Known gaps

- The keyboard, share sheet, Paste button and Shortcuts button are the system's own. Apple requires its own Paste button to read the clipboard without asking.
- There is one appearance, for day and night.
- Checked in the iOS Simulator, in every Duo pose, and on an iPhone and an iPad, with a stand-in session. A live session and Split View have not been checked.
- Icons in round buttons stop growing at xxLarge (`App/Roost/Craft.swift:74`), short of the accessibility sizes.
