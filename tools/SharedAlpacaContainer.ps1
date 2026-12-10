# Adapt only container selection. _buildMode/BuildMode, settings, dependency downloads,
# compilation and artifact names remain mode-specific. Called after downloading Alpaca v2.11.
# Issue #2 (port of iceland#394): Alpaca's Wait-AlpacaContainerReady has no timeout. It reads logs?tailLines=5000
# and only inspects lines past the count already taken, so a Test job that reconnects to the
# container Default already started replays a log in which "Ready for connections!" never
# appears, and the wait sleeps with no output. A live app-info answer is the service state
# for that reused container. Any wait that still runs fails closed: 10 minutes on Test
# (5 with no new log line) and 20 minutes on Default (10 with no new log line).
$script:BifrostReadyWaitTimeoutMinutes = 10
$script:BifrostReadyWaitStallMinutes = 5

function Update-BifrostAnchoredScript {
    param([string] $Path, [string] $Marker, [string] $Anchor, [string] $Replacement)
    $source = Get-Content -LiteralPath $Path -Raw
    if ($source.Contains($Marker)) { return }
    # The runner checks this script out with CRLF. A multiline anchor would then
    # miss Alpaca's LF files. Compare and write LF, and keep CRLF only when the
    # downloaded script already uses it.
    $sourceLf = $source -replace "`r`n", "`n" -replace "`r", "`n"
    $anchorLf = $Anchor -replace "`r`n", "`n" -replace "`r", "`n"
    $replacementLf = $Replacement -replace "`r`n", "`n" -replace "`r", "`n"
    if ([regex]::Matches($sourceLf, [regex]::Escape($anchorLf)).Count -ne 1) {
        throw "Alpaca script changed: cannot apply the Bifrost container timeout in '$([IO.Path]::GetFileName($Path))'."
    }
    $updated = $sourceLf.Replace($anchorLf, $replacementLf)
    if ($source.Contains("`r`n")) { $updated = $updated -replace "(?<!`r)`n", "`r`n" }
    Set-Content -LiteralPath $Path -Value $updated -Encoding utf8 -NoNewline
}

function global:Invoke-BifrostSkipReplayedReadyLog {
    param([string] $ContainerName, [string] $Token)
    # Only the Test job reuses Default's already-started container. A different id,
    # or a container that does not answer app-info, keeps the bounded log wait.
    if ($env:_buildMode -ne 'Test' -or -not $env:BIFROST_EXPECTED_CONTAINER_ID -or
        $ContainerName -ne $env:BIFROST_EXPECTED_CONTAINER_ID -or
        $env:BIFROST_CONTAINER_ID -ne $env:BIFROST_EXPECTED_CONTAINER_ID) { return $false }
    try {
        $installed = @(Get-AlpacaAppInfo -Token $Token -ContainerName $ContainerName -ErrorAction Stop)
    } catch {
        Write-Host "Bifrost: reused container $ContainerName did not answer the live app-info check ($($_.Exception.GetType().Name)). Using the bounded log wait."
        return $false
    }
    $ready = @($installed | Where-Object { $_.Id -and $_.Version })
    if ($ready.Count -eq 0) {
        Write-Host "Bifrost: reused container $ContainerName app-info listed no installed apps. Using the bounded log wait."
        return $false
    }
    Write-Host "Bifrost: reused container $ContainerName answered the live app-info check ($($ready.Count) installed apps). Not waiting for the replayed 'Ready for connections!' log line."
    return $true
}

