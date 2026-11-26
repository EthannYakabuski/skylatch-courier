param(
    [Parameter(Mandatory=$true)][string]$Godot,
    [string]$Python = 'python',
    [ValidateSet('Web','Android','Android Test APK')][string]$Target = 'Web',
    [string]$AndroidTemplate
)
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$buildRoot = Join-Path $projectRoot 'build'
$logRun = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
$logRoot = Join-Path $buildRoot ('logs/' + $logRun)
if (-not (Test-Path -LiteralPath $Godot -PathType Leaf)) { throw 'Pass -Godot with the installed Godot 4.5.1 executable.' }
$godotDirectory = Split-Path -Parent ([IO.Path]::GetFullPath($Godot))
$portable = (Test-Path -LiteralPath (Join-Path $godotDirectory '_sc_')) -or (Test-Path -LiteralPath (Join-Path $godotDirectory '._sc_'))
$androidBuildEnvironment = @{}
if ($Target -ne 'Web') {
    # Keep dependency caches, daemon state and Android preferences private to
    # this project. These values are supplied only to the owned child process;
    # never modify the owner's environment, Gradle settings or SDK installation.
    $gradleUserRoot = [IO.Path]::GetFullPath((Join-Path $buildRoot 'tooling/gradle-user-home'))
    $androidUserRoot = [IO.Path]::GetFullPath((Join-Path $buildRoot 'tooling/android-user-home'))
    [IO.Directory]::CreateDirectory($gradleUserRoot) | Out-Null
    [IO.Directory]::CreateDirectory($androidUserRoot) | Out-Null
    $androidBuildEnvironment['GRADLE_USER_HOME'] = $gradleUserRoot
    $androidBuildEnvironment['ANDROID_USER_HOME'] = $androidUserRoot
    $androidBuildEnvironment['GRADLE_OPTS'] = (($env:GRADLE_OPTS + ' -Dorg.gradle.daemon=false').Trim())
}
$debugSigning = $null
if ($portable -and $Target -ne 'Web') {
    $signingPath = Join-Path $godotDirectory 'editor_data/debug-signing.private.json'
    if (-not (Test-Path -LiteralPath $signingPath -PathType Leaf)) { throw 'This portable Android build needs its private disposable debug-signing configuration.' }
    $debugSigning = Get-Content -LiteralPath $signingPath -Raw | ConvertFrom-Json
    $keyPath = [IO.Path]::GetFullPath([string]$debugSigning.keystore_path)
    $dataRoot = [IO.Path]::GetFullPath((Join-Path $godotDirectory 'editor_data')).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $keyPath.StartsWith($dataRoot,[StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $keyPath -PathType Leaf)) { throw 'Portable debug key must exist inside this private editor_data directory.' }
    if ([string]::IsNullOrWhiteSpace([string]$debugSigning.alias) -or [string]::IsNullOrWhiteSpace([string]$debugSigning.password)) { throw 'Incomplete private debug-signing configuration.' }
}

