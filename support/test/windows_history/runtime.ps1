param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference = 'Stop'
# The upstream 14.36 runtime predates the constexpr mutex used by recent MSVC.
foreach ($name in 'msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll') {
  $file = Get-Item "$env:windir\System32\$name"
  if ($file.VersionInfo.FileMinorPart -lt 40 -or (Get-AuthenticodeSignature $file.FullName).Status -ne 'Valid') {
    throw "A signed Visual C++ 14.40 or later runtime is required for $name"
  }
  Copy-Item -LiteralPath $file.FullName -Destination $Destination -Force
}
