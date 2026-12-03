# Start two linked EmuHawk instances (side A = 1P/2P console, side B = 3P/4P).
# usage: .\bizhawk\link2.ps1 [-C2] [-Rom path] [-EmuHawk path\to\EmuHawk.exe] [-Pads]
# -C2: the Sega C2 build on BizHawk's MAME core (out\c2\puyopuy2.zip from build_c2.py)
# -Pads (once): bind players 1-4, both builds, to keyboard clusters and pads 1-4 (pads.py)
param(
    [switch]$C2,
    [string]$Rom = $(if ($C2) { "$PSScriptRoot\..\out\c2\puyopuy2.zip" } else { "$PSScriptRoot\..\out\puyo2_link.md" }),
    [string]$EmuHawk = (Get-Command EmuHawk.exe -ErrorAction SilentlyContinue).Source,
    [switch]$Pads
)
$romPath = (Resolve-Path -LiteralPath $Rom -ErrorAction Stop).ProviderPath
if (-not $EmuHawk -or -not (Test-Path -LiteralPath $EmuHawk -PathType Leaf)) { throw "EmuHawk not found: pass -EmuHawk path\to\EmuHawk.exe or put its folder on PATH" }
$hawkDir = Split-Path $EmuHawk
if ($Pads) { python "$PSScriptRoot\pads.py" $hawkDir; if ($LASTEXITCODE) { throw "pads.py failed" } }
$session = Join-Path $env:TEMP ("md4plink-" + (Get-Date -Format yyyyMMdd-HHmmss-fff))
New-Item -ItemType Directory $session | Out-Null
# own config for B: two instances saving config.ini at once collide; B keeps its own binds
$cfgB = Join-Path $hawkDir 'config_B.ini'
if (-not (Test-Path $cfgB) -and (Test-Path "$hawkDir\config.ini")) { Copy-Item "$hawkDir\config.ini" $cfgB }
# the arcade save file is named after the game, not the zip: B saves its NVRAM elsewhere
if ($C2) {
    if (-not (Test-Path $cfgB)) { throw "no config.ini in $hawkDir`: start and close EmuHawk once first" }
    python -c "import json,sys; p=sys.argv[1]; c=json.load(open(p,encoding='utf-8-sig')); m=[e for e in c['PathEntries']['Paths'] if e['System']=='Arcade' and e['Type']=='Save RAM']; [e.update(Path='./SaveRAM_B') for e in m]; json.dump(c,open(p,'w',encoding='utf-8'),indent=2,ensure_ascii=False); sys.exit(not m)" $cfgB
    if ($LASTEXITCODE) { throw "could not set B's Save RAM folder in $cfgB" }
}
# Start-Process does not quote array elements: quote the paths ourselves
$hawkArgs = @("--lua=`"$PSScriptRoot\md4plink.lua`"", "`"$romPath`"")
$env:MD4PLINK_DIR = $session
foreach ($side in 'A', 'B') {
    $env:MD4PLINK_SIDE = $side
    $cfg = @(if ($side -eq 'B') { "--config=`"$cfgB`"" })
    Start-Process $EmuHawk -ArgumentList ($cfg + $hawkArgs) -WorkingDirectory $hawkDir
}
Remove-Item Env:MD4PLINK_SIDE, Env:MD4PLINK_DIR
"session folder (logs): $session"