function Invoke-OwnedGodot([string[]]$Arguments, [string]$Label) {
    [IO.Directory]::CreateDirectory($logRoot) | Out-Null
    $engineLog = [IO.Path]::GetFullPath((Join-Path $logRoot "$Label.engine.log"))
    $engineArguments = @('--log-file', $engineLog) + $Arguments
    # ArgumentList avoids shell interpolation and Windows quote reconstruction.
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = [IO.Path]::GetFullPath($Godot)
    $start.WorkingDirectory = $projectRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($name in $androidBuildEnvironment.Keys) {
        $start.Environment[$name] = [string]$androidBuildEnvironment[$name]
    }
    if ($null -ne $debugSigning) {
        # Process-local official export overrides; never print credentials or
        # copy an owner's global editor/signing settings into this project.
        $start.Environment['GODOT_ANDROID_KEYSTORE_DEBUG_PATH'] = [string]$debugSigning.keystore_path
        $start.Environment['GODOT_ANDROID_KEYSTORE_DEBUG_USER'] = [string]$debugSigning.alias
        $start.Environment['GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD'] = [string]$debugSigning.password
    }
    foreach ($argument in $engineArguments) { $start.ArgumentList.Add($argument) }
    $taskProcess = [Diagnostics.Process]::new()
    $taskProcess.StartInfo = $start
    if (-not $taskProcess.Start()) { throw "Could not start Godot $Label." }
    $stdoutTask = $taskProcess.StandardOutput.ReadToEndAsync()
    $stderrTask = $taskProcess.StandardError.ReadToEndAsync()
    @{pid=$taskProcess.Id; arguments=$engineArguments; engine_log=$engineLog; started_utc=[DateTime]::UtcNow.ToString('o');
        gradle_user_home=$androidBuildEnvironment['GRADLE_USER_HOME']; android_user_home=$androidBuildEnvironment['ANDROID_USER_HOME']} |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $logRoot "$Label-process.json") -Encoding utf8
    while (-not $taskProcess.WaitForExit(55000)) { Write-Output "Godot $Label is running (owned PID $($taskProcess.Id))." }
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    [IO.File]::WriteAllText((Join-Path $logRoot "$Label.stdout.log"), $stdout)
    [IO.File]::WriteAllText((Join-Path $logRoot "$Label.stderr.log"), $stderr)
    $code = $taskProcess.ExitCode
    $taskProcess.Dispose()
    if ($code -ne 0) { throw "Godot $Label failed with exit code $code. See build/logs/." }
    if (-not (Test-Path -LiteralPath $engineLog -PathType Leaf)) { throw "Godot $Label did not create its explicit engine log." }
    $engineOutput = [IO.File]::ReadAllText($engineLog)
    $diagnostics = ($stdout + "`n" + $stderr + "`n" + $engineOutput) -split "`r?`n" | Where-Object {
        $_ -match 'SCRIPT ERROR|Parse Error|Assertion failed|^ERROR:|ObjectDB instances leaked|resources still in use at exit|Pages in use exist at exit' -and
        $_.Trim() -ne 'ERROR: Failed to read the root certificate store.'
    }
    if ($diagnostics) { throw "Godot $Label emitted an error despite exit code zero: $($diagnostics -join ' | ')" }
}

Push-Location $projectRoot
try {
    New-Item -ItemType Directory -Path $logRoot,(Join-Path $buildRoot 'android'),(Join-Path $buildRoot 'site/play') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $buildRoot '.gdignore'), '')
    Invoke-OwnedGodot @('--headless','--editor','--path',$projectRoot,'--import','--quit') 'import'
    if ($Target -eq 'Web') {
        $output = Join-Path $buildRoot 'site/play/index.html'
        Invoke-OwnedGodot @('--headless','--path',$projectRoot,'--export-release','Web',$output) 'export-web'
        & $Python tools/verify_web_export.py build/site/play --output build/web-export-validation.json
        if ($LASTEXITCODE -ne 0) { throw 'Exported Web byte validation failed.' }
    } else {
        if (-not $AndroidTemplate) {
            if ($portable) {
                $AndroidTemplate = Join-Path $godotDirectory 'editor_data/export_templates/4.5.1.stable/android_source.zip'
            } else {
                if (-not $env:APPDATA) { throw 'Pass -AndroidTemplate with the installed Godot android_source.zip.' }
                $AndroidTemplate = Join-Path $env:APPDATA 'Godot/export_templates/4.5.1.stable/android_source.zip'
            }
        }
        & $Python platform/prepare_android.py --template $AndroidTemplate
        if ($LASTEXITCODE -ne 0) { throw 'Android source-template preparation failed.' }
        $filename = if ($Target -eq 'Android') { 'skylatch-courier-debug.aab' } else { 'skylatch-courier-test.apk' }
        $output = Join-Path $buildRoot "android/$filename"
        Invoke-OwnedGodot @('--headless','--path',$projectRoot,'--export-debug',$Target,$output) ($Target.Replace(' ','-'))
        if (-not (Test-Path -LiteralPath $output -PathType Leaf)) { throw 'Godot exited without the requested Android artifact.' }
        & $Python platform/tests/validate_platform.py --artifact $output
        if ($LASTEXITCODE -ne 0) { throw 'Android configuration/native-package validation failed.' }
        & $Python tools/verify_native_alignment.py $output --output "build/android/$filename-alignment.json"
        if ($LASTEXITCODE -ne 0) { throw 'Native 64-bit ELF alignment validation failed.' }
    }
    Get-FileHash -LiteralPath $output -Algorithm SHA256
} finally { Pop-Location }
