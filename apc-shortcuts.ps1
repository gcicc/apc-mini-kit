# APC mini mk2 shortcut listener + editor server.
# - Listens to the APC (Windows winmm.dll, no installs) and runs the shortcut on the pressed pad.
# - Scene buttons (right column) switch between up to 8 pages of 64 pads.
# - Serves the editor at http://localhost:47800/ (editor.html); saving there rewrites
#   shortcuts.json and relights the device immediately.
# - Logs every incoming MIDI message. Ctrl+C or close the window to stop.
param(
  [string]$Config = (Join-Path $PSScriptRoot "shortcuts.json"),
  [int]$Port = 47800,
  [switch]$OpenEditor          # open the pad map in the browser once the listener is ready
)

# Everything the window shows, including errors, also goes to listener.log next to this script.
try { Start-Transcript -Path (Join-Path $PSScriptRoot "listener.log") -Force | Out-Null } catch { }
trap { Write-Host "!! FATAL: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"; break }

# Only one listener at a time: on this Windows build several programs can read the APC at
# once, so a second copy would run every shortcut twice. The newest start replaces older ones.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
  Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*apc-shortcuts.ps1*' } |
  ForEach-Object { Write-Host "Stopping older listener (PID $($_.ProcessId))"; Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500 }

Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
public static class Apc {
  public delegate void MidiInProc(IntPtr h, uint msg, IntPtr inst, IntPtr p1, IntPtr p2);
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct INCAPS {
    public ushort wMid; public ushort wPid; public uint vDriverVersion;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname;
    public uint dwSupport;
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct OUTCAPS {
    public ushort wMid; public ushort wPid; public uint vDriverVersion;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname;
    public ushort wTechnology; public ushort wVoices; public ushort wNotes;
    public ushort wChannelMask; public uint dwSupport;
  }
  [DllImport("winmm.dll")] public static extern uint midiInGetNumDevs();
  [DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern uint midiInGetDevCaps(uint id, ref INCAPS c, uint size);
  [DllImport("winmm.dll")] static extern uint midiInOpen(out IntPtr h, uint id, MidiInProc cb, IntPtr inst, uint flags);
  [DllImport("winmm.dll")] public static extern uint midiInStart(IntPtr h);
  [DllImport("winmm.dll")] public static extern uint midiInStop(IntPtr h);
  [DllImport("winmm.dll")] public static extern uint midiInClose(IntPtr h);
  [DllImport("winmm.dll")] public static extern uint midiOutGetNumDevs();
  [DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern uint midiOutGetDevCaps(uint id, ref OUTCAPS c, uint size);
  [DllImport("winmm.dll")] public static extern uint midiOutOpen(out IntPtr h, uint id, IntPtr cb, IntPtr inst, uint flags);
  [DllImport("winmm.dll")] public static extern uint midiOutShortMsg(IntPtr h, uint msg);
  [DllImport("winmm.dll")] public static extern uint midiOutClose(IntPtr h);

  public static BlockingCollection<uint> Queue = new BlockingCollection<uint>();
  static MidiInProc keep = OnMidi;   // static so the GC never collects the callback
  static void OnMidi(IntPtr h, uint msg, IntPtr inst, IntPtr p1, IntPtr p2) {
    if (msg == 0x3C3) Queue.Add((uint)p1.ToInt64());   // MIM_DATA
  }
  public static uint OpenIn(uint id, out IntPtr h) { return midiInOpen(out h, id, keep, IntPtr.Zero, 0x30000); }
}

// Top-level application windows (what Alt+Tab would show), plus the calls to close, move and minimise them.
public static class Win {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int val, int size);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hh, bool repaint);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
  public class Info { public IntPtr Handle; public uint Pid; public string Title; public string Class; }
  public static System.Collections.Generic.List<Info> List() {
    var list = new System.Collections.Generic.List<Info>();
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      if (!IsWindowVisible(h)) return true;
      if (GetWindow(h, 4) != IntPtr.Zero) return true;                 // owned (dialogs, popups)
      if ((GetWindowLong(h, -20) & 0x80) != 0) return true;            // tool windows
      int cloaked; if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
      var t = new System.Text.StringBuilder(256); GetWindowText(h, t, 256);
      if (t.Length == 0) return true;
      var c = new System.Text.StringBuilder(256); GetClassName(h, c, 256);
      uint pid; GetWindowThreadProcessId(h, out pid);
      Info i = new Info(); i.Handle = h; i.Pid = pid; i.Title = t.ToString(); i.Class = c.ToString();
      list.Add(i);
      return true;
    }, IntPtr.Zero);
    return list;
  }
}

// Default playback device master volume (Core Audio).
[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
  int f(); int g(); int h(); int i();
  int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
  int j();
  int GetMasterVolumeLevelScalar(out float pfLevel);
}
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice { int Activate(ref Guid id, int clsCtx, int activationParams, out IAudioEndpointVolume aev); }
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator { int f(); int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint); }
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorComObject { }
public static class Audio {
  static IAudioEndpointVolume Vol() {
    IMMDeviceEnumerator en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
    IMMDevice dev; Marshal.ThrowExceptionForHR(en.GetDefaultAudioEndpoint(0, 1, out dev));
    IAudioEndpointVolume v; Guid id = typeof(IAudioEndpointVolume).GUID;
    Marshal.ThrowExceptionForHR(dev.Activate(ref id, 23, 0, out v));
    return v;
  }
  public static void Set(float level) { Marshal.ThrowExceptionForHR(Vol().SetMasterVolumeLevelScalar(level, Guid.Empty)); }
  public static float Get() { float v; Marshal.ThrowExceptionForHR(Vol().GetMasterVolumeLevelScalar(out v)); return v; }
}
"@
[void][Win]::SetProcessDPIAware()          # window coordinates in real pixels
Add-Type -AssemblyName System.Windows.Forms

