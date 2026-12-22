<#
.SYNOPSIS
    Fails when the app returns or documents an AL call stack to a caller.

.DESCRIPTION
    Since #138 an error response never carries the call stack: RespondWithLastError and
    "Message Error ori" log it to telemetry (event ORI-BIF-0180) instead. This guard keeps it that way.
    It fails on any line under app/src that

      - adds or replaces a "callstack" property on a JSON object (.Add('callstack' / .Replace('callstack',
        any casing), or
      - puts "callstack" into help text (HelpBuilder.AppendLine).

    The telemetry codeunit (app/src/Setup/Telemetry) is allowed to name the callStack dimension.

.PARAMETER AppFolder
    The AL app folder (default: ../app next to this script).

.PARAMETER SelfTest
    Run synthetic empty-scaffold, invalid-root and populated-app regression cases.

.EXAMPLE
    ./tools/Test-NoClientCallstack.ps1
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
        @{ Name = 'populated-valid'; Files = @{ 'src/Valid.al' = "Result.Add('message', 'safe');" }; Exit = 0; Match = 'No call stack is returned' },
        @{ Name = 'populated-invalid'; Files = @{ 'src/Bad.al' = "Result.Add('callstack', Stack);" }; Exit = 1; Match = 'A call stack is returned' }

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
$telemetryFolder = [System.IO.Path]::GetFullPath((Join-Path $sourceFolder 'Setup/Telemetry'))
$jsonProperty = [regex]::new("\.(Add|Replace)\(\s*'callstack'", 'IgnoreCase')
$helpText = [regex]::new("HelpBuilder\.Append(Line)?\(.*callstack", 'IgnoreCase')

$violations = @()
Get-ChildItem -LiteralPath $sourceFolder -Recurse -Filter '*.al' | ForEach-Object {
    $file = $_
    if ([System.IO.Path]::GetFullPath($file.FullName).StartsWith($telemetryFolder)) {
        return
    }
    $lineNo = 0
    foreach ($line in (Get-Content -LiteralPath $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($jsonProperty.IsMatch($line) -or $helpText.IsMatch($line)) {
            $relative = [System.IO.Path]::GetRelativePath($AppFolder, $file.FullName)
            $violations += "${relative}:${lineNo}: $($line.Trim())"
        }
    }
}

if ($violations.Count -gt 0) {
    Write-Host "::error::A call stack is returned or documented to callers ($($violations.Count) line(s)). Log it with Telemetry ori.LogErrorCallStack instead (#138)."
    $violations | ForEach-Object { Write-Host $_ }
    exit 1
}
Write-Host 'No call stack is returned or documented to callers.'
