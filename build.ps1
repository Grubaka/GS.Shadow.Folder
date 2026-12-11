# Сборка установщика dist\GS.Shadow.Folder-Setup.exe (компилятор C# есть в любой Windows 10/11).
# Запуск: build.cmd
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, System.IO.Compression.FileSystem
$root = $PSScriptRoot
$obj = Join-Path $root 'obj'; $payload = Join-Path $obj 'payload'; $dist = Join-Path $root 'dist'
Remove-Item $obj -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $payload, $dist | Out-Null
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

# Версия: файл VERSION, например 1.001 -> сборка 1.0.0.1
$version = (Get-Content (Join-Path $root 'VERSION') -Raw).Trim()
$parts = $version.Split('.'); $asm = '{0}.0.0.{1}' -f [int]$parts[0], [int]$parts[1]
@"
static class BuildInfo
{
    public const string Version = "$version";
    public const string AssemblyVersion = "$asm";
}
"@ | Set-Content (Join-Path $obj 'BuildInfo.cs') -Encoding UTF8

# Значок из логотипа
function Resize-Image($src, [int]$w, [int]$h) {
  $bmp = New-Object Drawing.Bitmap $w, $h, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'HighQuality'; $g.PixelOffsetMode = 'HighQuality'
  $g.Clear([Drawing.Color]::Transparent); $g.DrawImage($src, 0, 0, $w, $h); $g.Dispose()
  return $bmp
}
$logo = [Drawing.Image]::FromFile((Join-Path $root 'app\GS.SecretFolder-Detective-Safe.png'))
$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = foreach ($s in $sizes) { $b = Resize-Image $logo $s $s; $ms = New-Object IO.MemoryStream; $b.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); ,$ms.ToArray() }
$logo.Dispose()
$ico = Join-Path $obj 'app.ico'
$fs = [IO.File]::Create($ico); $w = New-Object IO.BinaryWriter $fs
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
  $s = $sizes[$i]; $d = if ($s -ge 256) { 0 } else { $s }
  $w.Write([byte]$d); $w.Write([byte]$d); $w.Write([byte]0); $w.Write([byte]0); $w.Write([uint16]1); $w.Write([uint16]32)
  $w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset); $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $w.Write($p) }
$w.Close()

function Invoke-Csc([string[]]$CscArgs) {
  & $csc /nologo /codepage:65001 /optimize+ @CscArgs
  if ($LASTEXITCODE -ne 0) { throw "Ошибка компиляции" }
}

# Грифон из частиц (библиотека для окна программы)
Invoke-Csc @('/target:library', '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll', "/out:$payload\GS.Shadow.Griffin.dll", "$root\ShadowGriffin.cs")
# Запускатель
Invoke-Csc @('/target:winexe', "/win32icon:$ico", '/r:System.Windows.Forms.dll', "/out:$payload\GS.Shadow.Folder.exe", "$root\Launcher.cs", "$obj\BuildInfo.cs")

# Файлы программы — без изменений, байт в байт
Copy-Item (Join-Path $root 'app\*') $payload
[IO.File]::WriteAllText((Join-Path $payload 'version.txt'), $version)
$zip = Join-Path $obj 'payload.zip'
[IO.Compression.ZipFile]::CreateFromDirectory($payload, $zip)

@'
<?xml version="1.0" encoding="utf-8"?>
<assembly manifestVersion="1.0" xmlns="urn:schemas-microsoft-com:asm.v1">
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security><requestedPrivileges><requestedExecutionLevel level="requireAdministrator" uiAccess="false"/></requestedPrivileges></security>
  </trustInfo>
</assembly>
'@ | Set-Content (Join-Path $obj 'setup.manifest') -Encoding UTF8

$setup = Join-Path $dist 'GS.Shadow.Folder-Setup.exe'
Invoke-Csc @('/target:winexe', "/win32icon:$ico", "/win32manifest:$obj\setup.manifest", "/resource:$zip,payload.zip",
  '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll', '/r:System.Management.dll', '/r:System.IO.Compression.dll', '/r:System.IO.Compression.FileSystem.dll',
  '/r:Microsoft.CSharp.dll', '/r:System.Core.dll', "/out:$setup", "$root\Setup.cs", "$obj\BuildInfo.cs")
$hash = (Get-FileHash $setup -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  GS.Shadow.Folder-Setup.exe" | Set-Content "$setup.sha256" -Encoding ascii -NoNewline
"Готово: $setup  ($version)"