# ---------------------------------------------------------------- MIDI ports
function Find-Port($count, $getName) {
  for ($i = 0; $i -lt $count; $i++) {
    $name = & $getName ([uint32]$i)
    if ($name -match "APC" -and $name -notmatch "2 \(") { return [uint32]$i }
  }
  return $null
}
# The ports are opened and released at run time:
# - at Windows start-up the USB device may not be ready, so opening is retried every 5 s;
# - while Ableton Live runs, the ports are released so Live has the APC to itself, and they
#   are taken back (and the pads relit) after Live closes.
$script:hIn = [IntPtr]::Zero; $script:hOut = [IntPtr]::Zero
$script:open = $false; $script:said = ""
function Try-OpenPorts {
  $inId = Find-Port ([Apc]::midiInGetNumDevs()) { param($i) $c = New-Object Apc+INCAPS; [void][Apc]::midiInGetDevCaps($i, [ref]$c, [Runtime.InteropServices.Marshal]::SizeOf($c)); $c.szPname }
  $outId = Find-Port ([Apc]::midiOutGetNumDevs()) { param($i) $c = New-Object Apc+OUTCAPS; [void][Apc]::midiOutGetDevCaps($i, [ref]$c, [Runtime.InteropServices.Marshal]::SizeOf($c)); $c.szPname }
  $why = ""
  if ($null -eq $inId -or $null -eq $outId) { $why = "APC mini not found (plugged in?)" }
  else {
    $h = [IntPtr]::Zero
    $r = [Apc]::OpenIn($inId, [ref]$h)
    if ($r -ne 0) { $why = "APC input busy (close any DAW, game page or other listener)" }
    else {
      $o = [IntPtr]::Zero
      $r = [Apc]::midiOutOpen([ref]$o, $outId, [IntPtr]::Zero, [IntPtr]::Zero, 0)
      if ($r -eq 0) {
        $script:hIn = $h; $script:hOut = $o; $script:open = $true; $script:said = ""
        [void][Apc]::midiInStart($h)
        return $true
      }
      [void][Apc]::midiInClose($h); $why = "APC output busy"
    }
  }
  if ($why -ne $script:said) { Write-Host "$why - retrying every 5 s"; $script:said = $why }
  return $false
}
function Close-Ports($clearLeds) {
  if (-not $script:open) { return }
  if ($clearLeds) { for ($n = 0; $n -lt 64; $n++) { Pad $n 0 }; for ($i = 0; $i -lt 8; $i++) { SceneLed $i 0 } }
  [void][Apc]::midiInStop($script:hIn); [void][Apc]::midiInClose($script:hIn)
  [void][Apc]::midiOutClose($script:hOut)
  $script:open = $false
  [uint32]$q = 0; while ([Apc]::Queue.TryTake([ref]$q)) { }     # drop anything still queued
}
$script:holdUntil = [DateTime]::MinValue
$script:wasHeld = $false
function Is-Held { return [DateTime]::Now -lt $script:holdUntil }
function Ableton-Running { [bool](Get-Process -Name "Ableton Live*" -ErrorAction SilentlyContinue) }

function Send($status, $d1, $d2) {
  if (-not $script:open) { return }
  [void][Apc]::midiOutShortMsg($script:hOut, [uint32]($status -bor ($d1 -shl 8) -bor ($d2 -shl 16)))
}
function Pad($n, $vel) { Send 0x96 $n $vel }          # channel 7 = full brightness
function SceneLed($i, $v) { Send 0x90 (112 + $i) $v }  # 0 off, 1 on, 2 blink

