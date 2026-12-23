# Builds trailbackd for the Windows installer and puts it where tauri.windows.conf.json looks:
#   src-tauri\binaries\trailbackd-x86_64-pc-windows-msvc.exe
#   src-tauri\binaries\swift-runtime\*.dll   (the Swift runtime DLLs it needs, found with dumpbin)
# Run it in a "x64 Native Tools" (vcvars64) PowerShell with SDKROOT set. -Sqlite is the folder with sqlite3.h, -SqliteLib the one with sqlite3.lib.
param(
  [Parameter(Mandatory = $true)][string]$Sqlite,
  [Parameter(Mandatory = $true)][string]$SqliteLib
)
$ErrorActionPreference = "Stop"
$app = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $app
$triple = (rustc -vV | Select-String "^host: ").ToString().Substring(6).Trim()

# The manifest makes trailbackd long-path aware (paths over 260 characters, with LongPathsEnabled on).
$manifest = Join-Path $PSScriptRoot "trailbackd.manifest"
swift build --package-path $repo -c release --product trailbackd -Xcc "-I$Sqlite" -Xlinker "-L$SqliteLib" `
  -Xlinker "/MANIFEST:EMBED" -Xlinker "/MANIFESTINPUT:$manifest"
if ($LASTEXITCODE -ne 0) { throw "swift build failed" }

$bin = Join-Path $app "src-tauri\binaries"
$runtimeOut = Join-Path $bin "swift-runtime"
New-Item -ItemType Directory -Force $runtimeOut | Out-Null
# SwiftPM may not manage to make the .build\release link on Windows: ask it where the build went.
$binPath = (swift build --package-path $repo -c release --show-bin-path).Trim()
$exe = Join-Path $binPath "trailbackd.exe"
if (-not (Test-Path $exe)) { throw "trailbackd.exe not found in $binPath" }
Copy-Item $exe (Join-Path $bin "trailbackd-$triple.exe") -Force

# The DLLs trailbackd loads that come with Swift, followed through their own dependencies.
$runtime = Get-ChildItem "$env:LOCALAPPDATA\Programs\Swift\Runtimes\*\usr\bin" -Directory | Sort-Object FullName | Select-Object -Last 1
if (-not $runtime) { throw "Swift runtime not found under $env:LOCALAPPDATA\Programs\Swift\Runtimes" }
$seen = @{}
$queue = New-Object System.Collections.Queue
$queue.Enqueue($exe)
while ($queue.Count -gt 0) {
  $file = $queue.Dequeue()
  $deps = dumpbin /dependents $file | Where-Object { $_ -match '^\s+\S+\.dll\s*$' } | ForEach-Object { $_.Trim() }
  foreach ($dll in $deps) {
    $key = $dll.ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $path = Join-Path $runtime.FullName $dll
    if (Test-Path $path) {
      Copy-Item $path $runtimeOut -Force
      $queue.Enqueue($path)
    }
  }
}
# HEIC: Windows decodes it through WIC and Microsoft's HEVC extension; no HEVC decoder ships with the app (patents).
# Photo similarity: ONNX Runtime beside trailbackd.exe (Windows 11's own System32 copy must not win)
# and the DINOv2-small int8 model under resources\Models. Pinned downloads, kept in a cache.
function Get-Pinned([string]$Url, [string]$Sha256, [string]$Path) {
  if ((Test-Path $Path) -and ((Get-FileHash $Path -Algorithm SHA256).Hash -eq $Sha256.ToUpperInvariant())) { return }
  Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing
  $got = (Get-FileHash $Path -Algorithm SHA256).Hash
  if ($got -ne $Sha256.ToUpperInvariant()) { Remove-Item $Path; throw "Hash mismatch for $Url ($got)" }
}
$cache = Join-Path $bin "download-cache"
New-Item -ItemType Directory -Force $cache | Out-Null
$ortZip = Join-Path $cache "onnxruntime-win-x64-1.29.0.zip"
Get-Pinned "https://github.com/microsoft/onnxruntime/releases/download/v1.29.0/onnxruntime-win-x64-1.29.0.zip" `
  "c9b4b7086b529ad814f428c1bad028e20a25d7dc0699836775faace4ab5b78b2" $ortZip
$ortOut = Join-Path $bin "onnx"
New-Item -ItemType Directory -Force $ortOut | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($ortZip)
try {
  $entry = $zip.Entries | Where-Object { $_.FullName -like "*/lib/onnxruntime.dll" } | Select-Object -First 1
  [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $ortOut "onnxruntime.dll"), $true)
} finally { $zip.Dispose() }
if ((Get-FileHash (Join-Path $ortOut "onnxruntime.dll") -Algorithm SHA256).Hash -ne "69D8E6D3879A3B4001CDC74C8ED9CCC7E7F799A5B847059738323404519EC471") { throw "onnxruntime.dll hash mismatch" }
$models = Join-Path $bin "Models"
New-Item -ItemType Directory -Force $models | Out-Null
Get-Pinned "https://huggingface.co/onnx-community/dinov2-small/resolve/8b1f705a3a7f6f062f6bdd21986c1583d3ef105d/onnx/model_quantized.onnx" `
  "c179f8f7f592449c4c1bca4cd124a7538021428c5ffb89afde9503935b197efb" (Join-Path $models "dinov2-small-int8.onnx")

Write-Output "trailbackd: $(Join-Path $bin "trailbackd-$triple.exe")"
Write-Output "runtime DLLs: $((Get-ChildItem $runtimeOut -Filter *.dll).Count) in $runtimeOut"
