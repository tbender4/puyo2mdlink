<#
.SYNOPSIS
  Apply the Puyo Puyo 2 4-player link patch. Needs both of your ROMs: the patch's source is
  base.bin = the Mega Drive ROM + epr-17241.ic32 + epr-17240.ic31 from the arcade zip, joined.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\patch.ps1 "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip puyo2mdlink-vX.Y.bps
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\patch.ps1 "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip -BaseOnly
  (writes base.bin only, for applying the .bps with a BPS patcher such as RomPatcher.js)
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Md,
    [Parameter(Mandatory = $true, Position = 1)][string]$Zip,
    [Parameter(Position = 2)][string]$Patch = '',
    [Parameter(Position = 3)][string]$Out = '',
    [switch]$BaseOnly
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
public static class Crc32 {
    public static uint Of(byte[] b, int n) {
        uint[] t = new uint[256];
        for (uint i = 0; i < 256; i++) { uint c = i; for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1; t[i] = c; }
        uint crc = 0xFFFFFFFFu;
        for (int i = 0; i < n; i++) crc = t[(crc ^ b[i]) & 0xFF] ^ (crc >> 8);
        return ~crc;
    }
}
'@

# Stop unless $Data is the exact ROM the patch was made from (CRC32 as MAME lists it)
function Assert-Base([byte[]]$Data, [string]$Crc, [string]$Label) {
    if ([Crc32]::Of($Data, $Data.Length) -ne [Convert]::ToUInt32($Crc, 16)) { throw "$Label is not the expected ROM (need CRC32 $Crc)" }
}

function Read-Varint([byte[]]$P, [ref]$I) {
    [long]$data = 0; [long]$shift = 1
    while ($true) {
        if ($I.Value -ge $P.Length) { throw 'Truncated BPS varint' }
        $x = $P[$I.Value]; $I.Value++
        $data += ($x -band 0x7f) * $shift
        if ($x -band 0x80) { return $data }
        $shift = $shift -shl 7
        $data += $shift
    }
}

# SourceRead, TargetRead and SourceCopy (what build.py writes); checks all three CRC32s
function Apply-Bps([byte[]]$Src, [byte[]]$P) {
    if ($P.Length -lt 19 -or [Text.Encoding]::ASCII.GetString($P, 0, 4) -ne 'BPS1') { throw 'Invalid BPS header' }
    $end = $P.Length - 12
    if ([Crc32]::Of($P, $P.Length - 4) -ne [BitConverter]::ToUInt32($P, $P.Length - 4)) { throw 'BPS patch is corrupt (patch CRC32 mismatch)' }
    $i = 4
    $nSrc = Read-Varint $P ([ref]$i); $nDst = Read-Varint $P ([ref]$i); $meta = Read-Varint $P ([ref]$i); $i += $meta
    $crcSrc = [BitConverter]::ToUInt32($P, $end)
    if ($Src.Length -ne $nSrc -or [Crc32]::Of($Src, $Src.Length) -ne $crcSrc) {
        throw ('the patch was not made for these ROMs (base.bin CRC32 {0:x8} needed)' -f $crcSrc)
    }
    [byte[]]$dst = New-Object byte[] $nDst
    [long]$pos = 0; [long]$rel = 0
    while ($i -lt $end) {
        $cmd = Read-Varint $P ([ref]$i)
        $n = ($cmd -shr 2) + 1
        if ($pos + $n -gt $nDst) { throw 'BPS action writes past the target size' }
        switch ($cmd -band 3) {
            0 { if ($pos + $n -gt $nSrc) { throw 'BPS SourceRead past the source size' }; [Array]::Copy($Src, $pos, $dst, $pos, $n) }
            1 { if ($i + $n -gt $end) { throw 'Truncated BPS TargetRead' }; [Array]::Copy($P, $i, $dst, $pos, $n); $i += $n }
            2 {
                $d = Read-Varint $P ([ref]$i)
                $rel += $(if ($d -band 1) { -($d -shr 1) } else { $d -shr 1 })
                if ($rel -lt 0 -or $rel + $n -gt $nSrc) { throw 'BPS SourceCopy outside the source' }
                [Array]::Copy($Src, $rel, $dst, $pos, $n); $rel += $n
            }
            3 { throw 'Unsupported BPS action (TargetCopy): not a puyo2mdlink patch' }
        }
        $pos += $n
    }
    if ($pos -ne $nDst -or [Crc32]::Of($dst, $dst.Length) -ne [BitConverter]::ToUInt32($P, $end + 4)) {
        throw 'Patched ROM does not match the BPS target CRC32'
    }
    return ,$dst
}

function Read-ZipEntry([System.IO.Compression.ZipArchive]$Archive, [string]$Name) {
    $e = $Archive.Entries | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if (-not $e) { throw "Missing $Name inside $Zip" }
    $ms = New-Object System.IO.MemoryStream
    $s = $e.Open()
    try {
        $s.CopyTo($ms)
        return ,($ms.ToArray())
    } finally {
        $s.Dispose()
        $ms.Dispose()
    }
}

if ($BaseOnly -and $Patch -and -not $Out) { $Out = $Patch; $Patch = '' }   # third name is the output
if ($BaseOnly -and $Out -like '*.bps') { throw "Refusing to write base.bin over $Out (-BaseOnly takes no patch)" }
if (-not $BaseOnly -and -not $Patch) { throw 'Usage: patch.ps1 <md rom> <puyopuy2.zip> <puyo2mdlink-vX.Y.bps> [out.md]  |  patch.ps1 <md rom> <puyopuy2.zip> -BaseOnly [base.bin]' }
$mdPath = (Resolve-Path -LiteralPath $Md).Path
$zipPath = (Resolve-Path -LiteralPath $Zip).Path
$raw = if ($Out) { $Out } else { Join-Path (Split-Path -Parent $mdPath) $(if ($BaseOnly) { 'base.bin' } else { 'Puyo Puyo 2 (Japan) (v1.1) [4P Link].md' }) }
$outFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($raw)
if ($outFull -ieq $mdPath -or $outFull -ieq $zipPath) { throw "Refusing to overwrite an input: $outFull" }

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$mdBytes = [IO.File]::ReadAllBytes($mdPath)
Assert-Base $mdBytes '25b7b2aa' "$Md (Puyo Puyo 2 (Japan) (v1.1))"
$rz = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $ev = Read-ZipEntry $rz 'epr-17241.ic32'
    $od = Read-ZipEntry $rz 'epr-17240.ic31'
} finally { $rz.Dispose() }
Assert-Base $ev '1cad1149' "epr-17241.ic32 in $Zip"
Assert-Base $od 'beecf96d' "epr-17240.ic31 in $Zip"
[byte[]]$base = New-Object byte[] ($mdBytes.Length + $ev.Length + $od.Length)
[Array]::Copy($mdBytes, 0, $base, 0, $mdBytes.Length)
[Array]::Copy($ev, 0, $base, $mdBytes.Length, $ev.Length)
[Array]::Copy($od, 0, $base, $mdBytes.Length + $ev.Length, $od.Length)

if ($BaseOnly) {
    [IO.File]::WriteAllBytes($outFull, $base)
    Write-Host "base.bin written to $outFull (apply the .bps to it with a BPS patcher such as RomPatcher.js)"
} else {
    $patched = Apply-Bps $base ([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Patch).Path))
    [IO.File]::WriteAllBytes($outFull, $patched)
    Write-Host "Patched ROM written to $outFull"
}
