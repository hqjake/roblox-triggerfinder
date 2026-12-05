# TriggerFinder

A remote/trigger executor for Roblox. It watches every remote call the game makes, lists every
remote in the place, and replays any of them — with the capture's own arguments, or ones you edit.

That straight replay is the free-purchase trick: click **Buy** on the cheap item once, and the
remote lands in the list with the exact arguments the game sent. Change the id, fire again.

## Run

In any executor with `hookmetamethod` / `getrawmetatable` (Delta, Wave, Fluxus, Xeno, Solara,
Swift, AWP…):

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/hqjake/roblox-triggerfinder/master/TriggerFinder.lua"))()
```

or open `TriggerFinder.lua`, copy all of it, paste into the executor's editor and hit Execute.
**RightShift** hides and shows the window.

Executor functions it uses, in preference order: `hookmetamethod` → `getrawmetatable`/`setreadonly`,
plus `getnamecallmethod`, `newcclosure`, `getgenv`, `loadstring`, `writefile`/`readfile`/`isfile`.
Anything missing degrades instead of erroring — with no hook at all it still scans and fires.

## What you get

- **CAPTURE** — every `FireServer` / `InvokeServer` the game fires is recorded with its full
  argument list, marked with the remote's path and a call count. Nothing is guessed.
- **TRIGGERS tab** — what you've captured, hottest first. ▶ replays it, ∞ loops it, ✎ loads its
  arguments into the editor.
- **REMOTES tab** — SCAN lists every RemoteEvent/RemoteFunction in `ReplicatedStorage` and
  `Workspace`, ranked by purchase-ish name (buy, claim, spin, hatch, gift, redeem…). HOT ONLY
  hides the noise. ▶ fires a scanned remote with no arguments, which is often all a "collect
  daily" or "spin" handler wants.
- **ARG editor** — arguments as Luau, comma separated: `123`, `"Sword", 15`, `{id = 5}`,
  `Vector3.new(0, 5, 0)`, `Enum.Material.Plastic`. Instances are written as
  `__tf_p("ReplicatedStorage.Shop.Tool")` and resolve on fire. Empty box = no arguments.
- **LOOP** — repeats a fire every *every* seconds, *times* times (0 times = forever). STOP ALL
  cancels everything.
- **SAVE / LOAD** — stores captured remotes per place id via `writefile`, so a session survives
  a rejoin.

## The free-purchase workflow

1. Open the shop, click the cheapest thing, buy or fail — either way the remote is captured.
2. ✎ on that row. The arguments look like `1234, "Small Potion", 50`.
3. Change the id to the expensive item, keep the price field or zero it, press FIRE.
4. Prices/ownership are server-authoritative: if the server re-checks cost, change the price
   argument too. Many places only read the id.

## Limits worth knowing

- Remotes fire on the **client**, so the server validates. A remote that checks currency,
  cooldowns, or ownership will refuse. That is a game-logic wall, not a script bug.
- Server-created remotes inside `ServerStorage` / `ServerScriptService` aren't replicated, so
  everything under `ReplicatedStorage` is fair game, `Workspace` usually is, deeper is hit or miss.
- Argument shapes are per-game. If a fire does nothing, the handler wanted a different order,
  a table instead of scalars, or an extra "confirm" second call — the captured arguments show you
  the shape to copy.
- If the executor has no hook at all, capture is dead and only the REMOTES tab works.

## Tests

`tests/harness.py` builds a headless Luau bundle (mock Roblox API, mock `__namecall`, virtual
filesystem) and drives the real script: capture, replay, edited arguments, instance roundtrip,
loop, stop, scan, save/load, and both hook fallbacks.

```
TFMODE=full  python tests/harness.py   # hookmetamethod path
TFMODE=rawmt python tests/harness.py   # getrawmetatable fallback
TFMODE=none  python tests/harness.py   # no hook at all — browse-only mode
```

Needs `luau.exe` in `$TMPDIR/luaubin` (from the `roblox/luau` GitHub releases). All three modes
pass; the last gate is still a real game in a real executor.