function Set-BifrostReadyWaitTimeout {
    param([string] $ScriptsPath)
    $readyPath = Join-Path (Join-Path $ScriptsPath 'Modules') 'Wait-AlpacaContainerReady.psm1'
    if (-not (Test-Path -LiteralPath $readyPath)) { throw "Alpaca script missing for the readiness timeout: $readyPath" }
    $timeout = [double] $script:BifrostReadyWaitTimeoutMinutes
    $stall = [double] $script:BifrostReadyWaitStallMinutes
    $startAnchor = @'
            $takenLines = 0

            if ($InitialSleepSeconds) {
                Write-AlpacaOutput "Wait for container connection ($InitialSleepSeconds sec)"
                Start-Sleep -Seconds $InitialSleepSeconds
            }
'@
    $startReplacement = @"
            `$takenLines = 0
            `$content = @()
            `$bifrostReadyStart = [datetime]::UtcNow; `$bifrostReadyProgress = `$bifrostReadyStart; `$bifrostReadyTaken = 0; `$env:BIFROST_READY_WAIT_EXPIRED = '' # Bifrost readiness timeout start
            `$bifrostSkipReplayedLog = `$false
            `$bifrostSkipCmd = Get-Command -Name Invoke-BifrostSkipReplayedReadyLog -ErrorAction SilentlyContinue
            if (`$bifrostSkipCmd) { try { `$bifrostSkipReplayedLog = [bool](& `$bifrostSkipCmd -ContainerName `$ContainerName -Token `$Token) } catch { `$bifrostSkipReplayedLog = `$false } }
            if (`$bifrostSkipReplayedLog) { `$waitForContainer = `$false } # Bifrost reused container live readiness
            if (`$waitForContainer -and `$InitialSleepSeconds) {
                Write-AlpacaOutput "Wait for container connection (`$InitialSleepSeconds sec)"
                Start-Sleep -Seconds `$InitialSleepSeconds
            }
"@
    Update-BifrostAnchoredScript -Path $readyPath -Marker 'Bifrost readiness timeout start' -Anchor $startAnchor -Replacement $startReplacement
    $pollReplacement = @"
while (`$waitForContainer) {
                if (`$takenLines -gt `$bifrostReadyTaken) { `$bifrostReadyTaken = `$takenLines; `$bifrostReadyProgress = [datetime]::UtcNow } # Bifrost readiness timeout poll
                `$bifrostReadyNow = [datetime]::UtcNow
                if (`$bifrostReadyNow -gt `$bifrostReadyStart.AddMinutes($timeout)) { `$env:BIFROST_READY_WAIT_EXPIRED = "Bifrost: container `$ContainerName was not ready after $timeout minutes. The replayed container log never showed 'Ready for connections!' and the live service check did not show it ready. Failing the job instead of waiting."; `$success = `$false; return }
                if (`$bifrostReadyNow -gt `$bifrostReadyProgress.AddMinutes($stall)) { `$env:BIFROST_READY_WAIT_EXPIRED = "Bifrost: container `$ContainerName readiness wait read no new log line for $stall minutes and never saw 'Ready for connections!' (last tail: `$(@(`$content).Count) lines). The replayed log is not a startup signal. Failing the job instead of waiting."; `$success = `$false; return }
"@
    Update-BifrostAnchoredScript -Path $readyPath -Marker 'Bifrost readiness timeout poll' -Anchor 'while ($waitForContainer) {' -Replacement $pollReplacement
    $endReplacement = @"
if (`$env:BIFROST_READY_WAIT_EXPIRED) { throw `$env:BIFROST_READY_WAIT_EXPIRED } # Bifrost readiness timeout end
            throw "Errors found during container start"
"@
    Update-BifrostAnchoredScript -Path $readyPath -Marker 'Bifrost readiness timeout end' -Anchor 'throw "Errors found during container start"' -Replacement $endReplacement
}

function Initialize-BifrostSharedContainer {
    param([string] $OverridePath, [string] $ScriptsPath, [string] $BackendUrl)
    if ($env:_buildMode -notin @('Default', 'Test')) { throw 'Unsupported shared-container build mode.' }
    $env:ALPACA_BACKEND_URL = $BackendUrl
    if ($env:_buildMode -eq 'Test') {
        $script:BifrostReadyWaitTimeoutMinutes = 10
        $script:BifrostReadyWaitStallMinutes = 5
    } else {
        $script:BifrostReadyWaitTimeoutMinutes = 20
        $script:BifrostReadyWaitStallMinutes = 10
    }
    # Patch before Alpaca imports the readiness module. A later import does not reload it.
    Set-BifrostReadyWaitTimeout -ScriptsPath $ScriptsPath
    Import-Module (Join-Path $ScriptsPath 'Modules/Alpaca.psd1') -Scope Global -DisableNameChecking
    $containers = @(Get-AlpacaContainer -Project $env:_project -Token $env:_token -BuildMode Default)
    if ($containers.Count -ne 1) { throw "Expected exactly one shared Default container; found $($containers.Count). Rerun all jobs to recreate the pair." }
    if ($env:_buildMode -eq 'Test' -and (!$env:BIFROST_EXPECTED_CONTAINER_ID -or $containers[0].Id -ne $env:BIFROST_EXPECTED_CONTAINER_ID)) {
        throw 'Test must reuse the physical container reported by Default. Rerun all jobs if it has been removed.'
    }
    $source = Get-Content -LiteralPath $OverridePath -Raw
    $assignment = '$buildMode = $env:_buildMode'
    if ([regex]::Matches($source, [regex]::Escape($assignment)).Count -ne 1) {
        throw 'Alpaca initialization changed: cannot safely adapt container selection.'
    }
    # This local variable is used only by the container lookup/creation in v2.11.
    # Dependency downloads read _buildMode separately and must continue to use Test.
    $source.Replace($assignment, '$buildMode = ''Default'' # Bifrost shared container') |
        Set-Content -LiteralPath $OverridePath -Encoding utf8
    $env:BIFROST_CONTAINER_ID = [string] $containers[0].Id
    $env:BIFROST_TEST_APP_PUBLISHED = ''
    if ($env:GITHUB_ENV) { Add-Content -Path $env:GITHUB_ENV -Value "BIFROST_CONTAINER_ID=$($env:BIFROST_CONTAINER_ID)" }
    Write-Host "Bifrost shared container: phase=$($env:_buildMode), id=$($env:BIFROST_CONTAINER_ID), container mode=Default."
}

function Read-BifrostCompiledManifest {
    param([string] $Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $offset = -1
    for ($i = 0; $i -lt [Math]::Min($bytes.Length - 4, 65536); $i++) {
        if ($bytes[$i] -eq 0x50 -and $bytes[$i+1] -eq 0x4B -and $bytes[$i+2] -eq 3 -and $bytes[$i+3] -eq 4) { $offset = $i; break }
    }
    if ($offset -lt 0) { throw 'Compiled app has no readable NAVX archive.' }
    $stream = [IO.MemoryStream]::new($bytes, $offset, $bytes.Length - $offset, $false)
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
    try {
        $entry = $zip.GetEntry('NavxManifest.xml')
        if (!$entry) { throw 'Compiled app has no NavxManifest.xml.' }
        $reader = [IO.StreamReader]::new($entry.Open())
        try { return [xml] $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $zip.Dispose(); $stream.Dispose() }
}

function Invoke-BifrostSharedPublish {
    param([hashtable] $Parameters, [scriptblock] $Publisher)
    if ($env:_buildMode -ne 'Test') { Invoke-Command -ScriptBlock $Publisher -ArgumentList $Parameters; return }
    $mainAppId = '4869aee6-da16-4bd0-9fb5-61aaebbc7210'
    $testId = '995fdc2f-1cf0-497a-8c24-73c090da8cfb'
    # AL-Go calls this for dependencies, previous releases and compiled outputs.
    # Only the freshly compiled MainApp can authorize deploying our test app.
    $requested = @(GetAppInfo -AppFiles $Parameters.appFile -compilerFolder (GetCompilerFolder))
    $compiled = @($apps | Where-Object { $_ } | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
    $mainApp = @($requested | Where-Object { $_.Id -eq $mainAppId -and (Resolve-Path -LiteralPath $_.Path).Path -in $compiled })
    $containsTest = @($requested | Where-Object Id -EQ $testId).Count -gt 0
    if ($containsTest -and !$env:BIFROST_TEST_APP_PUBLISHED -and $mainApp.Count -eq 0) {
        throw 'Cannot publish the test app before republishing the freshly compiled Test MainApp.'
    }
    # Publish MainApp separately even if it shares a batch with the test app.
    foreach ($app in $mainApp) {
        $manifest = Read-BifrostCompiledManifest -Path $app.Path
        $grants = @($manifest.SelectNodes("//*[local-name()='InternalsVisibleTo']/*") | ForEach-Object { $_.GetAttribute('Id') })
        if ($testId -notin $grants) { throw 'Test MainApp is missing the compiled internalsVisibleTo grant.' }
        $mainAppParameters = $Parameters.Clone()
        $mainAppParameters.appFile = @($app.Path)
        $mainAppParameters.checkAlreadyInstalled = $false
        $mainAppParameters.ignoreIfAppExists = $false
        Write-Host "Bifrost: republishing Test MainApp $($app.Version) on shared container $($env:ALPACA_CONTAINER_ID), SHA256=$((Get-FileHash -LiteralPath $app.Path -Algorithm SHA256).Hash)."
        Invoke-Command -ScriptBlock $Publisher -ArgumentList $mainAppParameters
        $installed = @(Get-AlpacaAppInfo -Token $env:_token -ContainerName $env:ALPACA_CONTAINER_ID | Where-Object { $_.Id -eq $mainAppId -and [version] $_.Version -eq [version] $app.Version })
        if ($installed.Count -eq 0) { throw 'MainApp was not reported by the container after Test republish.' }
        $env:BIFROST_TEST_APP_PUBLISHED = $env:ALPACA_CONTAINER_ID
        Write-Host 'Bifrost: Test MainApp republish completed; the test app may now be deployed.'
    }
    if ($containsTest -and $env:BIFROST_TEST_APP_PUBLISHED -ne $env:ALPACA_CONTAINER_ID) { throw 'Test MainApp was republished on a different container.' }
    # Alpaca publishes output apps even at the same version via the developer endpoint.
    # Do not send MainApp twice when we have already published it above.
    $remaining = @($requested | Where-Object { $_ -notin $mainApp } | ForEach-Object Path)
    if ($remaining.Count -gt 0) {
        $remainingParameters = $Parameters.Clone()
        $remainingParameters.appFile = $remaining
        Invoke-Command -ScriptBlock $Publisher -ArgumentList $remainingParameters
    }
}
