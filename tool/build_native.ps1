# Builds the Go VPN core:
#   native\out\windows\piacore.dll                       (needs gcc / mingw-w64 on PATH)
#   android\app\src\main\jniLibs\<abi>\libpiacore.so     (needs the Android NDK)
param(
    [switch]$WindowsOnly,
    [switch]$AndroidOnly,
    [string[]]$Abis = @('arm64-v8a', 'armeabi-v7a', 'x86_64')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$native = Join-Path $root 'native'

Push-Location $native
try {
    go mod tidy
    if ($LASTEXITCODE -ne 0) { throw 'go mod tidy failed' }
    $env:CGO_ENABLED = '1'
    $ld = '-s -w'

    if (-not $AndroidOnly) {
        if (-not (Get-Command gcc -ErrorAction SilentlyContinue)) { throw 'gcc (mingw-w64) not on PATH; needed for the Windows DLL' }
        $out = Join-Path $native 'out\windows'
        New-Item -ItemType Directory -Force $out | Out-Null
        $env:GOOS = 'windows'; $env:GOARCH = 'amd64'; Remove-Item Env:CC -ErrorAction SilentlyContinue
        go build -trimpath -buildmode=c-shared -ldflags $ld -o (Join-Path $out 'piacore.dll') ./lib
        if ($LASTEXITCODE -ne 0) { throw 'Windows build failed' }
        Remove-Item (Join-Path $out 'piacore.h') -ErrorAction SilentlyContinue
        Write-Host "Built $out\piacore.dll"
    }

    if (-not $WindowsOnly) {
        $ndk = $env:ANDROID_NDK_HOME
        if (-not $ndk) {
            $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
            $ndk = Get-ChildItem (Join-Path $sdk 'ndk') -Directory | Sort-Object { [version]$_.Name } | Select-Object -Last 1 -ExpandProperty FullName
        }
        if (-not $ndk) { throw 'Android NDK not found (set ANDROID_NDK_HOME)' }
        $clang = Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin\clang.exe'
        $map = @{
            'arm64-v8a'   = @{ arch = 'arm64'; target = 'aarch64-linux-android24' }
            'armeabi-v7a' = @{ arch = 'arm';   target = 'armv7a-linux-androideabi24' }
            'x86_64'      = @{ arch = 'amd64'; target = 'x86_64-linux-android24' }
        }
        foreach ($abi in $Abis) {
            $m = $map[$abi]
            $out = Join-Path $root "android\app\src\main\jniLibs\$abi"
            New-Item -ItemType Directory -Force $out | Out-Null
            $env:GOOS = 'android'; $env:GOARCH = $m.arch; $env:GOARM = '7'
            $env:CC = "$clang --target=$($m.target)"
            # 16 KB page alignment for Android 15+ devices
            go build -trimpath -buildmode=c-shared -ldflags "$ld -extldflags=-Wl,-z,max-page-size=16384" -o (Join-Path $out 'libpiacore.so') ./lib
            if ($LASTEXITCODE -ne 0) { throw "Android $abi build failed" }
            Remove-Item (Join-Path $out 'libpiacore.h') -ErrorAction SilentlyContinue
            Write-Host "Built $out\libpiacore.so"
        }
    }
}
finally {
    Remove-Item Env:GOOS, Env:GOARCH, Env:GOARM, Env:CC -ErrorAction SilentlyContinue
    Pop-Location
}
