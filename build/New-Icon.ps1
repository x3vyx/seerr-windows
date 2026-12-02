<#
.SYNOPSIS
  Makes installer\seerr.ico from Seerr's logo. Only needed if the logo changes.

.EXAMPLE
  .\New-Icon.ps1 -Png ..\..\seerr\public\android-chrome-512x512.png
#>
param(
  [Parameter(Mandatory)] [string]$Png,
  [string]$Ico = (Join-Path $PSScriptRoot '..\installer\seerr.ico')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$source = [System.Drawing.Bitmap]::FromFile((Resolve-Path $Png))

# The logo sits in the middle of a padded canvas, which would make it look
# small next to other icons. Crop to the opaque area.
$left = $source.Width; $top = $source.Height; $right = 0; $bottom = 0
for ($y = 0; $y -lt $source.Height; $y++) {
  for ($x = 0; $x -lt $source.Width; $x++) {
    if ($source.GetPixel($x, $y).A -gt 8) {
      if ($x -lt $left) { $left = $x }
      if ($x -gt $right) { $right = $x }
      if ($y -lt $top) { $top = $y }
      if ($y -gt $bottom) { $bottom = $y }
    }
  }
}
$side = [Math]::Max($right - $left, $bottom - $top) + 1
$crop = New-Object System.Drawing.RectangleF(
  ($left + ($right - $left + 1 - $side) / 2), ($top + ($bottom - $top + 1 - $side) / 2), $side, $side)

$images = foreach ($size in 16, 20, 24, 32, 40, 48, 64, 128, 256) {
  $bitmap = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.InterpolationMode = 'HighQualityBicubic'
  $graphics.PixelOffsetMode = 'HighQuality'
  $graphics.CompositingQuality = 'HighQuality'
  $graphics.DrawImage($source, (New-Object System.Drawing.RectangleF(0, 0, $size, $size)), $crop, 'Pixel')
  $graphics.Dispose()
  $stream = New-Object System.IO.MemoryStream
  $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
  [pscustomobject]@{ Size = $size; Bytes = $stream.ToArray() }
}
$source.Dispose()

# ICO: a header, one 16-byte entry per image, then the images as PNG.
$out = New-Object System.IO.MemoryStream
$writer = New-Object System.IO.BinaryWriter($out)
$writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$images.Count)
$offset = 6 + 16 * $images.Count
foreach ($image in $images) {
  $writer.Write([byte]($image.Size % 256))   # 0 means 256
  $writer.Write([byte]($image.Size % 256))
  $writer.Write([byte]0); $writer.Write([byte]0)
  $writer.Write([uint16]1); $writer.Write([uint16]32)
  $writer.Write([uint32]$image.Bytes.Length); $writer.Write([uint32]$offset)
  $offset += $image.Bytes.Length
}
foreach ($image in $images) { $writer.Write($image.Bytes) }
[System.IO.File]::WriteAllBytes([System.IO.Path]::GetFullPath($Ico), $out.ToArray())
Write-Host "Wrote $Ico ($($out.Length) bytes)"
