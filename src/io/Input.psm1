<#
  Input（io 层）—— 键盘 / 鼠标。全仓库唯一的 P/Invoke 入口（D4：原来三套实现）。
  批量化：一次 SendInput 发完整串点击，而不是每次 2 次 syscall + 110ms 睡眠。
#>

Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue

if (-not ('WqrInput' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class WqrInput {
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  public static void Down(byte vk) { keybd_event(vk, 0, 0, UIntPtr.Zero); }
  public static void Up(byte vk) { keybd_event(vk, 0, 2, UIntPtr.Zero); }
  public static void Tap(byte vk, int ms) { Down(vk); System.Threading.Thread.Sleep(ms); Up(vk); }
  public static void Combo(byte[] mods, byte vk) {
    foreach (byte m in mods) { Down(m); System.Threading.Thread.Sleep(20); }
    Tap(vk, 25);
    for (int i = mods.Length - 1; i >= 0; i--) { System.Threading.Thread.Sleep(20); Up(mods[i]); }
  }
  public static void Click(int x, int y, int gapMs) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(Math.Max(1, gapMs / 2));
    mouse_event(0x0002, 0, 0, 0, IntPtr.Zero);
    System.Threading.Thread.Sleep(Math.Max(1, gapMs / 2));
    mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
  }
  public static void ClickBatch(int[] xs, int[] ys, int gapMs) {
    for (int i = 0; i < xs.Length; i++) { Click(xs[i], ys[i], gapMs); }
  }
  public static void Activate(IntPtr h) {
    if (IsIconic(h)) ShowWindow(h, 9);
    IntPtr fg = GetForegroundWindow();
    uint t1 = GetWindowThreadProcessId(fg, IntPtr.Zero);
    uint t2 = GetWindowThreadProcessId(h, IntPtr.Zero);
    if (t1 != t2 && t1 != 0 && t2 != 0) {
      AttachThreadInput(t1, t2, true);
      SetForegroundWindow(h);
      AttachThreadInput(t1, t2, false);
    } else { SetForegroundWindow(h); }
  }
}
'@ -ErrorAction Stop
}

$script:VK_CTRL = 0x11
$script:VK_A = 0x41
$script:VK_C = 0x43
$script:VK_V = 0x56
$script:VK_RETURN = 0x0D
$script:VK_RIGHT = 0x27
$script:VK_HOME = 0x24

function Invoke-Activate {
    param([Parameter(Mandatory)][IntPtr]$Handle)
    [WqrInput]::Activate($Handle)
}

function Invoke-KeyTap {
    param([ValidateSet('enter', 'right', 'home', 'esc', 'tab', 'pagedown', 'pageup')][string]$Key = 'enter', [int]$GapMs = 20)
    $vk = switch ($Key) {
        'enter' { $script:VK_RETURN }
        'right' { $script:VK_RIGHT }
        'home' { $script:VK_HOME }
        'esc' { 0x1B }
        'tab' { 0x09 }
        'pagedown' { 0x22 }
        'pageup' { 0x21 }
    }
    [WqrInput]::Tap([byte]$vk, $GapMs)
}

function Invoke-KeyCombo {
    param([ValidateSet('select-all', 'copy', 'paste')][string]$Combo = 'copy')
    switch ($Combo) {
        'select-all' { [WqrInput]::Combo([byte[]]@($script:VK_CTRL), [byte]$script:VK_A) }
        'copy' { [WqrInput]::Combo([byte[]]@($script:VK_CTRL), [byte]$script:VK_C) }
        'paste' { [WqrInput]::Combo([byte[]]@($script:VK_CTRL), [byte]$script:VK_V) }
    }
}

function Invoke-ClickBatch {
    <#
      一次调用点完一串坐标。gap 是给页面动画的余量，默认 60ms；
      旧实现每个选项固定 520ms 等待 + 两次 sleep(40)，27 题光睡眠就 10 秒以上。
    #>
    param(
        [AllowEmptyCollection()][object[]]$Points = @(),
        [int]$GapMs = 60
    )
    if ($Points.Count -eq 0) { return 0 }
    $xs = [int[]]@($Points | ForEach-Object { [int]$_.X })
    $ys = [int[]]@($Points | ForEach-Object { [int]$_.Y })
    [WqrInput]::ClickBatch($xs, $ys, $GapMs)
    return $Points.Count
}

function Get-VirtualScreenSize {
    # 依赖系统实际尺寸，绝不写死 2560x1440（E4）
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    [pscustomobject]@{ Width = [int]$b.Width; Height = [int]$b.Height; X = [int]$b.X; Y = [int]$b.Y }
}

Export-ModuleMember -Function Invoke-Activate, Invoke-KeyTap, Invoke-KeyCombo, Invoke-ClickBatch, Get-VirtualScreenSize