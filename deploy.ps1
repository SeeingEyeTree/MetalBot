param([string]$Bot = "candidates\CORE_v5")

$src = "$PSScriptRoot"

# Locate the BAR data directory, checking common install locations.
$barCandidates = @(
    "$env:LOCALAPPDATA\Programs\Beyond-All-Reason",
    "$env:ProgramFiles\Beyond-All-Reason",
    "${env:ProgramFiles(x86)}\Beyond-All-Reason"
)
$barBase = $barCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $barBase) {
    Write-Error "Beyond All Reason install not found. Set `$barBase manually or install BAR to a standard location."
    exit 1
}

$dst = "$barBase\data\LuaUI\Widgets"
Write-Host "Deploying to: $dst"
# do not add archive\bot.lua / new_bot.lua (retired)
$files = @(
    "blueprint_placer.lua",
    "blueprints_data.lua",
    "blueprints\general\com_starter.lua",
    "blueprints\general\bot_starter.lua",
    "blueprints\general\mex_grid_aa_corner.lua",
    "blueprints\general\empty_grid.lua",
    "blueprints\general\VechT1_and_BotT2.lua",
    "blueprints\general\energy_grid_t1.lua",
    "blueprints\general\4AirT2.lua",
    "blueprints\general\fussion_grid_60x60.lua",
    "blueprints\general\mex_grid_t2.lua",
    "blueprints\general\prod_grid_vp.lua",
    "blueprints\general\build_order_blueprint.lua",
    "blueprints\general\mex_grid_alab.lua",
    "blueprints\general\upgrade.lua",
    "blueprints\general\energy_cell.lua",
    "blueprints\general\raider_blueprint.lua",
    "blueprints\general\ground_raider_blueprint.lua",
    "blueprints\general\bad_com_start.lua",
    "blueprints\general\line_com.lua",
    "blueprints\general\con_bot_grid.lua",
    "blueprints\general\con_bot_grid_v2.lua",
    "blueprints\general\T1Spine.lua",
    "blueprints\general\T2Spine.lua",
    "blueprints\general\T3Spine.lua",
    "metalbot_stats_tracker.lua",
    "human_control_logger.lua",
    "stance_panel.lua",
    "human_panel.lua",
    "ledger_logger.lua"
    # (bar_framework\ is copied whole below, so its modules are not listed here -- 2026-11-30)
    # (stances\ is copied whole below; the old per-file list named T1_defense / T2_defense / Late_game, which no longer exist -- 2026-11-22)
)

# The three controllers come from the bot folder (default candidates\CORE_v5 -- 2026-11-26; pass -Bot OK_BOT etc.).
# An absolute path also works. Shared files above always come from the repo root.
$botDir = if ([System.IO.Path]::IsPathRooted($Bot)) { $Bot } else { Join-Path $src $Bot }
if (-not (Test-Path $botDir)) {
    Write-Error "Bot folder not found: $botDir"
    exit 1
}
Write-Host "Bot: $botDir"

foreach ($f in $files) {
    $target = Join-Path $dst $f
    New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
    Copy-Item (Join-Path $src $f) $target -Force
    Write-Host "Copied $f"
}

# bar_framework\ is a git submodule (the bar-framework repo, 2026-11-22): empty until it is checked out.
if (-not (Get-ChildItem (Join-Path $src "bar_framework") -Filter *.lua -ErrorAction SilentlyContinue)) {
    throw "bar_framework\ is empty: run  git submodule update --init  (it is the bar-framework repo, a submodule)"
}
# Everything under bar_framework\ (including behaviors\), stances\ and blueprints\general\ is copied too, so a new
# module or behavior needs no entry in the list above.
foreach ($dir in @("bar_framework", "stances", "machines", "tools", "blueprints\general")) {
    $root = Join-Path $src $dir
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem $root -Recurse -Filter *.lua | ForEach-Object {
        $rel = $_.FullName.Substring($src.Length).TrimStart('\')
        $target = Join-Path $dst $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item $_.FullName $target -Force
    }
    Write-Host "Copied $dir\ (all .lua)"
}

# A frozen bot (freeze_bot.py, frozen\<NAME>\) brings its own framework / stances / machines / tools / blueprints: its paths name
# LuaUI/Widgets/frozen/<NAME>/..., so its folder goes there too.
if ((Split-Path (Split-Path $botDir -Parent) -Leaf) -eq "frozen") {
    $fname = Split-Path $botDir -Leaf
    $broot = (Resolve-Path $botDir).Path
    Get-ChildItem $broot -Recurse -Filter *.lua | Where-Object { $_.DirectoryName -ne $broot } | ForEach-Object {
        $rel = $_.FullName.Substring($broot.Length).TrimStart('\')
        $target = Join-Path $dst (Join-Path "frozen\$fname" $rel)
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item $_.FullName $target -Force
    }
    Write-Host "Copied frozen\$fname\ (its own framework)"
}

foreach ($f in @("macro_controller.lua", "lab_controller.lua", "unit_controller.lua")) {
    Copy-Item (Join-Path $botDir $f) (Join-Path $dst $f) -Force
    Write-Host "Copied $Bot\$f"
}

Write-Host "`nDone."
