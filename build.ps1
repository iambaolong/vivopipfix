param(
    [string]$OutName = "VivoPipFix",
    [string]$JbrHome = "C:\Program Files\Android\Android Studio\jbr",
    [string]$Sdk = "",
    # 默认用 Android 17 / API 37 平台编译
    [string]$Platform = "android-37.0",
    [string]$BuildTools = "36.0.0"
)
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $Sdk) { $Sdk = Join-Path $env:LOCALAPPDATA "Android\Sdk" }
$JbrBin     = Join-Path $JbrHome "bin"
$Bt         = Join-Path $Sdk "build-tools\$BuildTools"
$AndroidJar = Join-Path $Sdk "platforms\$Platform\android.jar"
$ApiJar     = Join-Path $Root "libs\libxposed-api.jar"

foreach ($p in @($JbrBin, $Bt, $AndroidJar, $ApiJar)) {
    if (-not (Test-Path $p)) {
        throw "缺少依赖: $p（可用 -JbrHome / -Sdk / -Platform / -BuildTools 指定实际路径）"
    }
}
Write-Host ("== platform: " + $Platform + "  build-tools: " + $BuildTools) -ForegroundColor Cyan

$Build = Join-Path $Root "build"
$Dist  = Join-Path $Root "dist"
$Ks    = Join-Path $Root "debug.keystore"

Write-Host "== clean" -ForegroundColor Cyan
if (Test-Path $Build) { Remove-Item -Recurse -Force $Build }
New-Item -ItemType Directory -Force $Build, $Dist | Out-Null

$env:JAVA_HOME = $JbrHome
$env:Path = "$JbrBin;" + $env:Path

Write-Host "== javac" -ForegroundColor Cyan
$Sources = @(Get-ChildItem -Recurse -Filter *.java (Join-Path $Root "src") | ForEach-Object { $_.FullName })
$Classes = Join-Path $Build "classes"
New-Item -ItemType Directory -Force $Classes | Out-Null
& (Join-Path $JbrBin "javac.exe") --release 17 -nowarn -encoding UTF-8 `
    -cp "$ApiJar;$AndroidJar" -d $Classes $Sources
if ($LASTEXITCODE -ne 0) { throw "javac failed" }

Write-Host "== d8" -ForegroundColor Cyan
$Dex = Join-Path $Build "dex"
New-Item -ItemType Directory -Force $Dex | Out-Null
$ClassFiles = @(Get-ChildItem -Recurse -Filter *.class $Classes | ForEach-Object { $_.FullName })
& (Join-Path $Bt "d8.bat") --release --lib $AndroidJar --min-api 29 --output $Dex @ClassFiles
if ($LASTEXITCODE -ne 0) { throw "d8 failed" }

Write-Host "== aapt2" -ForegroundColor Cyan
$ResZip = Join-Path $Build "res.zip"
& (Join-Path $Bt "aapt2.exe") compile --dir (Join-Path $Root "res") -o $ResZip
if ($LASTEXITCODE -ne 0) { throw "aapt2 compile failed" }
$BaseApk = Join-Path $Build "base.apk"
& (Join-Path $Bt "aapt2.exe") link -o $BaseApk -I $AndroidJar `
    --manifest (Join-Path $Root "AndroidManifest.xml") -R $ResZip --auto-add-overlay
if ($LASTEXITCODE -ne 0) { throw "aapt2 link failed" }

Write-Host "== pack dex + META-INF/xposed" -ForegroundColor Cyan
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Add-ZipEntry([string]$ZipPath, [string]$SrcFile, [string]$EntryName, $Level) {
    $zip = [System.IO.Compression.ZipFile]::Open($ZipPath, 'Update')
    try {
        $old = $zip.GetEntry($EntryName)
        if ($old) { $old.Delete() }
        $entry = $zip.CreateEntry($EntryName, $Level)
        $out = $entry.Open()
        $in = [System.IO.File]::OpenRead($SrcFile)
        try { $in.CopyTo($out) } finally { $in.Close(); $out.Close() }
    } finally { $zip.Dispose() }
}
Add-ZipEntry $BaseApk (Join-Path $Dex "classes.dex") "classes.dex" ([System.IO.Compression.CompressionLevel]::Optimal)
foreach ($f in Get-ChildItem (Join-Path $Root "META-INF\xposed") -File) {
    Add-ZipEntry $BaseApk $f.FullName ("META-INF/xposed/" + $f.Name) ([System.IO.Compression.CompressionLevel]::Optimal)
}

Write-Host "== zipalign" -ForegroundColor Cyan
$Unaligned = Join-Path $Build "unaligned.apk"
$Aligned = Join-Path $Build "aligned.apk"
Move-Item $BaseApk $Unaligned
& (Join-Path $Bt "zipalign.exe") -f -p 4 $Unaligned $Aligned
if ($LASTEXITCODE -ne 0) { throw "zipalign failed" }

Write-Host "== sign" -ForegroundColor Cyan
# 仓库内的 debug.keystore 仅用于让所有构建产出同一签名，便于覆盖安装；不要用它签发布任何正式应用。
if (-not (Test-Path $Ks)) {
    & (Join-Path $JbrBin "keytool.exe") -genkeypair -keystore $Ks -alias androiddebugkey `
        -storepass android -keypass android -keyalg RSA -keysize 2048 -validity 10000 `
        -dname "CN=Android Debug,O=Android,C=US"
    if ($LASTEXITCODE -ne 0) { throw "keytool failed" }
}
$Out = Join-Path $Dist "$OutName.apk"
if (Test-Path $Out) { Remove-Item -Force $Out }
& (Join-Path $Bt "apksigner.bat") sign --ks $Ks --ks-pass pass:android --key-pass pass:android `
    --out $Out $Aligned
if ($LASTEXITCODE -ne 0) { throw "apksigner failed" }
& (Join-Path $Bt "apksigner.bat") verify $Out
if ($LASTEXITCODE -ne 0) { throw "apksigner verify failed" }

Write-Host ("== OK: " + $Out + " (" + (Get-Item $Out).Length + " bytes)") -ForegroundColor Green
