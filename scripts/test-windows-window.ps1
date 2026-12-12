param([Parameter(Mandatory=$true)][string]$Executable)
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path $Executable).Path

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class NativeDeskWindow {
  [StructLayout(LayoutKind.Sequential)]
  public struct Rect { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct Point { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)]
  public struct Limits { public Point Reserved, MaxSize, MaxPosition, MinTrack, MaxTrack; }

  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
  [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool IsWindowVisible(IntPtr window);
  [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool GetWindowRect(IntPtr window, out Rect rect);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] public static extern int GetWindowLong(IntPtr window, int index);
  [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", SetLastError = true)]
  public static extern IntPtr GetLimits(IntPtr window, uint message, UIntPtr wParam, ref Limits limits,
                                       uint flags, uint timeout, out UIntPtr result);
}
'@

# 该脚本仅在干净的 GitHub Windows Runner 启动刚编译的应用，不修改用户显示设置。
$previous = [NativeDeskWindow]::SetThreadDpiAwarenessContext([IntPtr](-4))
if ($previous -eq [IntPtr]::Zero) { throw 'Cannot enable per-monitor DPI for the test thread' }
$process = $null
try {
  $process = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe -Parent) -PassThru
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $observed = 'no visible main window'
  while ($clock.Elapsed.TotalSeconds -lt 35) {
    $process.Refresh()
    if ($process.HasExited) { throw "Client exited before window verification: $($process.ExitCode)" }
    $handle = $process.MainWindowHandle
    if ($handle -ne [IntPtr]::Zero -and [NativeDeskWindow]::IsWindowVisible($handle)) {
      $dpi = [NativeDeskWindow]::GetDpiForWindow($handle)
      if ($dpi -eq 0) { throw 'Cannot read DPI from the client window' }
      $bounds = [NativeDeskWindow+Rect]::new()
      if (![NativeDeskWindow]::GetWindowRect($handle, [ref]$bounds)) { throw 'Cannot get native window bounds' }
      $limits = [NativeDeskWindow+Limits]::new()
      $result = [UIntPtr]::Zero
      if ([NativeDeskWindow]::GetLimits($handle, 0x24, [UIntPtr]::Zero, [ref]$limits, 2, 2000, [ref]$result) -eq [IntPtr]::Zero) {
        throw 'Client did not answer WM_GETMINMAXINFO'
      }
      $w = [int][Math]::Floor(420 * $dpi / 96.0)
      $h = [int][Math]::Floor(480 * $dpi / 96.0)
      $actualW = $bounds.Right - $bounds.Left
      $actualH = $bounds.Bottom - $bounds.Top
      $maximize = ([NativeDeskWindow]::GetWindowLong($handle, -16) -band 0x00010000) -ne 0
      $observed = "DPI=$dpi expected=$w x $h actual=$actualW x $actualH min=$($limits.MinTrack.X) x $($limits.MinTrack.Y) max=$($limits.MaxTrack.X) x $($limits.MaxTrack.Y) maximize=$maximize"
      if ([Math]::Abs($actualW-$w) -le 1 -and [Math]::Abs($actualH-$h) -le 1 -and
          [Math]::Abs($limits.MinTrack.X-$w) -le 1 -and [Math]::Abs($limits.MinTrack.Y-$h) -le 1 -and
          $limits.MinTrack.X -eq $limits.MaxTrack.X -and $limits.MinTrack.Y -eq $limits.MaxTrack.Y -and !$maximize) {
        Write-Host "PASS fixed Windows home: $observed"
        return
      }
    }
    Start-Sleep -Milliseconds 300
  }
  throw "Fixed Windows home did not match its native contract: $observed"
} finally {
  if ($process) {
    $process.Refresh()
    if (!$process.HasExited) {
      [void]$process.CloseMainWindow()
      if (!$process.WaitForExit(3000)) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    }
  }
  [void][NativeDeskWindow]::SetThreadDpiAwarenessContext($previous)
}
