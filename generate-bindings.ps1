function Get-SwiftWinRTVersion {
    $Projections = Get-Content -Path $PSScriptRoot\projections.json | ConvertFrom-Json
    return $Projections."swift-winrt"
}

function Get-PackageString {
    param(
        $Package
    )
    if ($Package) {
        return "  <package id=""$($Package.Id)"" version=""$($Package.Version)"" />`n"
    }
}

# swiftwinrt is taken from a sibling checkout of the swift-winrt repo (built with
# cmake --preset release && cmake --build --preset release) so that local generator
# changes are picked up instead of the published TheBrowserCompany.SwiftWinRT package
$SwiftWinRTExe = Join-Path $PSScriptRoot "..\swift-winrt\build\release\swiftwinrt\swiftwinrt.exe"
function Restore-Nuget {
    param(
        [string]$PackagesDir
    )
    $NugetDownloadPath = Join-Path $env:TEMP "nuget.exe"
    if (-not (Test-Path $NugetDownloadPath)) {
        Invoke-WebRequest -Uri "https://dist.nuget.org/win-x86-commandline/latest/nuget.exe" -OutFile $NugetDownloadPath
    }

    $Projections = Get-Content -Path $PSScriptRoot\projections.json | ConvertFrom-Json
    $SwiftWinRTVersion = Get-SwiftWinRTVersion
    $PackagesConfigContent = "<?xml version=""1.0"" encoding=""utf-8""?>`n"
    $PackagesConfigContent += "<packages>`n"
    $PackagesConfigContent += "  <package id=""TheBrowserCompany.SwiftWinRT"" version=""$SwiftWinRTVersion"" />`n"
    if ($Projections.Package) {
        $PackagesConfigContent += Get-PackageString -Package $Projections.Package
    }

    $Projections.Packages | ForEach-Object {
        $PackagesConfigContent += Get-PackageString -Package $_
    }
    $Projections.Dependencies | ForEach-Object {
        $PackagesConfigContent += Get-PackageString -Package $_
    }
    $PackagesConfigContent += "</packages>"
    if (-not (Test-Path "$PSScriptRoot\.packages")) {
        New-Item -ItemType Directory -Path "$PSScriptRoot\.packages" | Out-Null
    }
    $PackagesConfigPath = Join-Path $PSScriptRoot ".packages\packages.config"
    $PackagesConfigContent | Out-File -FilePath $PackagesConfigPath -Encoding ascii

    & $NugetDownloadPath restore $PackagesConfigPath -PackagesDirectory $PackagesDir | Out-Null
    if ($LASTEXITCODE -ne 0) {
        exit 1
    }
}

function Get-WinMDInputs() {
    param(
        # A null $Package turns the path below into ".packages\.\", which matches every winmd in the
        # cache; the generator keeps the first definition it sees, so stale packages would win.
        [Parameter(Mandatory = $true)]
        $Package
    )
    $Id = $Package.Id
    $Version = $Package.Version
    return Get-ChildItem -Path $PackagesDir\$Id.$Version\ -Filter *.winmd -Recurse
}

function Copy-Project {
    param(
        [string]$OutputLocation,
        [string]$ProjectName
    )

    if ($ProjectName) {
        $ProjectGeneratedDir = if ($ProjectName -eq "CWinRT") { "$ProjectName" } else { "$ProjectName\Generated" }

        $ProjectDir = Join-Path $PSScriptRoot "Sources\$ProjectGeneratedDir"
        if (Test-Path $ProjectDir) {
            Remove-Item -Path $ProjectDir -Recurse -Force
        }
        Copy-Item -Path $OutputLocation\Sources\$ProjectName -Destination $ProjectDir -Recurse -Force
    }
}


