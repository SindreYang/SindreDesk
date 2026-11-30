param([Parameter(Mandatory=$true)][ValidateSet("host","dual")][string]$Role)
$ErrorActionPreference = "Stop"
$app = if ($Role -eq "host") { "SindreDeskHost" } else { "SindreDeskDual" }
$product = if ($Role -eq "host") { "SindreDesk Host" } else { "SindreDesk" }
$outputName = if ($Role -eq "host") { "SindreDeskHost-windows-x64" } else { "SindreDesk-windows-x64" }
$bundle = (Resolve-Path "flutter/build/windows/x64/runner/Release").Path
$license = Get-ChildItem -File | Where-Object { $_.Name -in @("LICENCE","LICENSE") } | Select-Object -First 1
if (!$license) { throw "Missing upstream license" }
Copy-Item $license.FullName (Join-Path $bundle "LICENSE.txt")
Copy-Item (Join-Path $env:GITHUB_WORKSPACE "THIRD_PARTY_NOTICES.md") $bundle
$iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if (!(Test-Path $iscc)) {
  choco install innosetup --version=6.4.3 --yes --no-progress
  if ($LASTEXITCODE -ne 0) { throw "Inno Setup installation failed" }
}
$out = Join-Path $env:GITHUB_WORKSPACE "dist"
New-Item -ItemType Directory -Force -Path $out | Out-Null
$ico = (Resolve-Path "flutter/windows/runner/resources/app_icon.ico").Path
$iss = Join-Path $env:RUNNER_TEMP "$app.iss"
$version = if ($env:RELEASE_TAG -match '^v?(\d+\.\d+\.\d+)') { $Matches[1] } else { "0.0.0" }
@"
[Setup]
AppId=$app
AppName=$product
AppVersion=$version
DefaultDirName={autopf}\$app
UsePreviousAppDir=no
DefaultGroupName=$product
PrivilegesRequired=admin
DisableDirPage=yes
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
OutputDir=$out
OutputBaseFilename=$outputName
SetupIconFile=$ico
Compression=lzma2
SolidCompression=yes
UninstallDisplayIcon={app}\$app.exe
CloseApplications=yes
[Files]
Source: "$bundle\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
[Icons]
Name: "{group}\$product"; Filename: "{app}\$app.exe"
Name: "{autodesktop}\$product"; Filename: "{app}\$app.exe"
[UninstallRun]
Filename: "{sys}\sc.exe"; Parameters: "stop $app"; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "delete $app"; Flags: runhidden waituntilterminated
[UninstallDelete]
Type: files; Name: "{commonstartup}\$app Tray.lnk"
[Run]
Filename: "{app}\$app.exe"; Description: "Launch $product"; Flags: nowait postinstall skipifsilent runasoriginaluser
"@ | Set-Content -Encoding utf8BOM $iss
& $iscc $iss
if ($LASTEXITCODE -ne 0) { throw "Installer build failed" }
$exe = Join-Path $out "$outputName.exe"
if (!(Test-Path $exe)) { throw "Missing installer" }
Get-FileHash $exe -Algorithm SHA256
