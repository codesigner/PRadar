param(
    [string]$Dotnet = "dotnet",
    [switch]$SkipInstaller,
    [switch]$SkipTests
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)
New-Item -Force -ItemType Directory build | Out-Null

function Expand-PRadarDependency([string]$Name,[string]$Url,[string]$Hash) {
    $zip = "$PWD\build\$Name.zip"
    if (!(Test-Path $zip) -or (Get-FileHash $zip).Hash -ne $Hash) {
        Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing
    }
    if ((Get-FileHash $zip).Hash -ne $Hash) { throw "Unexpected checksum for $Name" }
    Expand-Archive -Path $zip -DestinationPath "build\$Name" -Force
}

Expand-PRadarDependency python "https://www.python.org/ftp/python/3.14.3/python-3.14.3-embed-amd64.zip" "AD4961A479DEDBEB7C7D113253F8DB1B1935586B73C27488712BEEC4F2C894E6"
Add-Content -Path build\python\python314._pth -Value ".." -Encoding ascii
$version = ([xml](Get-Content windows\PRadar.csproj -Raw)).Project.PropertyGroup.Version
$dist = "$PWD\build\PRadar-$version-win-x64"
& $Dotnet publish windows\PRadar.csproj -c Release -r win-x64 --self-contained true -o $dist
if ($LASTEXITCODE) { throw "Windows publish failed" }
# Keep the runtime and library redistribution notices with the portable copy too.
$assets = Get-Content windows\obj\project.assets.json -Raw | ConvertFrom-Json
$root = @($assets.packageFolders.PSObject.Properties.Name)[0]
$packages = @($assets.libraries.PSObject.Properties.Value.path)
$config = Get-Content "$dist\PRadar.runtimeconfig.json" -Raw | ConvertFrom-Json
foreach ($runtime in $config.runtimeOptions.includedFrameworks) {
    $packages += "$($runtime.name).Runtime.win-x64/$($runtime.version)"
}
foreach ($package in $packages) {
    $folder = Join-Path $root $package
    $dest = Join-Path "$dist\licenses" $package
    New-Item -ItemType Directory -Force $dest | Out-Null
    Get-ChildItem $folder -File | Where-Object Name -Match '^(LICENSE|NOTICE|THIRD-PARTY-NOTICES)' | Copy-Item -Destination $dest
}
& "$dist\python\python.exe" -B -X utf8 -c "import feed, service, github_feed, ssl; print(feed.__file__, ssl.OPENSSL_VERSION)"
if ($LASTEXITCODE) { throw "Bundled feed failed to load" }
if (!$SkipTests) {
    & "$dist\python\python.exe" -B -X utf8 -m unittest discover -s "$PWD/tests/shared" -p "test_*.py"
    if ($LASTEXITCODE) { throw "Python tests failed" }
    & $Dotnet run --project tests\windows\accounts\AccountTests.csproj
    if ($LASTEXITCODE) { throw "Offline account integration failed" }
    & $Dotnet run --project tests\windows\dock\DockTests.csproj
    if ($LASTEXITCODE) { throw "Native window tests failed" }
    foreach ($pair in ("zh-Hans,light","en,dark","zh-Hant,dark")) {
        $lang,$theme = $pair.Split(",")
        $env:PRADAR_TEST_OUTPUT = "$PWD\build\checks-$lang"
        New-Item -Force -ItemType Directory $env:PRADAR_TEST_OUTPUT | Out-Null
        $failure = Join-Path $env:PRADAR_TEST_OUTPUT "failure.txt"
        if (Test-Path -LiteralPath $failure) { Clear-Content -LiteralPath $failure }
        $smoke = Start-Process -FilePath "$dist\PRadar.exe" -ArgumentList "--smoke-test","--$lang","--$theme" -WindowStyle Hidden -PassThru
        if (!$smoke.WaitForExit(45000) -or $smoke.ExitCode -ne 0) { throw "Smoke test failed ($pair), see $env:PRADAR_TEST_OUTPUT" }
        Write-Host "Passed UI checks ($pair)"
    }
}
if (!$SkipInstaller) {
    Expand-PRadarDependency inno "https://api.nuget.org/v3-flatcontainer/tools.innosetup/6.7.3/tools.innosetup.6.7.3.nupkg" "F780898E402FF80612CC8D9FCB8C6E02932BD1CB4C900FFDAA31F9341CFB49F4"
    & build\inno\tools\ISCC.exe /Qp windows\Setup.iss
    if ($LASTEXITCODE) { throw "Inno Setup compilation failed" }
    Get-FileHash build\PRadar-*-Setup.exe
}
