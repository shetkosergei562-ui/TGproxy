$ErrorActionPreference = 'Stop'

if (![Environment]::Is64BitProcess) {
    throw 'Запустите сборку в 64-разрядном Windows PowerShell.'
}

$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'Не найден компилятор .NET Framework.' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$version = '1.8.71'
$files = [ordered]@{
    'libcrypto-3-x64.dll' = '4AF95F1D619DA2B541E8A4AD2A9536DF7ECBB305D7C03D45757FA1994BDBE6CD'
    'libssl-3-x64.dll' = '950C90E9989068FBF471C474DFFB2CE0DD9E2B49C5ADBD6218430910C04ABE43'
    'libz.dll' = '474A109AC4D001296E54B6A792D78F7B0AEE11EC1B0CF5BED5411B15E6B4574B'
    'tdjson.dll' = '468A07D3D597F602D9FADF8233D7B95058320A018672F19B4B61E863BD3C9879'
}

$work = Join-Path $PSScriptRoot ('dist\build-' + [guid]::NewGuid().ToString('N'))
$package = Join-Path $work 'app'
$support = Join-Path $package 'support'
$native = Join-Path $support 'tdlib'
New-Item -Path $native -ItemType Directory -Force | Out-Null

$download = Join-Path $work 'tdlib.nupkg'
$source = "https://api.nuget.org/v3-flatcontainer/tdlib.native.win-x64/$version/tdlib.native.win-x64.$version.nupkg"
Invoke-WebRequest -Uri $source -UseBasicParsing -TimeoutSec 90 -OutFile $download
$nuget = [IO.Compression.ZipFile]::OpenRead($download)
try {
    foreach ($name in $files.Keys) {
        $entry = $nuget.GetEntry("runtimes/win-x64/native/$name")
        if (!$entry) { throw "В пакете TDLib отсутствует $name." }
        $target = Join-Path $native $name
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target)
        if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $files[$name]) {
            throw "Контрольная сумма $name не совпала."
        }
    }
} finally {
    $nuget.Dispose()
}
# Retain the unpacked app for testing and omit the download from the release ZIP.
foreach ($name in 'TGproxy.cs','TGproxy.ico','Refresh.ps1','ProxyTest.ps1','TcpProbeQueue.cs') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "support\$name") -Destination $support
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'support\tdlib\LICENSE.txt') -Destination $native
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Открыть сначала.txt') -Destination $package

Push-Location -LiteralPath $package
try {
    & $compiler /nologo /codepage:65001 /target:winexe /platform:x64 /optimize+ /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /win32icon:support\TGproxy.ico /out:TGproxy.exe support\TGproxy.cs
    if ($LASTEXITCODE -ne 0) { throw 'Компиляция TGproxy завершилась ошибкой.' }
} finally {
    Pop-Location
}
$appVersion = [Reflection.AssemblyName]::GetAssemblyName((Join-Path $package 'TGproxy.exe')).Version.ToString(2)
$archive = Join-Path $work "TGproxy-$appVersion-windows-x64.zip"
[IO.Compression.ZipFile]::CreateFromDirectory($package, $archive, [IO.Compression.CompressionLevel]::Optimal, $false)
Write-Output $archive