# ---------------------------------------------------------------- config
$positron = Join-Path $env:LOCALAPPDATA "Programs\Positron\bin\positron.cmd"
# Chrome if installed (either install location), else Edge; both have Web MIDI for the games.
$chrome = @(
  "C:\Program Files\Google\Chrome\Application\chrome.exe",
  (Join-Path $env:LOCALAPPDATA "Google\Chrome\Application\chrome.exe"),
  "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $chrome) { $chrome = "msedge.exe" }
$bookmarksFile = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data\Default\Bookmarks"
$editorFile = Join-Path $PSScriptRoot "editor.html"
$wsDir = Join-Path $PSScriptRoot "workspaces"

$script:cfg = $null
$script:page = 0
$script:lastPress = $null

# A relative path in shortcuts.json (e.g. sounds/applause.wav) is taken from this script's folder.
function Resolve-Local($p) {
  if (-not $p -or $p -match '^[a-z][a-z0-9+.-]*://' -or [IO.Path]::IsPathRooted($p)) { return $p }
  return (Join-Path $PSScriptRoot $p)
}
function Play-Sound($path) {
  # Plays a .wav inside the listener (no player window). A new sound cuts off the previous one.
  if (-not (Test-Path -LiteralPath $path)) { throw "Sound not found: $path" }
  if ($script:player) { $script:player.Stop() }
  $script:player = New-Object System.Media.SoundPlayer($path)
  $script:player.Play()
}

# ---------------------------------------------------------------- remote (the other house)
# remote.json next to this script turns on "remote" pads:
#   {"server": "https://ntfy.sh", "topic": "apc-<random>", "soundDir": "sounds", "me": "greg"}
# A remote pad posts "#<sender id> <clip file name>" to the topic. Every listener subscribed to
# the topic plays its own copy of that clip from its soundDir, and ignores its own messages.
# A message typed elsewhere (a phone link, the ntfy web page) is words naming a clip, such as
# "giggity" or "thats what she said", optionally addressed: "@rich giggity" plays only at the
# listener whose "me" is rich; with no @name it plays at every listener.
# ntfy.sh is a free public relay with no account (limits: 250 messages a day per sender,
# bursts of 60); the random topic name is the only key, so keep it private.
$script:remote = $null
$script:remoteMe = [guid]::NewGuid().ToString("N").Substring(0, 8)
$script:remoteConnect = $null; $script:remoteReader = $null; $script:remoteRead = $null
$script:remoteSends = New-Object System.Collections.ArrayList; $script:remoteRetry = [DateTime]::MinValue; $script:remoteLast = [DateTime]::Now
function Load-Remote {
  $f = Join-Path $PSScriptRoot "remote.json"
  if (-not (Test-Path -LiteralPath $f)) { return }
  $r = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $r.topic) { return }
  $server = if ($r.server) { "$($r.server)".TrimEnd("/") } else { "https://ntfy.sh" }
  $dir = if ($r.soundDir) { "$($r.soundDir)" } else { "sounds" }
  $script:remote = [pscustomobject]@{ url = "$server/$($r.topic)"; soundDir = (Resolve-Local $dir); me = "$($r.me)".Trim().ToLower() }
  Add-Type -AssemblyName System.Net.Http
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  # .NET Framework allows 2 connections per host by default and the subscription holds one.
  [Net.ServicePointManager]::DefaultConnectionLimit = [Math]::Max(10, [Net.ServicePointManager]::DefaultConnectionLimit)
  # No proxy: on .NET Framework, proxy auto-detection can stall the first request (and the pad loop).
  $handler = New-Object System.Net.Http.HttpClientHandler
  $handler.UseProxy = $false
  $script:remoteHttp = New-Object System.Net.Http.HttpClient($handler)
  $script:remoteHttp.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan   # the subscription stays open
  Write-Host "Remote pads on: sounds from the other house play from $($script:remote.soundDir)"
}
function Reset-Remote($why) {
  Write-Host "  !! remote: $why; reconnecting in 30 s"
  $script:remoteConnect = $null; $script:remoteRead = $null
  if ($script:remoteReader) { try { $script:remoteReader.Dispose() } catch { }; $script:remoteReader = $null }
  $script:remoteRetry = [DateTime]::Now.AddSeconds(30)
}
function Receive-Remote($line) {
  try { $e = $line | ConvertFrom-Json } catch { Write-Host "  !! remote: unreadable line ignored"; return }
  if ($e.event -ne "message") { return }
  $text = "$($e.message)".Trim()
  $who = "a message"
  if ($text -match '^#([0-9a-f]{8})\s+(.*)$') {
    if ($Matches[1] -eq $script:remoteMe) { return }   # our own pad press
    $text = $Matches[2]; $who = "the other house"
  }
  if ($text -match '^@(\S+)\s+(.*)$') {
    $to = $Matches[1]; $text = $Matches[2]
    if (-not $script:remote.me -or $to -ne $script:remote.me) { return }   # addressed to the other house
  }
  $clip = Find-Clip $text
  if (-not $clip) { Write-Host "  !! remote: no clip matches '$text'"; return }
  Write-Host "$(Get-Date -Format 'HH:mm:ss')  <- from ${who}: $($clip.Name)"
  try { Play-Sound $clip.FullName } catch { Write-Host "  !! $($_.Exception.Message)" }
}
function Find-Clip($text) {
  # "Giggity", "giggity.wav" and "That's what she said" all find a clip: exact file name first,
  # then the first file (alphabetically) whose name contains the words.
  $n = ("$text".ToLower() -replace "['’]", '' -replace '[^a-z0-9]+', '-').Trim('-')
  if ($n.EndsWith('-wav')) { $n = $n.Substring(0, $n.Length - 4) }
  if (-not $n) { return $null }
  $all = @(Get-ChildItem -LiteralPath $script:remote.soundDir -Filter *.wav -File -ErrorAction SilentlyContinue | Sort-Object Name)
  $hit = $all | Where-Object { $_.BaseName -eq $n } | Select-Object -First 1
  if (-not $hit) { $hit = $all | Where-Object { $_.BaseName -like "*$n*" } | Select-Object -First 1 }
  return $hit
}
function Poll-Remote {
  # Called on every pass of the main loop; never blocks.
  if (-not $script:remote) { return }
  foreach ($t in @($script:remoteSends | Where-Object { $_.IsCompleted })) {
    $script:remoteSends.Remove($t)
    try {
      if ($t.IsFaulted) { Write-Host "  !! remote send failed: $($t.Exception.InnerException.Message)" }
      elseif ($t.IsCanceled) { Write-Host "  !! remote send canceled" }
      else {
        if (-not $t.Result.IsSuccessStatusCode) { Write-Host "  !! remote send refused: HTTP $([int]$t.Result.StatusCode)" }
        $t.Result.Dispose()
      }
    } catch { Write-Host "  !! remote send: $($_.Exception.Message)" }
  }
  try {
    if ($script:remoteConnect) {
      if (-not $script:remoteConnect.IsCompleted) { return }
      $t = $script:remoteConnect; $script:remoteConnect = $null
      if ($t.IsFaulted) { Reset-Remote $t.Exception.InnerException.Message; return }
      if (-not $t.Result.IsSuccessStatusCode) { Reset-Remote "HTTP $([int]$t.Result.StatusCode)"; return }
      $script:remoteReader = New-Object System.IO.StreamReader($t.Result.Content.ReadAsStreamAsync().Result)
      $script:remoteRead = $script:remoteReader.ReadLineAsync()
      $script:remoteLast = [DateTime]::Now
      Write-Host "Remote: listening for the other house."
      return
    }
    if ($script:remoteRead) {
      if (-not $script:remoteRead.IsCompleted) {
        # The relay sends a keepalive about every 45 s; silence for 2 minutes means a dead link.
        if (([DateTime]::Now - $script:remoteLast).TotalSeconds -gt 120) { Reset-Remote "no keepalive for 2 minutes" }
        return
      }
      $t = $script:remoteRead
      if ($t.IsFaulted) { Reset-Remote $t.Exception.InnerException.Message; return }
      if ($null -eq $t.Result) { Reset-Remote "the relay closed the connection"; return }
      $script:remoteLast = [DateTime]::Now
      $script:remoteRead = $script:remoteReader.ReadLineAsync()
      Receive-Remote $t.Result
      return
    }
    if ([DateTime]::Now -ge $script:remoteRetry) {
      $script:remoteConnect = $script:remoteHttp.GetAsync("$($script:remote.url)/json", [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead)
    }
  } catch { Reset-Remote $_.Exception.Message }
}

function Load-Config { $script:cfg = Get-Content $Config -Raw -Encoding UTF8 | ConvertFrom-Json }
function Page-Shortcuts($p) {
  if ($p -lt @($script:cfg.pages).Count) { return @($script:cfg.pages[$p].shortcuts | Where-Object { $_ }) }
  return @()
}
function Light-Page {
  if (Is-Held) { return }          # a game page owns the LEDs right now
  for ($n = 0; $n -lt 64; $n++) { Pad $n 0 }
  foreach ($s in (Page-Shortcuts $script:page)) { Pad ([int]$s.pad) ([int]$s.color) }
  for ($i = 0; $i -lt 8; $i++) {
    if ($i -eq $script:page) { SceneLed $i 2 }
    elseif ((Page-Shortcuts $i).Count -gt 0) { SceneLed $i 1 }
    else { SceneLed $i 0 }
  }
}
function Find-Shortcut($p, $padNo) { Page-Shortcuts $p | Where-Object { [int]$_.pad -eq $padNo } | Select-Object -First 1 }

# ---------------------------------------------------------------- actions
function Get-BookmarkTree {
  # All bookmark-bar folders as "A/B/C" paths with their direct URL counts.
  $root = (Get-Content $bookmarksFile -Raw -Encoding UTF8 | ConvertFrom-Json).roots.bookmark_bar
  $out = New-Object System.Collections.ArrayList
  $walk = {
    param($node, $path)
    foreach ($c in @($node.children)) {
      if ($c.type -eq "folder") {
        $p = if ($path) { "$path/$($c.name)" } else { $c.name }
        [void]$out.Add([pscustomobject]@{ path = $p; urls = @($c.children | Where-Object { $_.type -eq "url" }).Count })
        & $walk $c $p
      }
    }
  }
  & $walk $root ""
  return $out
}
function Get-BookmarkUrls($folderPath) {
  # URLs directly inside the folder (subfolders skipped). Read at press time.
  $node = (Get-Content $bookmarksFile -Raw -Encoding UTF8 | ConvertFrom-Json).roots.bookmark_bar
  foreach ($part in $folderPath.Split("/")) {
    $node = $node.children | Where-Object { $_.type -eq "folder" -and $_.name -eq $part } | Select-Object -First 1
    if ($null -eq $node) { throw "Bookmark folder '$folderPath' not found" }
  }
  return @($node.children | Where-Object { $_.type -eq "url" } | ForEach-Object { $_.url })
}
function Get-Workspace($folder, $claude) {
  # One generated .code-workspace per folder; the optional task starts claude when it opens.
  $slug = ($folder -replace '^[A-Za-z]:[\\/]+Users[\\/]+[^\\/]+[\\/]+', '' -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLower()
  if ($claude) { $slug += "-claude" }
  if (-not (Test-Path $wsDir)) { [void](New-Item -ItemType Directory $wsDir) }
  $file = Join-Path $wsDir "$slug.code-workspace"
  $ws = [ordered]@{ folders = @(@{ path = ($folder -replace '\\', '/') }) }
  if ($claude) {
    $ws.tasks = @{ version = "2.0.0"; tasks = @(@{
      label = "claude"; type = "shell"; command = "claude"; isBackground = $true; problemMatcher = @()
      runOptions = @{ runOn = "folderOpen" }
      presentation = @{ reveal = "always"; focus = $true; panel = "dedicated" } }) }
  }
  [IO.File]::WriteAllText($file, ($ws | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
  return $file
}
# ---- windows: close, tile, minimise
$ShellClasses = @("Progman", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "WorkerW")
function Get-AppWindows {
  $names = @{}
  foreach ($w in [Win]::List()) {
    if ($ShellClasses -contains $w.Class) { continue }
    if (-not $names.ContainsKey($w.Pid)) {
      $names[$w.Pid] = try { (Get-Process -Id $w.Pid -ErrorAction Stop).ProcessName } catch { "?" }
    }
    [pscustomobject]@{ Handle = $w.Handle; Proc = $names[$w.Pid]; Title = $w.Title; Class = $w.Class }
  }
}
function Close-Window($w) { [void][Win]::PostMessage($w.Handle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }  # WM_CLOSE: the app may still ask about unsaved work
function Protected-Procs { $p = @($script:cfg.protect); if ($p.Count -eq 0 -or -not $p[0]) { $p = @("WindowsTerminal", "OpenConsole", "conhost", "cmd", "powershell", "pwsh") }; return $p }

function Save-Office {
  # Excel/Word documents with unsaved changes are saved to Dropbox\00-Inbox (or Documents when
  # there is no such folder) under invented names (autosave-<time>-<n>-<name>) before closing.
  # Existing files are never overwritten.
  $inbox = Join-Path $env:USERPROFILE "Dropbox\00-Inbox"
  if (-not (Test-Path -LiteralPath $inbox)) { $inbox = [Environment]::GetFolderPath("MyDocuments") }
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"; $n = 0
  $xl = try { [Runtime.InteropServices.Marshal]::GetActiveObject("Excel.Application") } catch { $null }
  if ($xl) {
    foreach ($wb in @($xl.Workbooks)) {
      if ($wb.Saved) { continue }
      $n++; $base = [IO.Path]::GetFileNameWithoutExtension($wb.Name)
      if ($wb.Path) { $t = Join-Path $inbox ("autosave-$stamp-$n-$base" + [IO.Path]::GetExtension($wb.Name)); $wb.SaveCopyAs($t) }
      else { $t = Join-Path $inbox "autosave-$stamp-$n-$base.xlsx"; $wb.SaveAs($t, 51) }
      $wb.Saved = $true; Write-Host "     saved $t"
    }
  }
  $wd = try { [Runtime.InteropServices.Marshal]::GetActiveObject("Word.Application") } catch { $null }
  if ($wd) {
    foreach ($d in @($wd.Documents)) {
      if ($d.Saved) { continue }
      $n++; $base = [IO.Path]::GetFileNameWithoutExtension($d.Name)
      $t = Join-Path $inbox "autosave-$stamp-$n-$base.docx"
      $d.SaveAs2($t, 16); Write-Host "     saved $t"     # the original file on disk is left as it was
    }
  }
}
function Close-Apps($apps) {
  $n = 0
  foreach ($w in Get-AppWindows) {
    $hit = ($apps -contains "explorer" -and $w.Class -eq "CabinetWClass") -or ($w.Proc -ne "explorer" -and $apps -contains $w.Proc)
    if ($hit) { Close-Window $w; $n++ }
  }
  Write-Host "     closed $n window(s)"
}
function Close-All {
  Save-Office
  $keep = Protected-Procs; $n = 0
  foreach ($w in Get-AppWindows) {
    if ($keep -contains $w.Proc) { continue }
    if ($w.Proc -eq "explorer" -and $w.Class -ne "CabinetWClass") { continue }
    Close-Window $w; $n++
  }
  Write-Host "     closed $n window(s); kept: $($keep -join ', ')"
}
function Tile-App($app, $minimizeOthers) {
  $all = @(Get-AppWindows)
  $mine = @($all | Where-Object { $_.Proc -eq $app })
  if ($minimizeOthers) { foreach ($w in $all) { if ($w.Proc -ne $app) { [void][Win]::ShowWindow($w.Handle, 6) } } }
  if ($mine.Count -eq 0) { throw "No $app windows open" }
  $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $cols = [math]::Ceiling([math]::Sqrt($mine.Count)); $rows = [math]::Ceiling($mine.Count / $cols)
  $cw = [int]($wa.Width / $cols); $rh = [int]($wa.Height / $rows)
  for ($i = 0; $i -lt $mine.Count; $i++) {
    $h = $mine[$i].Handle
    [void][Win]::ShowWindow($h, 9)    # restore if minimised or maximised
    [void][Win]::MoveWindow($h, $wa.X + ($i % $cols) * $cw, $wa.Y + [math]::Floor($i / $cols) * $rh, $cw, $rh, $true)
  }
  Write-Host "     tiled $($mine.Count) $app window(s) $cols x $rows"
}

# ---- master volume from a fader, with the Windows volume flyout as feedback
$script:lastOsd = [DateTime]::MinValue
function Set-Volume($v) {
  if (([DateTime]::Now - $script:lastOsd).TotalMilliseconds -gt 700) {
    # Volume-up then volume-down keys make Windows show its volume flyout; it hides itself after a moment.
    foreach ($vk in 0xAF, 0xAE) { [Win]::keybd_event($vk, 0, 0, [UIntPtr]::Zero); [Win]::keybd_event($vk, 0, 2, [UIntPtr]::Zero) }
    $script:lastOsd = [DateTime]::Now
  }
  [Audio]::Set([float]$v)   # absolute level, set after the keys so it wins
}

# ---- key presses sent to whatever window has focus (e.g. a game)
# Each key goes out with both its virtual-key code and its hardware scan code, because games
# that read raw input (RDR2) look at the scan code. A pad holds its keys down until released.
$ExtendedVKs = @(0x5B, 0x5C, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x24, 0x23, 0x21, 0x22, 0xA3, 0xA5)
function Get-VK($name) {
  $n = "$name".Trim().ToUpper()
  if ($n -match '^[A-Z0-9]$') { return [int][char]$n }
  if ($n -match '^F([1-9]|1[0-9]|2[0-4])$') { return 0x6F + [int]$Matches[1] }
  $named = @{ ESC = 0x1B; ESCAPE = 0x1B; TAB = 0x09; SPACE = 0x20; ENTER = 0x0D; BACKSPACE = 0x08
    SHIFT = 0xA0; CTRL = 0xA2; CONTROL = 0xA2; ALT = 0xA4; WIN = 0x5B; CAPSLOCK = 0x14; CAPS = 0x14
    UP = 0x26; DOWN = 0x28; LEFT = 0x25; RIGHT = 0x27; INSERT = 0x2D; DELETE = 0x2E; HOME = 0x24; END = 0x23
    PAGEUP = 0x21; PAGEDOWN = 0x22; TILDE = 0xC0; BACKQUOTE = 0xC0 }
  if ($named.ContainsKey($n)) { return $named[$n] }
  throw "Unknown key '$name'"
}
function Send-Key($vk, $up) {
  $scan = [byte]([Win]::MapVirtualKey([uint32]$vk, 0) -band 0xFF)
  $flags = 0; if ($ExtendedVKs -contains $vk) { $flags = $flags -bor 1 }; if ($up) { $flags = $flags -bor 2 }
  [Win]::keybd_event([byte]$vk, $scan, [uint32]$flags, [UIntPtr]::Zero)
}
$script:held = @{}     # pad -> list of VKs currently held down
function Keys-Down($padNo, $keys) {
  $vks = @($keys | ForEach-Object { Get-VK $_ })
  foreach ($vk in $vks) { Send-Key $vk $false; Start-Sleep -Milliseconds 15 }
  $script:held[$padNo] = $vks
}
function Keys-Up($padNo) {
  if (-not $script:held.ContainsKey($padNo)) { return $false }
  $vks = $script:held[$padNo]; [array]::Reverse($vks)
  foreach ($vk in $vks) { Send-Key $vk $true }
  $script:held.Remove($padNo); return $true
}

# ---- pages that switch on by themselves while a program runs ("appPages" in shortcuts.json)
$script:autoPrev = $null; $script:autoProc = $null
function Check-AppPages {
  $hit = $null
  foreach ($ap in @($script:cfg.appPages)) {
    if ($ap -and (Get-Process -Name $ap.process -ErrorAction SilentlyContinue)) { $hit = $ap; break }
  }
  if ($hit -and $script:autoProc -ne $hit.process) {
    if ($null -eq $script:autoProc) { $script:autoPrev = $script:page }
    $script:autoProc = $hit.process; $script:page = [int]$hit.page; Light-Page
    Write-Host "$($hit.process) running - page $($script:page + 1)"
  } elseif (-not $hit -and $script:autoProc) {
    Write-Host "$($script:autoProc) closed - back to page $($script:autoPrev + 1)"
    $script:page = [int]$script:autoPrev; $script:autoProc = $null; Light-Page
  }
}

function Invoke-Shortcut($s) {
  Invoke-Action $s.action
  if ($s.then) { Start-Sleep -Milliseconds 300; Invoke-Action ([pscustomobject]@{ type = "file"; path = $s.then }) }
}
function Invoke-Action($a) {
  switch ($a.type) {
    "file" {
      # A path, or a protocol link such as steam://rungameid/1174180 handed to Windows.
      $a = [pscustomobject]@{ path = (Resolve-Local $a.path) }
      if ($a.path -notmatch '^[a-z][a-z0-9+.-]*://' -and -not (Test-Path -LiteralPath $a.path)) { throw "File not found: $($a.path)" }
      Start-Process -FilePath $a.path
    }
    "sound" { Play-Sound (Resolve-Local $a.path) }
    "remote" {
      # Plays the clip at the other house, not here: sends its file name; the other listener
      # plays its own copy from its soundDir (see remote.json).
      if (-not $script:remote) { throw "No remote.json next to the listener, so there is no other house to send to" }
      $name = [IO.Path]::GetFileName("$($a.path)")
      if ($name -notmatch '^[A-Za-z0-9_.-]+\.wav$') { throw "Remote pads need a .wav file name of letters, digits, _ . - only (got '$name')" }
      $body = New-Object System.Net.Http.StringContent("#$($script:remoteMe) $name")
      [void]$script:remoteSends.Add($script:remoteHttp.PostAsync($script:remote.url, $body))
      Write-Host "     sent $name to the other house"
    }
    "run" {
      # A program with arguments, e.g. a Python script. window: hidden (default), minimized or normal.
      # Returns at once; the program runs on its own.
      if (-not (Test-Path -LiteralPath $a.exe)) { throw "Program not found: $($a.exe)" }
      $style = if ($a.window) { "$($a.window)" } else { "Hidden" }
      $sp = @{ FilePath = $a.exe; WindowStyle = $style }
      $argList = @($a.args | Where-Object { $null -ne $_ } | ForEach-Object { if ("$_" -match '\s') { "`"$_`"" } else { "$_" } })
      if ($argList.Count) { $sp.ArgumentList = $argList }
      if ($a.cwd) { $sp.WorkingDirectory = $a.cwd }
      Start-Process @sp
    }
    "closeApps" { Close-Apps @($a.apps) }
    "closeAll" { Close-All }
    "tile" { Tile-App $a.app ([bool]$a.minimizeOthers) }
    "positron" {
      if (-not (Test-Path $a.folder)) { throw "Folder not found: $($a.folder)" }
      $ws = Get-Workspace $a.folder ([bool]$a.claude)
      Start-Process -FilePath $positron -ArgumentList @("-n", "`"$ws`"") -WindowStyle Hidden
    }
    { $_ -in "bookmarks", "url" } {
      $urls = if ($a.type -eq "bookmarks") { Get-BookmarkUrls $a.folder } else { @($a.urls | Where-Object { $_ }) }
      if ($urls.Count -eq 0) { throw "No URLs" }
      $chromeArgs = @()
      if ($a.newWindow) { $chromeArgs += "--new-window" }
      $chromeArgs += ($urls | ForEach-Object { "`"$_`"" })
      Write-Host "     $($urls.Count) tab(s)"
      Start-Process -FilePath $chrome -ArgumentList $chromeArgs
    }
    "editor" { Start-Process "http://localhost:$Port/" }
    default { throw "Unknown action type '$($a.type)'" }
  }
}
function Run-Pad($p, $padNo, $tap = $false) {
  $s = Find-Shortcut $p $padNo
  if (-not $s) { return $false }
  Write-Host "  -> [$($p + 1)] $($s.label)"
  if ($s.action.type -eq "keys") {
    # Held for as long as the pad is held; Release-Pad lets go. $tap (editor Test) releases at once.
    try { Keys-Down $padNo @($s.action.keys) } catch { Write-Host "  !! $($_.Exception.Message)"; return $true }
    if ($p -eq $script:page) { Pad $padNo 3 }
    if ($tap) { Start-Sleep -Milliseconds 80; Release-Pad $padNo }
    return $true
  }
  if ($p -eq $script:page) { Pad $padNo 3 }
  try { Invoke-Shortcut $s } catch { Write-Host "  !! $($_.Exception.Message)" }
  Start-Sleep -Milliseconds 250
  if ($p -eq $script:page) { Pad $padNo ([int]$s.color) }
  return $true
}
function Release-Pad($padNo) {
  if (Keys-Up $padNo) {
    $s = Find-Shortcut $script:page $padNo
    if ($s) { Pad $padNo ([int]$s.color) }
  }
}

# ---------------------------------------------------------------- HTTP (editor)
# A minimal HTTP server on a plain TCP socket bound to 127.0.0.1 only. (System.Net.HttpListener
# needs a Windows URL reservation and failed silently here; a loopback socket needs nothing.)
$http = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
try { $http.Start() } catch {
  Write-Host "!! Could not start the pad map on port $Port ($($_.Exception.Message))."
  Write-Host "!! Pads still work; start with -Port <other> to get the map."
  $http = $null
}
$pending = if ($http) { $http.AcceptTcpClientAsync() } else { [System.Threading.Tasks.Task]::Delay(-1) }   # Delay(-1) never completes
$okHosts = @("localhost:$Port", "127.0.0.1:$Port")

function Read-Request($client) {
  $s = $client.GetStream(); $s.ReadTimeout = 3000
  # Browsers open spare connections that may never send anything; drop those quickly so a
  # silent socket cannot stall pad handling for the full read timeout.
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not $s.DataAvailable -and $sw.ElapsedMilliseconds -lt 300) { Start-Sleep -Milliseconds 5 }
  if (-not $s.DataAvailable) { return $null }
  $buf = New-Object byte[] 65536; $ms = New-Object IO.MemoryStream; $headEnd = -1
  while ($headEnd -lt 0) {
    $n = $s.Read($buf, 0, $buf.Length); if ($n -le 0) { return $null }
    $ms.Write($buf, 0, $n)
    $headEnd = [Text.Encoding]::ASCII.GetString($ms.ToArray()).IndexOf("`r`n`r`n")
  }
  $all = $ms.ToArray()
  $lines = [Text.Encoding]::ASCII.GetString($all, 0, $headEnd) -split "`r`n"
  $method, $target = $lines[0].Split(" ")[0, 1]
  $headers = @{}
  foreach ($l in $lines[1..($lines.Count - 1)]) { $i = $l.IndexOf(":"); if ($i -gt 0) { $headers[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim() } }
  $len = if ($headers["content-length"]) { [int]$headers["content-length"] } else { 0 }
  $body = New-Object IO.MemoryStream
  $body.Write($all, $headEnd + 4, $all.Length - $headEnd - 4)
  while ($body.Length -lt $len) { $n = $s.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; $body.Write($buf, 0, $n) }
  $path, $qs = $target.Split("?", 2)
  $query = @{}
  if ($qs) { foreach ($kv in $qs.Split("&")) { $k, $v = $kv.Split("=", 2); $query[[Uri]::UnescapeDataString($k)] = [Uri]::UnescapeDataString(("$v" -replace '\+', ' ')) } }
  [pscustomobject]@{ Method = $method; Path = $path; Query = $query; Headers = $headers
    Body = [Text.Encoding]::UTF8.GetString($body.ToArray()); Stream = $s; Client = $client }
}
function Reply($req, $code, $body, $type = "application/json; charset=utf-8") {
  $bytes = [Text.Encoding]::UTF8.GetBytes($body)
  $head = "HTTP/1.1 $code X`r`nContent-Type: $type`r`nContent-Length: $($bytes.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
  $hb = [Text.Encoding]::ASCII.GetBytes($head)
  $req.Stream.Write($hb, 0, $hb.Length); $req.Stream.Write($bytes, 0, $bytes.Length)
  $req.Client.Close()
}
function Read-Body($req) { return $req.Body }
function Handle($client) {
  $req = $null
  try { $req = Read-Request $client } catch { }
  if (-not $req) { $client.Close(); return }
  $path = $req.Path
  # Only this machine's own pages: wrong Host blocks DNS-rebinding; wrong Origin blocks other sites posting here.
  if ($okHosts -notcontains $req.Headers["host"]) { Reply $req 403 '{"error":"bad host"}'; return }
  if ($req.Method -eq "POST") {
    $origin = $req.Headers["origin"]
    # /api/hold only makes the listener step aside, so any page this machine serves may send it
    # (e.g. a game mod on a local dev server). Approved 2026-11-29.
    # Every other POST stays same-origin.
    $localPage = $origin -match '^http://(localhost|127\.0\.0\.1)(:\d+)?$'
    $holdOk = ($path -eq "/api/hold") -and $localPage
    if ($origin -and -not $holdOk -and ($okHosts | ForEach-Object { "http://$_" }) -notcontains $origin) { Reply $req 403 '{"error":"bad origin"}'; return }
  }
  $ctx = $req
  try {
    switch ("$($req.Method) $path") {
      "GET /" { Reply $ctx 200 ([IO.File]::ReadAllText($editorFile)) "text/html; charset=utf-8" }
      "GET /api/config" { Reply $ctx 200 ([IO.File]::ReadAllText($Config)) }
      "GET /api/state" { Reply $ctx 200 (@{ page = $script:page; lastPress = $script:lastPress; connected = $script:open; ableton = [bool]$script:paused } | ConvertTo-Json -Compress) }
      "GET /api/bookmarks" { Reply $ctx 200 (ConvertTo-Json -InputObject @(Get-BookmarkTree) -Compress) }
      "GET /api/folder" {
        $p = $req.Query["path"]
        Reply $ctx 200 (@{ exists = [bool]($p -and (Test-Path -LiteralPath $p -PathType Container)) } | ConvertTo-Json -Compress)
      }
      "POST /api/config" {
        $body = Read-Body $ctx
        $parsed = $body | ConvertFrom-Json            # throws on invalid JSON
        if (-not $parsed.pages) { throw "config has no pages" }
        if (Test-Path $Config) { Copy-Item $Config "$Config.bak" -Force }
        [IO.File]::WriteAllText($Config, $body, (New-Object Text.UTF8Encoding($false)))
        Load-Config; Light-Page
        Write-Host "  (config saved from editor)"
        Reply $ctx 200 '{"ok":true}'
      }
      "POST /api/hold" {
        # A game page asks the listener to step aside (renewed every 2 s) or hands the pads back.
        $on = [bool](Read-Body $ctx | ConvertFrom-Json).on
        $was = Is-Held
        $script:holdUntil = if ($on) { [DateTime]::Now.AddSeconds(6) } else { [DateTime]::Now.AddMilliseconds(700) }  # 0.7 s lets the page's own blackout land first
        if ($on -and -not $was) { Write-Host "Game page open - pads handed to the game." }
        Reply $ctx 200 '{"ok":true}'
      }
      "POST /api/page" {
        $p = [int](Read-Body $ctx | ConvertFrom-Json).page
        if ($p -ge 0 -and $p -lt 8) { $script:page = $p; Light-Page }
        Reply $ctx 200 '{"ok":true}'
      }
      "POST /api/run" {
        $b = Read-Body $ctx | ConvertFrom-Json
        $ok = Run-Pad ([int]$b.page) ([int]$b.pad) $true
        Reply $ctx 200 (@{ ok = $ok } | ConvertTo-Json -Compress)
      }
      default {
        # Static files for the pad games: /games/<name>.html|.js|.css from the games folder only.
        if ($req.Method -eq "GET" -and $path -match '^/games/([A-Za-z0-9_-]+\.(html|js|css))$') {
          $f = Join-Path (Join-Path $PSScriptRoot "games") $Matches[1]
          if (Test-Path -LiteralPath $f) {
            $type = @{ html = "text/html; charset=utf-8"; js = "text/javascript; charset=utf-8"; css = "text/css; charset=utf-8" }[$Matches[2]]
            Reply $ctx 200 ([IO.File]::ReadAllText($f)) $type; return
          }
        }
        if ($req.Method -eq "GET" -and $path -eq "/games/") { Reply $ctx 200 ([IO.File]::ReadAllText((Join-Path $PSScriptRoot "games\index.html"))) "text/html; charset=utf-8"; return }
        Reply $ctx 404 '{"error":"not found"}'
      }
    }
  } catch {
    Write-Host "  !! editor request failed: $($_.Exception.Message)"
    try { Reply $ctx 500 (@{ error = $_.Exception.Message } | ConvertTo-Json -Compress) } catch {}
  }
}

# ---------------------------------------------------------------- main loop
Load-Config
try { Load-Remote } catch { Write-Host "  !! remote.json: $($_.Exception.Message) - remote pads off" }
Write-Host "Editor: http://localhost:$Port/"
if ($OpenEditor -and $http) { Start-Process "http://localhost:$Port/" }
Write-Host "Scene buttons (right column) switch pages. Every incoming message is logged. Ctrl+C to stop."
Write-Host "While Ableton Live runs, the APC is handed over to Live; the buttons come back when Live closes."

[uint32]$m = 0
$nextCheck = [DateTime]::MinValue
$script:paused = $false
try {
  while ($true) {
    if ($pending.IsCompleted) {
      $client = $pending.Result
      $pending = $http.AcceptTcpClientAsync()
      Handle $client
    }
    try { Poll-Remote } catch { Write-Host "  !! remote: $($_.Exception.Message)" }
    # Once a second: hand the APC to Ableton, take it back, or retry opening it.
    if ([DateTime]::Now -ge $nextCheck) {
      $nextCheck = [DateTime]::Now.AddSeconds(1)
      if ($script:open) { Check-AppPages }
      $live = Ableton-Running
      if ($live -and $script:open) { Close-Ports $false; $script:paused = $true; Write-Host "Ableton Live started - APC released to Live." }
      elseif ($live) { $script:paused = $true }
      elseif (-not $script:open) {
        if ($script:paused) { Write-Host "Ableton Live closed - taking the APC back."; $script:paused = $false; Start-Sleep -Seconds 2 }
        if (Try-OpenPorts) { Light-Page; Write-Host "Listening on APC mini mk2." }
        else { $nextCheck = [DateTime]::Now.AddSeconds(5) }
      }
    }
    $heldNow = Is-Held
    if ($script:wasHeld -and -not $heldNow) { Write-Host "Game page closed - pads back."; $script:wasHeld = $false; Light-Page }
    $script:wasHeld = $heldNow
    if (-not $script:open) { Start-Sleep -Milliseconds 30; continue }
    if (-not [Apc]::Queue.TryTake([ref]$m, 30)) { continue }
    if ($heldNow) { continue }      # pads and faders belong to the game page
    $status = $m -band 0xFF; $d1 = ($m -shr 8) -band 0x7F; $d2 = ($m -shr 16) -band 0x7F
    $type = $status -band 0xF0; $ch = ($status -band 0x0F) + 1
    $kind = switch ($type) { 0x90 { if ($d2 -gt 0) { "note-on " } else { "note-off" } } 0x80 { "note-off" } 0xB0 { "CC      " } default { "other   " } }
    Write-Host ("{0}  {1} ch{2} {3,3} {4,3}" -f (Get-Date -Format "HH:mm:ss.fff"), $kind, $ch, $d1, $d2)
    if ($type -eq 0xB0) {
      $f = if ($script:cfg.faders) { $script:cfg.faders."$d1" } else { $null }
      if ($f -eq "volume") { try { Set-Volume ($d2 / 127.0) } catch { Write-Host "  !! volume: $($_.Exception.Message)" } }
      continue
    }
    if ($type -eq 0x80 -or ($type -eq 0x90 -and $d2 -eq 0)) { if ($d1 -lt 64) { Release-Pad $d1 }; continue }
    if ($type -ne 0x90) { continue }
    $script:lastPress = @{ note = $d1; t = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
    if ($d1 -ge 112 -and $d1 -le 119) { $script:page = $d1 - 112; Light-Page; Write-Host "  page $($script:page + 1)"; continue }
    if ($d1 -lt 64) { [void](Run-Pad $script:page $d1) }
  }
} finally {
  Close-Ports $true
  if ($http) { $http.Stop() }
  Write-Host "Stopped."
}
