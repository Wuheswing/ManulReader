param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][ValidatePattern('^(sha256:)?[0-9a-fA-F]{64}$')][string]$Digest
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $root 'MochiShelf.ipa'
$stage = Join-Path $root ([IO.Path]::GetRandomFileName())
if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne ($Digest -replace '^sha256:', '')) {
    throw 'GitHub artifact SHA-256 mismatch.'
}
try {
    $zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Archive).Path)
    try {
        $entries = @($zip.Entries | Where-Object { $_.FullName -match '^MochiShelf(-[0-9]+-unsigned)?\.ipa$' })
        if ($entries.Count -ne 1) { throw 'Expected one MochiShelf IPA.' }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], $stage)
    } finally { $zip.Dispose() }
    $ipa = [IO.Compression.ZipFile]::OpenRead($stage)
    try {
        foreach ($name in 'Info.plist','MochiShelf','Assets.car','Jackets.png') {
            if ($ipa.GetEntry("Payload/MochiShelf.app/$name").Length -le 0) {
                throw "Missing app file: $name"
            }
        }
    } finally { $ipa.Dispose() }
    if (Test-Path -LiteralPath $target) {
        [IO.File]::Replace($stage, $target, [NullString]::Value)
    } else {
        [IO.File]::Move($stage, $target)
    }
    Get-FileHash -LiteralPath $target -Algorithm SHA256
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force }
}