function Invoke-SwiftWinRT() {
    param(
        [string]$PackagesDir
    )
    $Projections = Get-Content -Path $PSScriptRoot\projections.json | ConvertFrom-Json

    # write generated bindings to a temp directory since swiftwinrt will generate all dependencies and the CWinRT
    $OutputLocation = Join-Path $PSScriptRoot ".generated"
    if (Test-Path $OutputLocation) {
        Remove-Item -Path $OutputLocation -Recurse -Force
    }

    $RspParams = "-output $OutputLocation`n"

    # read projections.json and for each "include" write to -include param. for each "exclude" write to -exclude param
    $Projections.Include | ForEach-Object {
        $RspParams += "-include $_`n"
    }
    $Projections.Exclude | ForEach-Object {
        $RspParams += "-exclude $_`n"
    }

    if ($Projections.Package) {
        Get-WinMDInputs -Package $Projections.Package | ForEach-Object {
            $RspParams += "-input $($_.FullName)`n"
        }
    }

    # "packages" and "dependencies" are optional, and piping $null into ForEach-Object still runs
    # its block once
    if ($Projections.Packages) {
        $Projections.Packages | ForEach-Object {
            Get-WinMDInputs -Package $_ | ForEach-Object {
                $RspParams += "-input $($_.FullName)`n"
            }
        }
    }
    if ($Projections.Dependencies) {
        $Projections.Dependencies | ForEach-Object {
            Get-WinMDInputs -Package $_ | ForEach-Object {
                $RspParams += "-input $($_.FullName)`n"
            }
        }
    }

    # write rsp params to file
    $RspFile = Join-Path $PSScriptRoot "swift-winrt.rsp"
    $RspParams | Out-File -FilePath $RspFile -Encoding ascii
    if (-not (Test-Path $SwiftWinRTExe)) {
        Write-Host "swiftwinrt.exe not found at $SwiftWinRTExe" -ForegroundColor Red
        Write-Host "build it from the sibling swift-winrt checkout: cmake --preset release; cmake --build --preset release" -ForegroundColor Red
        exit 1
    }
    & $SwiftWinRTExe "@$RspFile"

    if ($LASTEXITCODE -ne 0) {
        Write-Host "swiftwinrt failed with error code $LASTEXITCODE" -ForegroundColor Red
        exit 1
    }

    $Projections.Projects | ForEach-Object {
        Copy-Project -OutputLocation $OutputLocation -ProjectName $_
    }

    if ($Projections.Project) {
        Copy-Project -OutputLocation $OutputLocation -ProjectName $Projections.Project
    }
}

function Copy-PackageAssets {
    param(
        [string]$PackagesDir
    )

    $Arch = "x64"
    $Projections = Get-Content -Path $PSScriptRoot\projections.json | ConvertFrom-Json
    $Package = $Projections.Package.Id
    $PackageVersion = $Projections.Package.Version

    $ProjectName = $Projections.Project
    $ProjectDir = Join-Path $PSScriptRoot "Sources\C$ProjectName\nuget"

    # copy the bootstrap DLL from runtimes\win-<arch>\native to vendor\bin\<arch>, for every architecture
    # the app may run on (it is the only DLL the package ships: Package.swift copies these folders whole)
    # (the bootstrap DLL ships in the WindowsAppSDK.Foundation package, not Runtime)
    $FoundationPackage = $Projections.Dependencies | Where-Object { $_.Id -eq "Microsoft.WindowsAppSDK.Foundation" }
    $FoundationDir = Join-Path $PackagesDir "$($FoundationPackage.Id).$($FoundationPackage.Version)"
    foreach ($BinaryArch in @("x64", "arm64")) {
        $PackagesRuntimeDir = Join-Path $FoundationDir "runtimes\win-$BinaryArch\native"
        $PackagesBinaries = Get-ChildItem -Path $PackagesRuntimeDir -Filter Microsoft.WindowsAppRuntime.Bootstrap.dll -Recurse

        $ProjectBinaryDir = Join-Path $ProjectDir "bin\$BinaryArch"
        if (-not (Test-Path $ProjectBinaryDir)) {
            New-Item -Path $ProjectBinaryDir -ItemType Directory -Force | Out-Null
        }

        $PackagesBinaries | ForEach-Object {
            Copy-Item -Path $_.FullName -Destination $ProjectBinaryDir -Force
        }
    }

    # copy headers from include to vendor\include
    # (the full header set - MddBootstrap.h, MsixDynamicDependency.h, etc. - ships in the Runtime package)
    $PackageDir = Join-Path $PackagesDir "$Package.$PackageVersion"
    $ProjectHeadersDir = Join-Path $ProjectDir "include"
    if (-not (Test-Path $ProjectHeadersDir)) {
        New-Item -Path $ProjectHeadersDir -ItemType Directory -Force | Out-Null
    }
    $PackagesHeaderDir = Join-Path $PackageDir "include"
    $PackagesHeaders = Get-ChildItem -Path $PackagesHeaderDir -Filter *.h -Recurse
    $PackagesHeaders | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination $ProjectHeadersDir -Force
    }

    # Copy libs from lib\native\<arch> to vendor\lib
    # (the bootstrap import libs ship in the WindowsAppSDK.Foundation package)
    $ProjectLibsDir = Join-Path $ProjectDir "lib"
    $PackagesLibsDir = Join-Path $FoundationDir "lib\native\$Arch"
    $PackagesLibs = Get-ChildItem -Path $PackagesLibsDir -Filter *.lib -Recurse
    if (-not (Test-Path $ProjectLibsDir)) {
        New-Item -Path $ProjectLibsDir -ItemType Directory -Force | Out-Null
    }
    $PackagesLibs | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination $ProjectLibsDir -Force
    }
}

$PackagesDir = Join-Path $PSScriptRoot ".packages"
Restore-Nuget -PackagesDir $PackagesDir
Invoke-SwiftWinRT -PackagesDir $PackagesDir
Copy-PackageAssets -PackagesDir $PackagesDir
Write-Host "SwiftWinRT bindings generated successfully!" -ForegroundColor Green
