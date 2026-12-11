<#
.SYNOPSIS
    Fails when the app applies a caller's tableView without validating it first.

.DESCRIPTION
    Record.SetView and RecordRef.SetView silently ignore a field name that does not exist, so a
    mistyped filter widens the result instead of failing (#78, #139). Every SetView on a value that
    is not a string literal must therefore sit in a procedure that also calls ValidateTableView or
    ApplyTableView ("Message Argument ori"), which answer InvalidFilterField and fail closed.

    The guard reads every .al file under app/src, splits it into procedures and fails on any
    procedure that calls .SetView( with a non-literal argument and has neither call. A SetView whose
    argument the caller has already validated is allowed when the line above it carries the marker
    comment "// tableView validated by the caller".

.PARAMETER AppFolder
    The AL app folder (default: ../app next to this script).

.PARAMETER SelfTest
    Run synthetic empty-scaffold, invalid-root and populated-app regression cases.

.EXAMPLE
    ./tools/Test-ValidatedTableView.ps1
#>
param(
    [string]$AppFolder = (Join-Path $PSScriptRoot '..\app'),
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

# Only a readable, valid app with no AL anywhere is an empty scaffold.
# Keep this local to each guard so the scripts remain independently runnable.
function Get-AppSourceInventory([string]$Folder) {
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "App folder not found: $Folder" }
    $manifestPath = Join-Path $Folder 'app.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    $appId = [guid]::Empty
    $appVersion = $null
    if (-not $manifest -or
        -not [guid]::TryParse([string]$manifest.id, [ref]$appId) -or
        -not [version]::TryParse([string]$manifest.version, [ref]$appVersion) -or
        [string]::IsNullOrWhiteSpace([string]$manifest.name) -or
        [string]::IsNullOrWhiteSpace([string]$manifest.publisher)) {
        throw "Invalid app manifest: $manifestPath"
    }
    # Force includes hidden source; errors must terminate, never imply zero files.
    $entries = @(Get-ChildItem -LiteralPath $Folder -Recurse -Force -ErrorAction Stop)
    if ($entries | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) {
        throw "Cannot verify source inventory through linked entries: $Folder"
    }
    $alFiles = @($entries | Where-Object { -not $_.PSIsContainer -and $_.Extension -ieq '.al' })
    $sourceFolder = Join-Path $Folder 'src'
    if ($alFiles.Count -gt 0 -and -not (Test-Path -LiteralPath $sourceFolder -PathType Container)) {
        throw "Populated app is missing its source directory: $sourceFolder"
    }
    if ((Test-Path -LiteralPath $sourceFolder) -and -not (Test-Path -LiteralPath $sourceFolder -PathType Container)) {
        throw "Source path is not a directory: $sourceFolder"
    }
    return [pscustomobject]@{ AlCount = $alFiles.Count }
}

function Invoke-ScaffoldSelfTest {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('scaffold-guard-' + [guid]::NewGuid().ToString('N'))
    $manifest = '{"id":"11111111-1111-1111-1111-111111111111","name":"Fixture","publisher":"Test","version":"1.0.0.0"}'
    $cases = @(
        @{ Name = 'absent-src'; Files = @{}; Exit = 0; Match = '0 AL source files' },
        @{ Name = 'empty-src'; Files = @{}; Src = $true; Exit = 0; Match = '0 AL source files' },
        @{ Name = 'missing-root'; Missing = $true; Exit = 1; Match = 'App folder not found' },
        @{ Name = 'missing-manifest'; NoManifest = $true; Exit = 1; Match = 'app.json' },
        @{ Name = 'invalid-json'; Manifest = '{'; Exit = 1; Match = 'JSON' },
        @{ Name = 'invalid-manifest'; Manifest = '{}'; Exit = 1; Match = 'Invalid app manifest' },
        @{ Name = 'src-file'; Files = @{ 'src' = 'not a directory' }; Exit = 1; Match = 'Source path is not a directory' },
        @{ Name = 'outside-src'; Files = @{ 'other/Nested.al' = 'codeunit 1 Fixture {}' }; Exit = 1; Match = 'missing its source directory' },
        @{ Name = 'hidden-source'; Files = @{ '.hidden/Nested.al' = 'codeunit 1 Fixture {}' }; Exit = 1; Match = 'missing its source directory' },
        @{ Name = 'populated-valid'; Files = @{ 'src/Valid.al' = "procedure Run()`nValidateTableView(View);`nRec.SetView(View);" }; Exit = 0; Match = 'Every applied tableView' },
        @{ Name = 'populated-invalid'; Files = @{ 'src/Bad.al' = "procedure Run()`nRec.SetView(View);" }; Exit = 1; Match = 'A tableView is applied without' }

    )
    $passed = 0
    try {
        foreach ($case in $cases) {
            $folder = Join-Path $root $case.Name
            if (-not $case.Missing) {
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
                if (-not $case.NoManifest) {
                    $json = if ($case.ContainsKey('Manifest')) { $case.Manifest } else { $manifest }
                    Set-Content -LiteralPath (Join-Path $folder 'app.json') -Value $json -Encoding UTF8
                }
                if ($case.Src) { New-Item -ItemType Directory -Path (Join-Path $folder 'src') | Out-Null }
                foreach ($relative in $case.Files.Keys) {
                    $file = Join-Path $folder $relative
                    New-Item -ItemType Directory -Path (Split-Path $file) -Force | Out-Null
                    Set-Content -LiteralPath $file -Value $case.Files[$relative] -Encoding UTF8
                }
            }
            $output = & (Join-Path $PSHOME 'pwsh') -NoLogo -NoProfile -File $PSCommandPath -AppFolder $folder 2>&1 | Out-String
            $code = $LASTEXITCODE
            if ($code -ne $case.Exit -or $output -notmatch $case.Match) {
                throw "SelfTest $($case.Name): expected exit $($case.Exit) and '$($case.Match)', got exit $code : $output"
            }
            $passed++
        }
        Write-Host "Scaffold self-test: $passed passed, 0 failed, 0 skipped."
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

if ($SelfTest) { Invoke-ScaffoldSelfTest; exit 0 }
$inventory = Get-AppSourceInventory $AppFolder
if ($inventory.AlCount -eq 0) {
    Write-Host 'Verified empty scaffold: 0 AL source files; 0 applicable source checks.'
    exit 0
}
$sourceFolder = Join-Path $AppFolder 'src'
$procedureStart = [regex]::new('^\s*(\[[^\]]*\]\s*)*((local|internal|protected)\s+)?(procedure|trigger)\s', 'IgnoreCase')
$setView = [regex]::new("\.SetView\(\s*(?!'[^']*'\s*\))", 'IgnoreCase')
$validation = [regex]::new('\b(ValidateTableView|ApplyTableView)\(', 'IgnoreCase')
$marker = [regex]::new('//\s*tableView validated by the caller', 'IgnoreCase')

$violations = @()
Get-ChildItem -LiteralPath $sourceFolder -Recurse -Filter '*.al' | ForEach-Object {
    $file = $_
    $lines = @(Get-Content -LiteralPath $file.FullName -Encoding UTF8)
    $relative = [System.IO.Path]::GetRelativePath($AppFolder, $file.FullName)

    # Collect procedures as [start, end) line ranges.
    $starts = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($procedureStart.IsMatch($lines[$i])) { $starts += $i }
    }
    for ($p = 0; $p -lt $starts.Count; $p++) {
        $from = $starts[$p]
        $to = if ($p + 1 -lt $starts.Count) { $starts[$p + 1] } else { $lines.Count }
        $body = $lines[$from..($to - 1)]
        $validated = ($body | Where-Object { $validation.IsMatch($_) }).Count -gt 0
        for ($i = $from; $i -lt $to; $i++) {
            if (-not $setView.IsMatch($lines[$i])) { continue }
            if ($lines[$i].TrimStart().StartsWith('//')) { continue }
            if ($validated) { continue }
            if ($i -gt 0 -and $marker.IsMatch($lines[$i - 1])) { continue }
            $violations += "${relative}:$($i + 1): $($lines[$i].Trim())"
        }
    }
}

if ($violations.Count -gt 0) {
    Write-Host "::error::A tableView is applied without ValidateTableView/ApplyTableView ($($violations.Count) line(s)). Validate it first so an unknown field fails closed (#139)."
    $violations | ForEach-Object { Write-Host $_ }
    exit 1
}
Write-Host 'Every applied tableView is validated first.'
