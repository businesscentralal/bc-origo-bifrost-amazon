<#
.SYNOPSIS
    Fails when an Icelandic keyword list has fewer entries than the English one.

.DESCRIPTION
    The keyword list of a message type (the KeywordsLbl label of its implementation codeunit) is a comma-joined text that
    the help search ranks by. Its Icelandic translation (the is-IS= text in the Comment of the label, and from there the
    target in "<App>.is-IS.xlf") is joined the same way, so an entry that is dropped in translation takes a search term
    away from the Icelandic caller, and the entries after it no longer line up with the English ones (#695, #698).

    Entries are counted the way the search does (Default Discovery ori, SplitKeywords): split at ",", trim, lower case,
    leave out empty entries and repeats. The guard fails when

      - the is-IS= text of a KeywordsLbl has fewer entries than the English text,
      - a KeywordsLbl has no is-IS= text at all, or
      - the target of a KeywordsLbl unit in the Icelandic xlf has fewer entries than its source
        (the file is checked when it exists; regenerate it with tools/Update-IcelandicXlf.ps1).

    More Icelandic entries than English ones are fine (an integrator may type an English word on purpose, for example
    "delta", next to the Icelandic one).

.PARAMETER AppFolder
    The AL app folder (default: ../app next to this script).

.PARAMETER SelfTest
    Runs the guard against a small synthetic app and checks that it reports a short list, a missing is-IS= text, a list
    that is short only after repeats are removed and a short xlf target, and accepts a list that is as long as, or longer
    than, the English one. Exits 1 when it does not.

.EXAMPLE
    ./tools/Test-IcelandicKeywordCounts.ps1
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

function Assert-KeywordCoverage([string]$Folder, [int]$AlCount, [int]$Checked) {
    if ($AlCount -eq 0 -or $Checked -gt 0) { return }
    # A registration-only scaffold has no message types or keyword lists yet.
    # Keep the empty-scan failure for apps that declare message types or implementations.
    $messageTypes = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -Filter '*.al' -ErrorAction Stop | Where-Object {
        $source = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8
        $source -match '(?s)\bimplements\b[^{}]*"Msg (Interface|Discovery) ori"|\bextends\s+"Message Type ori"'
    })
    if ($messageTypes.Count -gt 0) {
        throw "No KeywordsLbl found under $Folder although message types are declared - the guard checked nothing."
    }
    Write-Host 'No message types are declared; keyword translation coverage is not applicable to this scaffold.'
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
        @{ Name = 'populated-valid'; Files = @{ 'src/Valid.al' = "KeywordsLbl: Label 'a, b', Comment = 'is-IS=x, y';" }; Exit = 0; Match = 'Every Icelandic keyword list' },
        @{ Name = 'populated-invalid'; Files = @{ 'src/Bad.al' = "KeywordsLbl: Label 'a, b', Comment = 'is-IS=x';" }; Exit = 1; Match = 'Icelandic keyword list' }
        ,@{ Name = 'registration-only'; Files = @{ 'src/Registration.al' = 'codeunit 1 "Registration ori" { }' }; Exit = 0; Match = 'No message types are declared' }
        ,@{ Name = 'no-keywords-enum'; Files = @{ 'src/NoKeywords.al' = 'enumextension 2 "Types ori" extends "Message Type ori" { }' }; Exit = 1; Match = 'No KeywordsLbl found' }
        ,@{ Name = 'no-keywords-impl'; Files = @{ 'src/NoKeywords.al' = 'codeunit 2 "Impl ori" implements "Msg Interface ori", "Msg Discovery ori" { }' }; Exit = 1; Match = 'No KeywordsLbl found' }
        ,@{ Name = 'hidden-no-keywords-enum'; Src = $true; Files = @{ 'src/.hidden/Types.al' = 'enumextension 2 "Types ori" extends "Message Type ori" { }' }; Exit = 1; Match = 'No KeywordsLbl found' }
        ,@{ Name = 'outside-with-src'; Src = $true; Files = @{ 'other/NoKeywords.al' = 'enumextension 2 "Types ori" extends "Message Type ori" { }' }; Exit = 1; Match = 'No KeywordsLbl found' }
        ,@{ Name = 'empty-with-bad-xlf'; Files = @{ 'Translations/T.is-IS.xlf' = '<xliff><file><body><trans-unit id="u1"><source>a, b</source><target>x</target><note>NamedType KeywordsLbl</note></trans-unit></body></file></xliff>' }; Exit = 1; Match = 'Icelandic keyword list' }
        ,@{ Name = 'empty-with-good-xlf'; Files = @{ 'Translations/T.is-IS.xlf' = '<xliff><file><body><trans-unit id="u1"><source>a, b</source><target>x, y</target><note>NamedType KeywordsLbl</note></trans-unit></body></file></xliff>' }; Exit = 0; Match = '1 in the xlf' }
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


# One declaration per line: KeywordsLbl: Label '<English>', Comment = 'is-IS=<Icelandic>';  ('' is an escaped quote)
$declaration = [regex]::new("KeywordsLbl\s*:\s*Label\s+'(?<en>(?:[^']|'')*)'(?<rest>.*);\s*$")
$icelandic = [regex]::new("is-IS=(?<is>(?:[^']|'')*)'")
$unitPattern = [regex]::new('(?s)<trans-unit id="(?<id>[^"]+)"[^>]*>(?<body>.*?)</trans-unit>')

function Get-KeywordCount([string]$Text) {
    $terms = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($part in $Text.Split(',')) {
        $term = $part.Trim().ToLowerInvariant()
        if ($term -ne '') { [void]$terms.Add($term) }
    }
    return $terms.Count
}

function Find-ShortKeywordLists([string]$Folder) {
    $violations = New-Object 'System.Collections.Generic.List[string]'
    $checked = 0
    foreach ($file in Get-ChildItem -LiteralPath $Folder -Recurse -Filter '*.al') {
        $relative = [System.IO.Path]::GetRelativePath($Folder, $file.FullName).Replace('\', '/')
        $lineNo = 0
        foreach ($line in Get-Content -LiteralPath $file.FullName -Encoding UTF8) {
            $lineNo++
            $m = $declaration.Match($line)
            if (-not $m.Success) { continue }
            $checked++
            $english = $m.Groups['en'].Value.Replace("''", "'")
            $is = $icelandic.Match($m.Groups['rest'].Value)
            if (-not $is.Success) {
                $violations.Add("${relative}:${lineNo}: KeywordsLbl has no is-IS= text")
                continue
            }
            $nEn = Get-KeywordCount $english
            $nIs = Get-KeywordCount ($is.Groups['is'].Value.Replace("''", "'"))
            if ($nIs -lt $nEn) {
                $violations.Add("${relative}:${lineNo}: the Icelandic keyword list has $nIs entries, the English one has $nEn")
            }
        }
    }
    return [pscustomobject]@{ Checked = $checked; Violations = $violations }
}

function Find-ShortKeywordTargets([string]$XlfPath) {
    $violations = New-Object 'System.Collections.Generic.List[string]'
    $checked = 0
    if (-not (Test-Path -LiteralPath $XlfPath)) { return [pscustomobject]@{ Checked = 0; Violations = $violations } }
    $text = Get-Content -LiteralPath $XlfPath -Raw -Encoding UTF8
    foreach ($unit in $unitPattern.Matches($text)) {
        $body = $unit.Groups['body'].Value
        if ($body -notmatch 'NamedType KeywordsLbl') { continue }
        $source = [regex]::Match($body, '(?s)<source>(?<s>.*?)</source>')
        $target = [regex]::Match($body, '(?s)<target[^>]*>(?<t>.*?)</target>')
        if (-not $source.Success) { continue }
        $checked++
        $note = [regex]::Match($body, 'Xliff Generator[^>]*>(?<n>[^<]*)</note>').Groups['n'].Value
        if (-not $target.Success) {
            $violations.Add("$($unit.Groups['id'].Value) ($note): no Icelandic target")
            continue
        }
        $nSource = Get-KeywordCount $source.Groups['s'].Value
        $nTarget = Get-KeywordCount $target.Groups['t'].Value
        if ($nTarget -lt $nSource) {
            $violations.Add("$($unit.Groups['id'].Value) ($note): the Icelandic target has $nTarget entries, the source has $nSource")
        }
    }
    return [pscustomobject]@{ Checked = $checked; Violations = $violations }
}

function Invoke-SelfTest {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("kwcount-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root | Out-Null
    try {
        $files = @{
            'Ok.al'        = "        KeywordsLbl: Label 'a, b, c', Comment = 'is-IS=x, y, z';"
            'Longer.al'    = "        KeywordsLbl: Label 'delta, b', Comment = 'is-IS=delta, delta samstilling, b';"
            'Short.al'     = "        KeywordsLbl: Label 'a, b, c', Comment = 'is-IS=x, y';"
            'NoIs.al'      = "        KeywordsLbl: Label 'a, b', Locked = true;"
            'Repeats.al'   = "        KeywordsLbl: Label 'a, b, c', Comment = 'is-IS=x, y, Y, x ';"
            'Apostrophe.al' = "        KeywordsLbl: Label 'it''s a, b', Comment = 'is-IS=x, y';"
        }
        foreach ($name in $files.Keys) { Set-Content -LiteralPath (Join-Path $root $name) -Value $files[$name] -Encoding UTF8 }
        $result = Find-ShortKeywordLists $root
        $expected = @('Short.al', 'NoIs.al', 'Repeats.al')
        $failures = New-Object 'System.Collections.Generic.List[string]'
        if ($result.Checked -ne 6) { $failures.Add("expected 6 declarations, found $($result.Checked)") }
        foreach ($name in $expected) {
            if (-not ($result.Violations | Where-Object { $_ -like "$name*" })) { $failures.Add("did not report $name") }
        }
        foreach ($name in 'Ok.al', 'Longer.al', 'Apostrophe.al') {
            if ($result.Violations | Where-Object { $_ -like "$name*" }) { $failures.Add("reported $name, which is fine") }
        }

        $xlf = Join-Path $root 'T.is-IS.xlf'
        $units = @(
            '<trans-unit id="u1"><source>a, b, c</source><target>x, y</target><note from="Xliff Generator" annotates="general" priority="3">Codeunit One - Method GetKeywords - NamedType KeywordsLbl</note></trans-unit>',
            '<trans-unit id="u2"><source>a, b</source><target>x, y</target><note from="Xliff Generator" annotates="general" priority="3">Codeunit Two - Method GetKeywords - NamedType KeywordsLbl</note></trans-unit>',
            '<trans-unit id="u3"><source>a, b, c</source><target>x</target><note from="Xliff Generator" annotates="general" priority="3">Codeunit Three - Method GetCaption - NamedType CaptionLbl</note></trans-unit>'
        )
        Set-Content -LiteralPath $xlf -Value ('<xliff><file><body>' + ($units -join '') + '</body></file></xliff>') -Encoding UTF8
        $xr = Find-ShortKeywordTargets $xlf
        if ($xr.Checked -ne 2) { $failures.Add("expected 2 keyword units in the xlf, found $($xr.Checked)") }
        if (-not ($xr.Violations | Where-Object { $_ -like 'u1*' })) { $failures.Add('did not report the short xlf target u1') }
        if ($xr.Violations | Where-Object { $_ -like 'u2*' -or $_ -like 'u3*' }) { $failures.Add('reported a unit that is fine (u2) or not a keyword list (u3)') }

        if ($failures.Count -gt 0) {
            $failures | ForEach-Object { Write-Host "SELF-TEST FAILED: $_" }
            exit 1
        }
        Write-Host 'Self-test passed: short lists, a missing is-IS= text, repeats and a short xlf target are reported; longer and equal lists are accepted.'
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($SelfTest) { Invoke-SelfTest; Invoke-ScaffoldSelfTest; exit 0 }

$inventory = Get-AppSourceInventory $AppFolder
if ($inventory.AlCount -eq 0) { Write-Host 'Verified empty scaffold: 0 AL source files; 0 applicable source checks; checking XLF targets.' }
$sourceResult = Find-ShortKeywordLists $AppFolder
$translations = Join-Path $AppFolder 'Translations'
$xlfPath = if (Test-Path -LiteralPath $translations) {
    Get-ChildItem -LiteralPath $translations -File -Filter '*.is-IS.xlf' -ErrorAction Stop | Select-Object -First 1
}
$xlfResult = if ($xlfPath) { Find-ShortKeywordTargets $xlfPath.FullName } else { [pscustomobject]@{ Checked = 0; Violations = @() } }

Assert-KeywordCoverage $AppFolder $inventory.AlCount $sourceResult.Checked
$all = @($sourceResult.Violations) + @($xlfResult.Violations)
if ($all.Count -gt 0) {
    Write-Host "$($all.Count) Icelandic keyword list(s) have fewer entries than the English one:"
    $all | ForEach-Object { Write-Host "  $_" }
    Write-Host 'Give every English keyword an Icelandic entry (a different word is fine), then run tools/Update-IcelandicXlf.ps1.'
    exit 1
}
Write-Host "Every Icelandic keyword list has at least as many entries as the English one ($($sourceResult.Checked) in the source, $($xlfResult.Checked) in the xlf)."
