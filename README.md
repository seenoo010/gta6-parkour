# Parkour for GTA VI

Flip off roofs, step off walls, climb walls, balconies and even air conditioners, jump far and roll when you land. For Jason and Lucia. One Luau script for [VISE](https://libertycity.net/files/gta-6/249494-vise-mod-loader-luau-scripts-and-built.html). Story mode only.

## New in 1.1.0

| Move | How | |
|---|---|---|
| Front flip | Hold R2 + jump | Standing, at a run, or in the middle of a jump |
| Backflip | Hold R2 + stick back + jump | Throws you back, like a real one |
| Roof to roof flip | Run at the edge, hold R2 + jump | It looks for the other side and lands you on it |
| Flip off an edge | Stand at the edge, hold R2 + jump |  |
| Flip over things | Run at it, hold R2 + jump | Low walls and cars |
| Wall step | Run beside a wall, jump, press jump again | A foot on the wall and on ahead, faster |
| Wall step + grab | Nothing more to press | An edge in front of you is grabbed by itself |
| High walls | Jump at the wall, standing or running | A leap to the edge, one hand, then the other, and up |
| Hard falls | By themselves | A flip from about 7 m or higher ends in a real fall and costs health |
| Into a wall | By itself | A flip into a wall or a fence knocks you down |

## Moves it already had

| Move | How | |
|---|---|---|
| Climb | Hold jump near an edge | Right under it? You step back by yourself and go up |
| Long jump | Jump while sprinting |  |
| Wall kick | Press jump in the air at a wall in front of you | Three at most before you land |
| Roll | By itself when you land moving |  |

## Buttons

R2 = RT on Xbox, Alt on the keyboard. Stick back = S on the keyboard. Jump = your normal jump button.

Flips need empty hands. With somebody right in front of you R2 still punches.

Mod on / off: hold R1 (RB) + d-pad down, or Ctrl + Shift + J.

Every move has its own switch: VISE menu > Extensions & Custom Menus > Parkour. There you can also choose to run along walls instead of stepping off them.

## Install

1. Close the game.
2. Copy the `scripts` folder into the folder where VISE is installed (beside `vodka.exe`).
3. Start the game.

To remove it, delete `scripts/parkour.luau`.

## Needs

- GTA VI 1.0.2.1
- VISE, made and tested with 1.2.2

Tested on VODKA 0.9.2 with a DualSense. Keyboard, Xbox controller and other launchers are not tested in the game yet.

## Changes

- **1.2.1**:
  - New roll: the game's own roll from parachute landings instead of mine. One smooth move over the shoulder, and on at a run. Thanks to the comment that pointed it out!
- **1.2.0**:
  - Higher walls: up to about 4.5 m. HOLD the jump button at the wall (a long, strong press, not a quick tap), standing or running: a foot on the wall, a push, hands on the edge, and up. The wall has to be solid where the foot goes.
  - Fewer walls refuse: a thin parapet or rail in front of a roof is found now, and at the end of a wall the hands move over a little instead of giving up.
  - A flip pressed while you go over a parapet is no longer lost: it comes right after it.
  - You no longer fumble at the foot of a wall for half a second before the climb begins.
  - A quick tap no longer starts a climb and breaks it off.
  - The leap to the edge gathers speed instead of starting at full speed, and the arms no longer drop on the way.
  - Falling off a roof without a move: the body could get stuck halfway in the ground for a second. From about 7 m you now really fall, from 3.5 m you roll or land on hands and knees.
- **1.1.1**:
  - The high climb of 1.1.0 was broken: you stood still in the air for a moment. Now the game's own climb is used wherever it can be: one hand, then the other, and up.
  - Climbing at a run: press jump and you run on to the wall and climb, no short hop before it.
  - Flips turn evenly from the start (they began in the middle of the turn), front and back.
  - The roll is one smooth move on the ground, also with few frames per second.
  - You keep your speed after a flip or a roll.
  - You no longer go through a chain-link fence at an angle.
- **1.1.0**: the new moves above. Fixed:
  - Wall kicks were often weak or did nothing: they are strong every time now.
  - Wall runs stopped after about a metre.
  - You stood still for a moment after a roll or a climb: now you run on at the same speed.
  - High climbs looked as if somebody pulled you up.
  - A long jump under a low roof could throw you up through it.
  - Turns happened in one frame: now the body comes round.
  - The mod moves the character in a safer way, which should help stability.
  - From 1.0.2: no more floating through the air after a wall run (thanks to PNSPlayz).
- **1.0.2**: fixed: after a wall run you could float through the air for seconds and hit another wall (thanks to PNSPlayz for the report).
- **1.0.1**: the settings have their own page in VISE menu > Extensions & Custom Menus > Parkour. In 1.0.0 they were hard to find.
- **1.0.0**: first version.

## Something wrong?

Switch on "Details in vise.log" in VISE menu > Extensions & Custom Menus > Parkour, do it again, and open an issue with the `[parkour]` lines from `vise.log` and what you tried to climb.

Made with the help of Claude (Anthropic). MIT licence. An unofficial fan mod, not affiliated with Rockstar Games or Take-Two Interactive. No game files are included.
