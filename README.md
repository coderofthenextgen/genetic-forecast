# Genetic Forecast

A WindUI HUD for **[[Spider Power] SuperNations](https://www.roblox.com/games/84083912576274)** that shows what your character will become: projected adult height, when your powers awaken, the exact odds behind every roll, your genome, your traits, and every real way to gain a power or improve your luck.

It reads the server's own `GetGeneticProfile` remote, so the numbers are the same ones the game uses — nothing is estimated from the screen.

## Install

Paste this one line into your executor. The loader checks that you are actually in SuperNations, downloads the newest build, and starts it.

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/coderofthenextgen/genetic-forecast/main/loader.lua"))()
```

The window opens on spawn and toggles with **F2**.

### Without the loader

If you prefer to keep the script on disk, save [`GeneticForecast.lua`](GeneticForecast.lua) to your executor's `autoexec` folder and execute it directly. It will find `WindUI.lua` locally, or download it if it can.

## What it shows

| Tab | Contents |
|---|---|
| **Overview** | Identity, stage, growth progress, current → adult height, trait summary, live countdown to the next milestone, and what the next power roll can be |
| **Growth** | Age scrubber across every year you will live, height chart, stage-by-stage milestones, and what a reroll would change |
| **Powers** | Your filled slots with strength tiers, the real roll weights, a searchable catalog of every power, post-roll modifiers, and synergy pairs |
| **Get Powers** | Every real acquisition route, your reroll balance, the Robux shop with exact prices and effects, and why there is no "luck" stat |
| **Genes** | Genome with recessive carriers, instability, epigenetic marks, inheritance odds, and height genes |
| **Profile** | Raw server profile with search, JSON copy, theme and accent pickers, UI scale, keybind, transparency, and confirm-before-spending |

## Height model

Growth is linear in age and anchored on the values the server reports:

```
height(age) = 80 + (adultHeight - 80) * age / 18
```

Late Bloomers get 21 years instead of 18. The scrubber, chart and milestones all use this formula, so the projection matches the game's own `CurrentHeightCm` at your real age.

## Notes

- The future power is **not** stored client-side. The server rolls it at awakening (age 15–25), so the HUD shows the real odds instead of inventing an answer.
- There is no luck stat in this game. Rarity comes from fixed weights; the HUD lists the thirteen things that actually change your outcome.
- Two actions spend real value — `ShopUseReroll` and Roblox purchase prompts — and both sit behind a confirmation dialog that can be disabled.
- Everything is read-only apart from those two actions.

## Layout

```
loader.lua              one-line entry point, game detection + download
GeneticForecast.lua     the HUD
vendor/WindUI.lua       pinned WindUI 1.6.65 (MIT)
vendor/WindUI.LICENSE   WindUI licence
```

`WindUI.lua` is vendored and pinned so the build behaves identically every run. The script patches one statement inside it at load time: WindUI fetches its icon module over HTTP and crashes the whole script if that fetch fails. The patch makes the fetch optional.

## Licence

MIT for this project. WindUI is MIT, © Footages.
