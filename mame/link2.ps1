# Start two linked MAME instances (side A = 1P/2P console, side B = 3P/4P).
# usage: .\mame\link2.ps1 [-C2] [-Rom path] [-Mame path\to\mame.exe]
# -C2: the Sega C2 build (out\c2\puyopuy2.zip from build_c2.py), c2link plugin
param(
    [switch]$C2,
    [string]$Rom = $(if ($C2) { "$PSScriptRoot\..\out\c2\puyopuy2.zip" } else { "$PSScriptRoot\..\out\puyo2_link.md" }),
    [string]$Mame = (Get-Command mame.exe -ErrorAction SilentlyContinue).Source
)
$romPath = (Resolve-Path -LiteralPath $Rom -ErrorAction Stop).ProviderPath
if ($C2 -and (Split-Path -Leaf $romPath) -ne 'puyopuy2.zip') { throw "-C2: MAME loads the set by name, the -Rom file must be puyopuy2.zip" }
if (-not $Mame -or -not (Test-Path -LiteralPath $Mame -PathType Leaf)) { throw "MAME not found: pass -Mame path\to\mame.exe or put its folder on PATH" }
$mameDir = Split-Path $Mame
$session = Join-Path $env:TEMP ("md4plink-" + (Get-Date -Format yyyyMMdd-HHmmss-fff))
New-Item -ItemType Directory $session | Out-Null
# Start-Process does not quote array elements: quote the paths ourselves
$common = @('-pluginspath', "`"$PSScriptRoot;$mameDir\plugins`"", '-window', '-nomax', '-skip_gameinfo')
foreach ($side in 'A', 'B') {
    if ($C2) {
        # the patched set's folder first; each board keeps its own NVRAM
        $mameArgs = @('puyopuy2', '-rompath', "`"$(Split-Path $romPath);$mameDir\roms`"", '-plugin', 'c2link',
                      '-nvram_directory', "`"$session\nvram_$side`"") + $common
        $env:C2LINK_SIDE = $side; $env:C2LINK_DIR = $session
    } else {
        $mameArgs = @('megadrij', '-cart', "`"$romPath`"", '-plugin', 'md4plink') + $common
        $env:MD4PLINK_SIDE = $side; $env:MD4PLINK_DIR = $session
    }
    Start-Process $Mame -ArgumentList $mameArgs -WorkingDirectory $mameDir
}
Remove-Item Env:MD4PLINK_SIDE, Env:MD4PLINK_DIR, Env:C2LINK_SIDE, Env:C2LINK_DIR -ErrorAction SilentlyContinue
"session folder (logs): $session"
