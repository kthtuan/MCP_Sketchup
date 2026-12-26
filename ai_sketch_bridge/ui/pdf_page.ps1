# Draws one page of a PDF as a PNG with the PDF reader of Windows 10 and 11. Called by underlay.rb.
# In: ASB_PDF, ASB_PAGE, ASB_PIXELS (longest side). Out: ASB_OUT.png and ASB_OUT.json.
$ErrorActionPreference = 'Stop'
$told = @{}
try {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
  $null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
  $null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime]
  $methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
  $withResult = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
  $noResult = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
  function Get-Result($operation, $type) { $task = $withResult.MakeGenericMethod($type).Invoke($null, @($operation)); $null = $task.Wait(-1); $task.Result }

  $path = $env:ASB_PDF.Replace('/', '\')
  $file = Get-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
  $pdf = Get-Result ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
  $number = [Math]::Min([Math]::Max([int]$env:ASB_PAGE, 1), [int]$pdf.PageCount)
  $page = $pdf.GetPage([uint32]($number - 1))
  $scale = [double]$env:ASB_PIXELS / [Math]::Max($page.Size.Width, $page.Size.Height)
  $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
  $options.DestinationWidth = [uint32][Math]::Round($page.Size.Width * $scale)
  $options.DestinationHeight = [uint32][Math]::Round($page.Size.Height * $scale)
  $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
  $null = $noResult.Invoke($null, @($page.RenderToStreamAsync($stream, $options))).Wait(-1)
  $in = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($stream.GetInputStreamAt(0))
  $out = [System.IO.File]::Create("$($env:ASB_OUT).png")
  $in.CopyTo($out)
  $out.Close()
  # A page is measured in 1/96 inch.
  $told = @{ width = [int]$options.DestinationWidth; paper_mm = $page.Size.Width / 96 * 25.4; pages = [int]$pdf.PageCount; page = $number }
} catch {
  $why = $_.Exception
  while ($why.InnerException) { $why = $why.InnerException }
  # 0x8007052B: wrong password
  $told = @{ error = $(if ($why.HResult -eq -2147023573) { 'password' } else { $why.Message }) }
}
[System.IO.File]::WriteAllText("$($env:ASB_OUT).json", (ConvertTo-Json $told -Compress))
