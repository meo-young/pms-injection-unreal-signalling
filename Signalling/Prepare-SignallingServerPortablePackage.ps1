[CmdletBinding()]
param(
    [string]$PackageRoot = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

if (-not $PackageRoot) {
    $PackageRoot = $PSScriptRoot
}
$PackageRoot = [System.IO.Path]::GetFullPath($PackageRoot)
$nodeModulesRoot = Join-Path $PackageRoot "node_modules"
$serverRoot = Join-Path $PackageRoot "SignallingWebServer"
$nodePath = Join-Path $serverRoot "platform_scripts\cmd\node\node.exe"

if (-not (Test-Path -LiteralPath $nodeModulesRoot -PathType Container)) {
    throw "node_modules was not found. Install dependencies first: $nodeModulesRoot"
}

$runtimePackages = @(
    [ordered]@{
        Name = "@epicgames-ps/lib-pixelstreamingcommon-ue5.7"
        Source = Join-Path $PackageRoot "Common"
    },
    [ordered]@{
        Name = "@epicgames-ps/lib-pixelstreamingsignalling-ue5.7"
        Source = Join-Path $PackageRoot "Signalling"
    }
)

foreach ($runtimePackage in $runtimePackages) {
    $sourcePath = [System.IO.Path]::GetFullPath($runtimePackage.Source)
    $sourcePackageJson = Join-Path $sourcePath "package.json"
    $sourceDist = Join-Path $sourcePath "dist"
    if (-not (Test-Path -LiteralPath $sourcePackageJson -PathType Leaf)) {
        throw "Runtime package metadata was not found: $sourcePackageJson"
    }
    if (-not (Test-Path -LiteralPath $sourceDist -PathType Container)) {
        throw "Built runtime package was not found: $sourceDist"
    }

    $relativeDestination = $runtimePackage.Name.Replace("/", [System.IO.Path]::DirectorySeparatorChar)
    $destinationPath = [System.IO.Path]::GetFullPath((Join-Path $nodeModulesRoot $relativeDestination))
    if (-not $destinationPath.StartsWith($nodeModulesRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Runtime package destination is outside node_modules: $destinationPath"
    }

    $destinationParent = Split-Path -Parent $destinationPath
    New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null

    if (Test-Path -LiteralPath $destinationPath) {
        $destinationItem = Get-Item -LiteralPath $destinationPath -Force
        if ($destinationItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Remove-Item -LiteralPath $destinationPath -Force
        }
        else {
            Remove-Item -LiteralPath $destinationPath -Recurse -Force
        }
    }

    New-Item -ItemType Directory -Path $destinationPath -Force | Out-Null
    Copy-Item -LiteralPath $sourcePackageJson -Destination $destinationPath -Force
    Copy-Item -LiteralPath $sourceDist -Destination $destinationPath -Recurse -Force
    Write-Host "Materialized runtime package: $($runtimePackage.Name)" -ForegroundColor Green
}

$remainingWorkspaceLinks = @(
    Get-ChildItem -LiteralPath $nodeModulesRoot -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue
)
foreach ($workspaceLink in $remainingWorkspaceLinks) {
    $linkPath = [System.IO.Path]::GetFullPath($workspaceLink.FullName)
    if (-not $linkPath.StartsWith($nodeModulesRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Workspace link is outside node_modules: $linkPath"
    }

    Remove-Item -LiteralPath $linkPath -Force
    Write-Host "Removed unused workspace link: $($workspaceLink.Name)" -ForegroundColor DarkGray
}

$unresolvedLinks = @(
    Get-ChildItem -LiteralPath $nodeModulesRoot -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue
)
if ($unresolvedLinks.Count -gt 0) {
    throw "A reparse point remains under node_modules: $($unresolvedLinks[0].FullName)"
}

Push-Location $serverRoot
try {
    & $nodePath -e "require.resolve('@epicgames-ps/lib-pixelstreamingsignalling-ue5.7'); require.resolve('@epicgames-ps/lib-pixelstreamingcommon-ue5.7')"
    if ($LASTEXITCODE -ne 0) {
        throw "Portable runtime module validation failed."
    }
}
finally {
    Pop-Location
}

Write-Host "Portable signalling server package is ready." -ForegroundColor Cyan
Write-Host "The Package folder can now be copied to another path or computer." -ForegroundColor Cyan
