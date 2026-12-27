param([string]$OutputDirectory = (Join-Path $PSScriptRoot '../build/windows'))
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot/windows.ps1" build -OutputDirectory $OutputDirectory
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class XstTestWindow {
    [DllImport("user32",CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr w,int m,IntPtr a,IntPtr b);
    [DllImport("user32")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32")] public static extern int GetWindowLongW(IntPtr w,int index);
    [DllImport("dwmapi")] public static extern int DwmGetWindowAttribute(IntPtr w,int attribute,out int value,int size);
    [StructLayout(LayoutKind.Sequential)] struct IconId { public uint size; public IntPtr window; public uint id; public Guid guid; }
    [DllImport("shell32")] static extern int Shell_NotifyIconGetRect(ref IconId id,out Rect bounds);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr w,System.Text.StringBuilder value,int capacity);
    public static string Title(IntPtr w) {
        var value=new System.Text.StringBuilder(128);
        GetWindowText(w,value,value.Capacity);
        return value.ToString();
    }
    public static bool HasTrayIcon(IntPtr window) {
        var id=new IconId{size=(uint)Marshal.SizeOf(typeof(IconId)),window=window,id=1};
        Rect bounds;return Shell_NotifyIconGetRect(ref id,out bounds)>=0;
    }
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern IntPtr GetProp(IntPtr w,string name);
    public delegate bool Visit(IntPtr w, IntPtr param);
    [DllImport("user32")] public static extern bool EnumWindows(Visit v,IntPtr arg);
    [DllImport("user32")] public static extern uint GetWindowThreadProcessId(IntPtr w,out uint pid);
    [DllImport("user32",CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr w,System.Text.StringBuilder s,int n);
    [DllImport("user32",CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr w,int msg,IntPtr zero,string value);
    [DllImport("user32")] static extern IntPtr GetWindow(IntPtr w,uint command);
    [DllImport("user32")] public static extern bool IsWindowEnabled(IntPtr w);
    public static IntPtr OwnedPanel(IntPtr owner,string title) {
        IntPtr result=IntPtr.Zero;
        EnumWindows(delegate(IntPtr w,IntPtr unused) {
            if(GetWindow(w,4)!=owner || !IsWindowVisible(w) || Title(w)!=title) return true;
            result=w;
            return false;
        },IntPtr.Zero);
        return result;
    }
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct GuiThreadInfo {
        public int size,flags;
        public IntPtr active,focus,capture,menuOwner,moveSize,caret;
        public Rect rcCaret;
    }
    [DllImport("user32")] private static extern bool GetGUIThreadInfo(uint thread,ref GuiThreadInfo info);
    [DllImport("user32")] private static extern IntPtr GetAncestor(IntPtr window,uint flags);
    [DllImport("user32")] private static extern uint MapVirtualKey(uint key,uint mode);
    public static void KeyInEditor(IntPtr editor,uint key) {
        uint pid,thread=GetWindowThreadProcessId(editor,out pid);
        var info=new GuiThreadInfo();info.size=Marshal.SizeOf(info);
        if(!GetGUIThreadInfo(thread,ref info) || GetAncestor(info.focus,2)!=editor)
            throw new InvalidOperationException("设置窗口没有键盘焦点。");
        long flags=1L | ((long)MapVirtualKey(key,0)<<16);
        PostMessage(info.focus,0x100,(IntPtr)(long)key,(IntPtr)flags);
        PostMessage(info.focus,0x101,(IntPtr)(long)key,(IntPtr)(flags|0xC0000000L));
    }
    [DllImport("user32")] public static extern bool GetClientRect(IntPtr w,out Rect bounds);
    [DllImport("user32")] private static extern bool GetWindowRect(IntPtr w,out Rect bounds);
    [StructLayout(LayoutKind.Sequential)] private struct Point {public int X,Y;}
    [DllImport("user32")] private static extern bool ClientToScreen(IntPtr w,ref Point point);
    [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    public static void CheckPanel(IntPtr w,int closeX,int closeY,bool hasShadow) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            Rect window,client;
            if(!GetWindowRect(w,out window) || !GetClientRect(w,out client) ||
               window.Right-window.Left!=client.Right || window.Bottom-window.Top!=client.Bottom)
                throw new InvalidOperationException("弹窗圆角外仍留有系统窗框。");
            // The visible panel is inset from the HWND by its transparent shadow.
            int title=(window.Left+window.Right)/2;
            if(SendMessage(w,0x84,IntPtr.Zero,(IntPtr)((title&0xffff)|(closeY<<16))).ToInt32()!=2 ||
               SendMessage(w,0x84,IntPtr.Zero,(IntPtr)((closeX&0xffff)|(closeY<<16))).ToInt32()!=1)
                throw new InvalidOperationException("弹窗标题拖动区和关闭按钮未正确分开。");
            if(hasShadow && SendMessage(w,0x84,IntPtr.Zero,(IntPtr)((title&0xffff)|((window.Top+2)<<16))).ToInt32()!=-1)
                throw new InvalidOperationException("弹窗阴影不应拦截鼠标。");
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
    [DllImport("user32")] static extern bool SetWindowPos(IntPtr w,IntPtr after,int x,int y,int width,int height,uint flags);
    [DllImport("user32")] static extern int GetWindowRgnBox(IntPtr w,out Rect bounds);
    public static void CheckLiveResize(IntPtr w) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            Rect original;
            if(!GetClientRect(w,out original)) throw new InvalidOperationException("无法读取窗口尺寸");
            const uint flags=0x16; // SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
            SendMessage(w,0x231,IntPtr.Zero,IntPtr.Zero); // WM_ENTERSIZEMOVE
            try {
                foreach(int step in new[]{1,2,3,1}) {
                    int width=original.Right+step*30, height=original.Bottom+step*19;
                    Rect clip;
                    if(!SetWindowPos(w,IntPtr.Zero,0,0,width,height,flags) ||
                       (GetWindowRgnBox(w,out clip)!=0 && (clip.Right<width || clip.Bottom<height)))
                        throw new InvalidOperationException("调整大小时窗口裁剪区落后于客户区。");
                }
            } finally {
                SetWindowPos(w,IntPtr.Zero,0,0,original.Right,original.Bottom,flags);
                SendMessage(w,0x232,IntPtr.Zero,IntPtr.Zero); // WM_EXITSIZEMOVE
            }
            CheckFrame(w);
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
    public static void CheckFrame(IntPtr w) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            Rect window,client;
            if(!GetWindowRect(w,out window) || !GetClientRect(w,out client) ||
               client.Right!=window.Right-window.Left || client.Bottom!=window.Bottom-window.Top)
                throw new InvalidOperationException("普通窗口的客户区未铺满窗口，可能露出系统边框。");
            int[] xs={window.Left+1,(window.Left+window.Right)/2,window.Right-2};
            int[] ys={window.Top+1,(window.Top+window.Bottom)/2,window.Bottom-2};
            int[] hits={13,12,14,10,0,11,16,15,17}; // HTTOPLEFT through HTBOTTOMRIGHT, in screen order
            for(int i=0;i<hits.Length;i++) {
                if(hits[i]==0) continue;
                var point=(IntPtr)((xs[i%3]&0xffff)|(ys[i/3]<<16));
                if(SendMessage(w,0x84,IntPtr.Zero,point).ToInt32()!=hits[i])
                    throw new InvalidOperationException("窗口缩放命中区失效，预期 HT 值 "+hits[i]);
            }
            double scale=GetDpiForWindow(w)/96.0;
            // The outermost corner pixel may be cut away by DWM. Check the usable
            // diagonal grip well inside the rounded corner, beyond the straight strip.
            int inset=(int)Math.Round(8*scale);
            foreach (int i in new[] {0,2,6,8}) {
                int px=i%3==0 ? window.Left+inset : window.Right-inset;
                int py=i/3==0 ? window.Top+inset : window.Bottom-inset;
                if(SendMessage(w,0x84,IntPtr.Zero,(IntPtr)((px&0xffff)|(py<<16))).ToInt32()!=hits[i])
                    throw new InvalidOperationException("窗口圆角内侧无法斜向缩放，预期 HT 值 "+hits[i]);
            }
            // Just inside the 4 DIP resize strip, the close button must already be live.
            int x=window.Right-(int)Math.Ceiling(6*scale), y=window.Top+(int)Math.Round(16*scale);
            if(SendMessage(w,0x84,IntPtr.Zero,(IntPtr)((x&0xffff)|(y<<16))).ToInt32()!=20)
                throw new InvalidOperationException("关闭按钮和右侧缩放区之间存在空隙。");
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
    [DllImport("user32")] public static extern bool ShowWindow(IntPtr w,int command);
    [DllImport("user32")] static extern bool SetForegroundWindow(IntPtr w);
    public static void OpenContext(IntPtr w,double fx,double fy) {
        ShowWindow(w,5);
        SetForegroundWindow(w);
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        Rect bounds;GetClientRect(w,out bounds);
        var point=new Point{X=(int)(bounds.Right*fx),Y=(int)(bounds.Bottom*fy)};
        ClientToScreen(w,ref point);
        SetThreadDpiAwarenessContext(previous);
        PostMessage(w,0x7b,w,(IntPtr)((point.X&0xffff)|(point.Y<<16)));
    }
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetMenuString(IntPtr h,uint pos,System.Text.StringBuilder s,int n,uint flags);
    [DllImport("user32")] static extern int GetMenuItemCount(IntPtr h);
    [DllImport("oleacc")] static extern int AccessibleObjectFromWindow(IntPtr w,uint id,ref Guid iid,[MarshalAs(UnmanagedType.Interface)] out object result);
    public static bool ChooseMenu(int pid,string caption) {
        bool clicked=false;
        EnumWindows(delegate(IntPtr w,IntPtr unused) {
            uint process; GetWindowThreadProcessId(w,out process);
            if(process!=pid) return true;
            var text=new System.Text.StringBuilder(512);
            GetClassName(w,text,text.Capacity);
            if(text.ToString()!="#32768") return true;
            var menu=SendMessage(w,0x01e1,IntPtr.Zero,IntPtr.Zero); // MN_GETHMENU
            for(uint i=0;(int)i<GetMenuItemCount(menu);i++) {
                GetMenuString(menu,i,text,text.Capacity,0x400);
                if(text.ToString().Split((char)9)[0]!=caption) continue;
                object obj;
                var iid=new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
                if(AccessibleObjectFromWindow(w,0xfffffffc,ref iid,out obj)!=0) continue;
                obj.GetType().InvokeMember("accDoDefaultAction",System.Reflection.BindingFlags.InvokeMethod,null,obj,new object[]{(int)i+1});
                clicked=true; return false;
            }
            return true;
        },IntPtr.Zero);
        return clicked;
    }
    [DllImport("user32")] static extern uint GetDpiForWindow(IntPtr w);
    [StructLayout(LayoutKind.Sequential)] private struct Sizing {public Point reserved,maxSize,maxPosition,minTrack,maxTrack;}
    [DllImport("user32",EntryPoint="SendMessageW")] static extern IntPtr ReadSizing(IntPtr w,int msg,IntPtr key,ref Sizing sizing);
    public static void CheckMinimum(IntPtr w) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            var bounds=new Sizing();
            ReadSizing(w,0x24,IntPtr.Zero,ref bounds);
            double scale=GetDpiForWindow(w)/96.0;
            if(bounds.minTrack.X<540*scale-0.5 || bounds.minTrack.Y<320*scale-0.5)
                throw new InvalidOperationException("终端最小尺寸未按 DPI 缩放");
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
    public static void CheckHostEditor(IntPtr settings,IntPtr form) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            var limits=new Sizing();
            ReadSizing(settings,0x24,IntPtr.Zero,ref limits);
            var scale=GetDpiForWindow(settings)/96.0;
            int width=(int)Math.Round(420*scale),height=(int)Math.Round(280*scale);
            if(limits.minTrack.X>width || limits.minTrack.Y>height || !IsWindowEnabled(settings))
                throw new InvalidOperationException("主机表单打开时设置窗口无法自由调整尺寸。");
            Rect before,after,owner;
            if(!GetWindowRect(form,out before) || !SetWindowPos(settings,IntPtr.Zero,0,0,width,height,0x16) ||
                !GetWindowRect(form,out after) || !GetWindowRect(settings,out owner) ||
                owner.Right-owner.Left!=width || owner.Bottom-owner.Top!=height ||
                before.Left!=after.Left || before.Top!=after.Top || before.Right!=after.Right || before.Bottom!=after.Bottom)
                throw new InvalidOperationException("调整设置窗口尺寸时主机表单跟随移动或缩放。");
            int x=before.Left+(int)Math.Round(100*scale),y=before.Top+(int)Math.Round(54*scale);
            if(SendMessage(form,0x84,IntPtr.Zero,(IntPtr)((x&0xffff)|(y<<16))).ToInt32()!=2)
                throw new InvalidOperationException("主机表单的标题不能拖动。");
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
    public static void EditRightPaneTitle(IntPtr w) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        Rect r; GetClientRect(w,out r);
        SetThreadDpiAwarenessContext(previous);
        double scale=GetDpiForWindow(w)/96.0;
        var pos=(IntPtr)((int)(r.Right*.75+5*scale)+((int)Math.Round(41*scale)<<16));
        SendMessage(w,0x201,(IntPtr)1,pos);
        SendMessage(w,0x200,(IntPtr)1,IntPtr.Add(pos,(int)Math.Round(2*scale)));
        SendMessage(w,0x202,IntPtr.Zero,pos);
        SendMessage(w,0x203,(IntPtr)1,pos);
        SendMessage(w,0x202,IntPtr.Zero,pos);
    }
    public static void DragPane(IntPtr w,double sx,double sy,double tx,double ty,bool cancel=false) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        Rect r; GetClientRect(w,out r);
        SetThreadDpiAwarenessContext(previous);
        double scale=GetDpiForWindow(w)/96.0;
        int bar=(int)Math.Round(36*scale);
        int y=bar+(int)((r.Bottom-bar)*sy+scale*(sy>0?15:5));
        int start=(int)(r.Right*sx)+(y<<16);
        int end=(int)(r.Right*tx)+((bar+(int)((r.Bottom-bar)*ty))<<16);
        SendMessage(w,0x201,(IntPtr)1,(IntPtr)start);
        SendMessage(w,0x200,(IntPtr)1,(IntPtr)end);
        if(cancel) SendMessage(w,0x1f,IntPtr.Zero,IntPtr.Zero);
        SendMessage(w,0x202,IntPtr.Zero,(IntPtr)end);
    }
    public static IntPtr BeginDragMiddle(IntPtr w,bool stacked,int barHeight) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        Rect r; GetClientRect(w,out r);
        SetThreadDpiAwarenessContext(previous);
        int bar=(int)Math.Round(barHeight*GetDpiForWindow(w)/96.0);
        int x=stacked ? 3*r.Right/4 : r.Right/2+1;
        int y=stacked ? (bar+r.Bottom)/2+1 : r.Bottom/2;
        int end=stacked ? x+(((bar+r.Bottom)/2-r.Bottom/8)<<16) : r.Right/3+(y<<16);
        SendMessage(w,0x201,(IntPtr)1,(IntPtr)(x+(y<<16)));
        SendMessage(w,0x200,(IntPtr)1,(IntPtr)end);
        return (IntPtr)end;
    }
    public static IntPtr Find(int id,string name="xst-terminal",long exclude=0) {
        IntPtr result=IntPtr.Zero;
        EnumWindows(delegate(IntPtr w, IntPtr arg) {
            uint pid; GetWindowThreadProcessId(w,out pid);
            if(pid==id && w.ToInt64()!=exclude) { var s=new System.Text.StringBuilder(80);GetClassName(w,s,80);
                if(s.ToString()==name || (name=="xst.remote.files" && GetProp(w,name)!=IntPtr.Zero)) { result=w;return false; } }
            return true;
        },IntPtr.Zero);
        return result;
    }
    [DllImport("user32")] public static extern bool PostMessage(IntPtr w,int m,IntPtr a,IntPtr b);
}
'@
$runDir = Join-Path ([IO.Path]::GetTempPath()) ('xst-test-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $runDir | Out-Null
$testRoot=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$testOut=(Resolve-Path $OutputDirectory).Path
try {
    cl.exe /nologo /utf-8 /std:c++20 /EHsc /MD /DUNICODE /D_UNICODE /D_WIN32_WINNT=0x0A00 "$testRoot/apps/windows/tests/updates_test.cpp" "$testOut/updates.obj" "/Fo$testOut\" "/Fe$testOut/update-tests.exe" /link windowsapp.lib shell32.lib ole32.lib
    if ($LASTEXITCODE) { throw '更新测试构建失败' }
    & "$testOut/update-tests.exe" $runDir
    if ($LASTEXITCODE) { throw '更新包选择或校验测试失败' }
    cl.exe /nologo /utf-8 /std:c++20 /EHsc /MD /DUNICODE /D_UNICODE /D_WIN32_WINNT=0x0A00 "/I$testRoot/crates/xst-core/include" "$testRoot/apps/windows/tests/remote_hosts_test.cpp" "$testRoot/apps/windows/remote.cpp" "$testRoot/apps/windows/settings.cpp" "/Fo$testOut\" "/Fe$testOut/remote-tests.exe" /link "$testRoot/target/release/xst_core.lib" windowsapp.lib comctl32.lib uxtheme.lib dwmapi.lib gdi32.lib ole32.lib shell32.lib user32.lib advapi32.lib userenv.lib ws2_32.lib bcrypt.lib ntdll.lib uuid.lib credui.lib secur32.lib dbghelp.lib iphlpapi.lib pdh.lib
    if ($LASTEXITCODE) { throw 'Windows 远程主机测试构建失败' }
    & "$testOut/remote-tests.exe" (Join-Path $runDir 'remote-test')
    if ($LASTEXITCODE) { throw 'Windows 远程主机保存或 SSH 参数检测失败' }
    # Even a redirected pipe, host marker and prompt cannot open authentication from a non-SSH parent.
    $probe=[Diagnostics.ProcessStartInfo]::new("$testOut/xst.exe",'"Password prompt"')
    $probe.UseShellExecute=$false
    $probe.RedirectStandardOutput=$true
    $probe.EnvironmentVariables['XST_SFTP_ASKPASS_HOST']='test.invalid'
    $auth=[Diagnostics.Process]::Start($probe)
    try {
        if (!$auth.WaitForExit(5000)) { $auth.Kill(); throw '无效的 OpenSSH 调用方触发了交互' }
        if ($auth.ExitCode -eq 0 -or $auth.StandardOutput.ReadToEnd()) { throw '认证入口未拒绝非 SSH 调用方' }
    } finally { $auth.Dispose() }
} catch {
    Remove-Item -LiteralPath $runDir -Recurse -Force
    throw
}
$previousTrayScope = $env:XST_TEST_TRAY_SCOPE
$env:XST_TEST_TRAY_SCOPE = [guid]::NewGuid().ToString("B")
$previousConfig = $env:XST_CONFIG_DIR
$previousTerminfo = $env:TERMINFO
$env:XST_CONFIG_DIR = $runDir
$env:TERMINFO = $runDir
$launchDir = (New-Item -Type Directory -Path (Join-Path $runDir "资源管理器 & xst's 文件夹")).FullName
$configPath=Join-Path $runDir 'config.json'
$hostsPath=Join-Path $runDir 'ssh-hosts.json'
$layoutPath=Join-Path $runDir 'layout.json'
function Read-TestLayout {
    $document=[IO.File]::ReadAllText($layoutPath) | ConvertFrom-Json
    if ($document.version -ne 1 -or $document.platform -cne 'windows' -or !$document.root) {
        throw '布局缺少有效的版本、来源平台或根节点'
    }
    return $document
}
function Read-TestConfig { [IO.File]::ReadAllText($configPath) | ConvertFrom-Json }
function Write-TestConfig($values) { [IO.File]::WriteAllText($configPath, ($values | ConvertTo-Json -Depth 20)) }
$lightAnsi=@(0..15 | ForEach-Object { '#A1B2{0:X2}' -f $_ })
Write-TestConfig @{
    appearance='light'
    light=@{ansi=$lightAnsi}
    windows=@{shell='powershell.exe -NoLogo -NoProfile';shortcuts=@{tab='Ctrl+Shift+Y'}}
}
$oldLayout=Join-Path $runDir 'layout.txt'
[IO.File]::WriteAllText($oldLayout, @'
xst-layout-1 "旧布局"
right 0.35
title "编辑器"
pane 0 "cmd.exe" "C:\\"
layers 1
pane 0 "cmd.exe" ""
remote 1 0 22 "旧主机" "test.invalid" "alice" ""
'@)
$originalLayout=(Get-FileHash -LiteralPath $oldLayout).Hash
try {
    $app = Start-Process -FilePath "$OutputDirectory/xst.exe" -WorkingDirectory $launchDir -PassThru
} finally {
    $env:XST_CONFIG_DIR = $previousConfig
    $env:TERMINFO = $previousTerminfo
}
function Send-Command([string]$text) {
    foreach ($c in ($text + [char]13).ToCharArray()) {
        [XstTestWindow]::SendMessage($handle,0x102,[IntPtr][int]$c,[IntPtr]::Zero) | Out-Null
    }
}
function Invoke-Action([int]$id) {
    [XstTestWindow]::SendMessage($handle,0x111,[IntPtr](100+$id),[IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 250
}
function Record-Shell([string]$name, [string]$expectedDirectory) {
    if ($expectedDirectory) {
        $cwdReport = Join-Path $runDir "$name-cwd"
        Send-Command ("[IO.File]::WriteAllText('" + $cwdReport.Replace("'","''") + "',(Get-Location).Path)")
    }
    Send-Command ('[IO.File]::WriteAllText(''{0}'', "$PID $([Console]::WindowWidth) $([Console]::WindowHeight) $env:TERM")' -f (Join-Path $runDir $name).Replace("'","''"))
    $path = Join-Path $runDir $name
    for ($i=0; $i -lt 150; $i++) {
        if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length) {
            if ($expectedDirectory -and [IO.File]::ReadAllText($cwdReport) -ne $expectedDirectory) {
                throw "$name 工作目录与预期不符，应为 $expectedDirectory，实际为 $([IO.File]::ReadAllText($cwdReport))"
            }
            return ((Get-Content -Raw -LiteralPath $path) -split ' ')
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Shell 未回写 $name"
}
function Test-DividerDrag([bool]$stacked, [int]$barHeight, [string]$name) {
    $start = Record-Shell "$name-before"
    $end = [XstTestWindow]::BeginDragMiddle($handle,$stacked,$barHeight)
    try {
        $during = Record-Shell "$name-during"
        if ($during[0] -ne $start[0] -or $during[1] -ne $start[1] -or $during[2] -ne $start[2]) {
            throw "$name 拖动中切换了 shell 或提前改变了 PTY 尺寸"
        }
    } finally {
        [XstTestWindow]::SendMessage($handle,0x202,[IntPtr]::Zero,$end) | Out-Null
    }
}
try {
    # The HWND already exists during WM_CREATE, before WinUI and opacity are ready.
    $handle=[IntPtr]::Zero
    $ready=$false
    for ($i=0;$i -lt 300;$i++) {
        $app.Refresh()
        if ($app.HasExited) { throw "终端启动失败，退出码 $($app.ExitCode)" }
        $handle=[XstTestWindow]::Find($app.Id)
        if ($handle -ne [IntPtr]::Zero -and [XstTestWindow]::IsWindowVisible($handle)) {
            $ready=$true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    if (!$ready) { throw '终端窗口未显示' }
    for ($i=0;$i -lt 80 -and !(Test-Path $layoutPath);$i++){Start-Sleep -Milliseconds 50}
    $imported=Read-TestLayout
    if ($imported.name -cne '旧布局' -or $imported.active -ne 1 -or !$imported.root.vertical -or
        $imported.root.ratio -ne 0.35 -or $imported.root.first.title -cne '编辑器' -or
        $imported.root.first.directory -cne 'C:\' -or $imported.root.second.underneath.Count -ne 1 -or
        $imported.root.second.profile.host -cne 'test.invalid' -or (Get-FileHash -LiteralPath $oldLayout).Hash -ne $originalLayout) {
        throw '旧布局导入丢失分屏、标题、目录或 SSH 层，或原文件被改动'
    }
    if ([XstTestWindow]::GetWindowLongW($handle,-20) -band 0x80000) { throw '背景透明度不应淡化整个终端窗口' }
    [XstTestWindow]::CheckMinimum($handle)
    [XstTestWindow]::CheckFrame($handle)
    Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes')
    function Test-AppPanel([int]$command,[string]$title,[string]$button,[int]$key) {
        [XstTestWindow]::PostMessage($handle,0x111,[IntPtr]$command,[IntPtr]::Zero) | Out-Null
        $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$button)
        $dismiss=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'XstDialogDismiss')
        for ($i=0;$i -lt 100;$i++) {
            $panel=[XstTestWindow]::OwnedPanel($handle,$title)
            if ($panel -ne [IntPtr]::Zero) {
                $ui=[Windows.Automation.AutomationElement]::FromHandle($panel)
                if ($ui -and $ui.FindFirst([Windows.Automation.TreeScope]::Descendants,$dismiss) -and
                    $ui.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)) { break }
            }
            Start-Sleep -Milliseconds 50
        }
        if ($i -eq 100 -or [XstTestWindow]::IsWindowEnabled($handle)) { throw "应用弹窗未正确打开 $title" }
        [XstTestWindow]::CheckFrame($handle)
        $close=$ui.FindFirst([Windows.Automation.TreeScope]::Descendants,
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'关闭窗口'))
        if (!$close -or $close.Current.BoundingRectangle.IsEmpty) { throw "未找到弹窗关闭按钮 $title" }
        $bounds=$close.Current.BoundingRectangle
        [XstTestWindow]::CheckPanel($panel,($bounds.Left+$bounds.Width/2),($bounds.Top+$bounds.Height/2),($command -in 305,308))
        [XstTestWindow]::KeyInEditor($panel,$key)
        for ($i=0;$i -lt 60;$i++) {
            if ([XstTestWindow]::OwnedPanel($handle,$title) -eq [IntPtr]::Zero -and [XstTestWindow]::IsWindowEnabled($handle)) { break }
            Start-Sleep -Milliseconds 50
        }
        if ($i -eq 60 -or $app.HasExited -or [XstTestWindow]::Find($app.Id) -ne $handle) {
            throw "关闭弹窗后未恢复原窗口 $title (key=$key)"
        }
    }
    # MenuAbout, MenuCheckUpdate and QuitApp. Never accept an installation or quit.
    Test-AppPanel 305 '关于 xst' 'GitHub' 27
    Test-AppPanel 308 '检查更新' '关闭' 27
    # A waiting child keeps the shell busy. Esc and Return must both leave it running.
    $null=Record-Shell 'before-close-confirm'
    $busyMarker=Join-Path $runDir 'waiting-child'
    Send-Command ('cmd.exe /d /c ''echo ready >"{0}" & pause''' -f $busyMarker.Replace("'","''"))
    for ($i=0;$i -lt 100 -and !(Test-Path -LiteralPath $busyMarker);$i++) { Start-Sleep -Milliseconds 50 }
    if (!(Test-Path -LiteralPath $busyMarker)) { throw '未启动关闭提醒测试任务' }
    foreach ($key in 27,13) { Test-AppPanel 135 '退出 xst？' '取消' $key }
    Send-Command ' '
    $null=Record-Shell 'after-close-confirm'
    function Wait-TrayIcon([bool]$expected) {
        for ($i=0;$i -lt 50;$i++) {
            $hostWindow=[XstTestWindow]::Find($app.Id,'xst-tray')
            $shown=$hostWindow.ToInt64() -ne 0 -and [XstTestWindow]::HasTrayIcon($hostWindow)
            if ($shown -eq $expected) { return }
            Start-Sleep -Milliseconds 100
        }
        throw "托盘显示状态未变为 $expected"
    }
    Wait-TrayIcon $true
    Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes')
    [XstTestWindow]::ShowWindow($handle,5) | Out-Null
    $terminalUi=[Windows.Automation.AutomationElement]::FromHandle($handle)
    foreach ($title in '文件','编辑','视图','窗口','帮助') {
        $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$title)
        if (!$terminalUi.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)) { throw "未找到菜单 $title" }
    }
    $first=Record-Shell 'first' $launchDir
    if ($first[3] -ne 'xterm-256color') { throw 'Shell 未收到 xterm-256color' }
    Send-Command 'Start-Sleep -Seconds 30'
    Start-Sleep -Milliseconds 200
    [XstTestWindow]::SendMessage($handle,0x102,[IntPtr]3,[IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 500
    if ((Record-Shell 'interrupted')[0] -ne $first[0]) { throw 'Ctrl+C 未返回当前 shell' }
    # A legacy config has no appIcon. Both existing terminal windows must update in place.
    Invoke-Action 0
    $otherWindow=[XstTestWindow]::Find($app.Id,'xst-terminal',$handle.ToInt64())
    if ($otherWindow -eq [IntPtr]::Zero) { throw '未找到第二个图标测试窗口' }
    function Read-WindowIcon([IntPtr]$window,[int]$kind) {
        $icon=[XstTestWindow]::SendMessage($window,0x7F,[IntPtr]$kind,[IntPtr]::Zero)
        if ($icon -eq [IntPtr]::Zero) { throw '窗口没有设置图标' }
        return $icon
    }
    $catIcons=@((Read-WindowIcon $handle 0),(Read-WindowIcon $handle 1))
    $otherCatIcons=@((Read-WindowIcon $otherWindow 0),(Read-WindowIcon $otherWindow 1))
    Invoke-Action 8
    $editor=[XstTestWindow]::Find($app.Id,'xst-editor')
    if ($editor -eq [IntPtr]::Zero) { throw '设置窗口未打开' }
    [XstTestWindow]::CheckFrame($editor)
    [XstTestWindow]::CheckLiveResize($editor)
    if ([XstTestWindow]::Title($handle) -ne 'xst' -or [XstTestWindow]::Title($editor) -ne 'xst 设置') {
        throw '终端或设置窗口缺少系统可读取的标题'
    }
    Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes')
    $settings=[Windows.Automation.AutomationElement]::FromHandle($editor)
    function Find-Setting($root,[string]$name,$type){
        $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
        $condition=[Windows.Automation.AndCondition]::new($condition,[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,$type))
        for($attempt=0;$attempt -lt 40;$attempt++){
            $item=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
            if($item){return $item}
            Start-Sleep -Milliseconds 100
        }
        throw "找不到设置控件 $name"
    }
    $radio=[Windows.Automation.ControlType]::RadioButton
    $selection=[Windows.Automation.SelectionItemPattern]::Pattern
    $cat=Find-Setting $settings '幻彩光标猫' $radio
    if (!$cat.GetCurrentPattern($selection).Current.IsSelected) { throw '旧配置未默认选中幻彩光标猫' }
    $classic=Find-Setting $settings '经典' $radio
    $classic.GetCurrentPattern($selection).Select()
    foreach ($kind in 0,1) {
        if ((Read-WindowIcon $handle $kind) -eq $catIcons[$kind] -or
            (Read-WindowIcon $otherWindow $kind) -eq $otherCatIcons[$kind]) { throw '切换经典图标未更新所有窗口' }
    }
    if ((Read-TestConfig).appIcon -cne 'classic') {
        throw '图标选择未即时写入设置'
    }
    $cat.GetCurrentPattern($selection).Select()
    foreach ($kind in 0,1) {
        if ((Read-WindowIcon $handle $kind) -ne $catIcons[$kind]) { throw '切回光标猫未恢复对应尺寸的图标' }
    }
    $classic.GetCurrentPattern($selection).Select()
    [XstTestWindow]::SendMessage($otherWindow,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null

    $searchId=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'SettingsSearch')
    $search=$settings.FindFirst([Windows.Automation.TreeScope]::Descendants,$searchId)
    if (!$search) { throw '未找到设置搜索框' }
    $editType=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Edit)
    $sizePicker=Find-Setting $settings '字号（pt）' ([Windows.Automation.ControlType]::ComboBox)
    if ($sizePicker.FindFirst([Windows.Automation.TreeScope]::Descendants,$editType)) {
        throw '字号选择器不应包含可编辑文本框'
    }
    $sizePopup=$sizePicker.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
    foreach ($pt in 15,14) {
        $sizePopup.Expand()
        $sizeOption=Find-Setting $settings ([string]$pt) ([Windows.Automation.ControlType]::ListItem)
        $sizeOption.GetCurrentPattern($selection).Select()
        if ($sizePopup.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Expanded) {
            $sizePopup.Collapse()
        }
        if ((Read-TestConfig).font.size -ne $pt) {
            throw "选择字号 $pt 后未即时保存"
        }
    }
    $searchInput=$search.FindFirst([Windows.Automation.TreeScope]::Descendants,$editType)
    if (!$searchInput) { $searchInput=$search }
    $searchInput.SetFocus()
    $value=$searchInput.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
    $value.SetValue('背景图片')
    $null=Find-Setting $settings '搜索结果' ([Windows.Automation.ControlType]::List)
    [XstTestWindow]::KeyInEditor($editor,0x0D)
    for ($i=0;$i -lt 40 -and $value.Current.Value;$i++) { Start-Sleep -Milliseconds 50 }
    $chooseImage=Find-Setting $settings '选择图片…' ([Windows.Automation.ControlType]::Button)
    $imageLabel=Find-Setting $settings '背景图片' ([Windows.Automation.ControlType]::Text)
    $removeImage=Find-Setting $settings '移除' ([Windows.Automation.ControlType]::Button)
    for ($i=0;$i -lt 40;$i++) {
        if ($chooseImage.Current.HasKeyboardFocus -and !$imageLabel.Current.BoundingRectangle.IsEmpty -and
            !$chooseImage.Current.BoundingRectangle.IsEmpty -and !$removeImage.Current.BoundingRectangle.IsEmpty) { break }
        Start-Sleep -Milliseconds 50
    }
    $centers=@($imageLabel,$chooseImage,$removeImage) | ForEach-Object {
        $rect=$_.Current.BoundingRectangle
        if ($rect.IsEmpty) { throw '背景图片控件未显示' }
        $rect.Top + $rect.Height / 2
    } | Measure-Object -Minimum -Maximum
    if ($centers.Maximum - $centers.Minimum -gt 1) { throw '背景图片标签和按钮的中心未对齐' }
    $searchInput.SetFocus()
    $value.SetValue('xst-no-such-setting')
    $null=Find-Setting $settings '未找到设置项' ([Windows.Automation.ControlType]::Text)
    [XstTestWindow]::KeyInEditor($editor,0x1B)
    for ($i=0;$i -lt 40 -and $value.Current.Value;$i++) { Start-Sleep -Milliseconds 50 }
    if ($value.Current.Value) { throw 'Esc 未清除设置搜索' }
    $value.SetValue('  终端   shell  ')
    $null=Find-Setting $settings '搜索结果' ([Windows.Automation.ControlType]::List)
    [XstTestWindow]::KeyInEditor($editor,0x0D)
    $shellBox=Find-Setting $settings '启动命令' ([Windows.Automation.ControlType]::ComboBox)
    # Wait for focus within the editable combo, including its inner text field.
    $hasFocus=[Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::HasKeyboardFocusProperty,$true)
    for ($i=0; $i -lt 40; $i++) {
        $focus=$shellBox.FindFirst([Windows.Automation.TreeScope]::Subtree,$hasFocus)
        if ($focus) { break }
        Start-Sleep -Milliseconds 50
    }
    if (!$focus) { throw '搜索未定位到启动命令控件' }
    $null=Find-Setting $settings $configPath ([Windows.Automation.ControlType]::Text)
    $null=Find-Setting $settings '打开配置文件' ([Windows.Automation.ControlType]::Button)
    $searchInput.SetFocus()
    $value.SetValue('config.json')
    $null=Find-Setting $settings '搜索结果' ([Windows.Automation.ControlType]::List)
    [XstTestWindow]::KeyInEditor($editor,0x0D)
    $folder=Find-Setting $settings '打开所在目录' ([Windows.Automation.ControlType]::Button)
    for ($i=0;$i -lt 40 -and !$folder.Current.HasKeyboardFocus;$i++) { Start-Sleep -Milliseconds 50 }
    if (!$folder.Current.HasKeyboardFocus) { throw '搜索 config.json 未定位到打开所在目录按钮' }
    $searchInput.SetFocus()
    $value.SetValue('主题')
    [XstTestWindow]::KeyInEditor($editor,0x0D)
    $theme=Find-Setting $settings '主题' ([Windows.Automation.ControlType]::ComboBox)
    $theme.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    $option=Find-Setting $settings '深色' ([Windows.Automation.ControlType]::ListItem)
    $option.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $opacity=Find-Setting $settings '背景不透明度' ([Windows.Automation.ControlType]::Slider)
    # The caption and switch share a name. Wait for the switch's actual UIA pattern after navigation.
    $trayCondition=[Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::AutomationIdProperty,'SettingsTrayIcon')
    $togglePattern=$null
    for ($attempt=0; $attempt -lt 40; $attempt++) {
        $trayToggle=$settings.FindFirst([Windows.Automation.TreeScope]::Descendants,$trayCondition)
        if ($trayToggle -and $trayToggle.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$togglePattern)) {
            break
        }
        Start-Sleep -Milliseconds 100
    }
    if (!$trayToggle) { throw '未找到托盘图标开关 SettingsTrayIcon' }
    if (!$togglePattern) { throw "托盘图标开关未提供 TogglePattern，控件类型 $($trayToggle.Current.ClassName)" }
    $togglePattern.Toggle()
    Wait-TrayIcon $false
    $behavior=Find-Setting $settings '关闭终端窗口时' ([Windows.Automation.ControlType]::ComboBox)
    $behavior.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    (Find-Setting $settings '最小化到托盘' ([Windows.Automation.ControlType]::ListItem)).GetCurrentPattern($selection).Select()
    Wait-TrayIcon $true
    if ($trayToggle.Current.IsEnabled -or $togglePattern.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
        throw '最小化到托盘时未强制开启托盘图标'
    }
    $behavior.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    (Find-Setting $settings '直接关闭' ([Windows.Automation.ControlType]::ListItem)).GetCurrentPattern($selection).Select()
    if (!$trayToggle.Current.IsEnabled) { throw '切回直接关闭后未解锁托盘开关' }
    $range=$opacity.GetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern)
    if ($range.Current.Value -ne 50) { throw '默认背景不透明度应为 50%' }
    $percentBox=Find-Setting $settings '背景不透明度百分比' ([Windows.Automation.ControlType]::Edit)
    $percentValue=$percentBox.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
    $percentBox.SetFocus()
    $percentValue.SetValue('73')
    [XstTestWindow]::KeyInEditor($editor,13)
    for ($i=0;$i -lt 40 -and $range.Current.Value -ne 73;$i++) { Start-Sleep -Milliseconds 50 }
    if ($range.Current.Value -ne 73 -or (Read-TestConfig).opacity -ne 0.73) {
        throw '回车未将百分比同步至滑块并保存'
    }
    $percentBox.SetFocus()
    $percentValue.SetValue('4')
    [XstTestWindow]::KeyInEditor($editor,27)
    for ($i=0;$i -lt 40 -and $percentValue.Current.Value -ne '73';$i++) { Start-Sleep -Milliseconds 50 }
    if ($range.Current.Value -ne 73 -or $percentValue.Current.Value -ne '73') { throw 'Esc 未取消百分比编辑' }
    [int]$initialBackdrop=0
    $supported=[XstTestWindow]::DwmGetWindowAttribute($handle,38,[ref]$initialBackdrop,4) -eq 0
    foreach ($percent in 100,0,25,65,90,100,50) {
        $range.SetValue($percent)
        if ($range.Current.Value -ne $percent -or $percentValue.Current.Value -ne "$percent" -or
            ([XstTestWindow]::GetWindowLongW($handle,-20) -band 0x80000)) {
            throw "背景不透明度预览异常 $percent%"
        }
        if ($supported) {
            [int]$actual=0
            if ([XstTestWindow]::DwmGetWindowAttribute($handle,38,[ref]$actual,4) -ne 0 -or $actual -notin 0,1) {
                throw "背景不透明度 $percent% 时不应在玻璃后叠加第二层系统材质，实际值 $actual"
            }
        }
    }
    [XstTestWindow]::SendMessage($editor,0x112,[IntPtr]0xF030,[IntPtr]::Zero) | Out-Null
    $transform=$settings.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern)
    if ($transform.Current.WindowVisualState -ne [Windows.Automation.WindowVisualState]::Maximized) { throw '设置无法最大化' }
    $transform.SetWindowVisualState([Windows.Automation.WindowVisualState]::Normal)
    [XstTestWindow]::CheckFrame($editor)
    $shortcutNav=Find-Setting $settings '快捷键' ([Windows.Automation.ControlType]::Text)
    while ($shortcutNav.Current.ControlType -ne [Windows.Automation.ControlType]::ListItem) {
        $shortcutNav=[Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($shortcutNav)
    }
    $shortcutNav.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $reset=Find-Setting $settings '恢复默认快捷键' ([Windows.Automation.ControlType]::Button)
    $reset.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    for ($i=0;$i -lt 50;$i++) {
        if ((Read-TestConfig).windows.shortcuts.tab -ceq 'Ctrl+T') { break }
        Start-Sleep -Milliseconds 50
    }
    if ($i -eq 50) { throw '快捷键默认值未恢复' }
    [XstTestWindow]::SendMessage($editor,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 300
    $savedConfig=Read-TestConfig
    if ($savedConfig.appearance -cne 'dark') { throw '设置未保存' }
    if (($savedConfig.light.ansi -join ',') -cne ($lightAnsi -join ',')) { throw '保存外观时覆盖了未编辑的浅色配色' }
    Invoke-Action 13
    $reopenedEditor=[XstTestWindow]::Find($app.Id,'xst-editor')
    if (!$reopenedEditor.ToInt64()) { throw '关闭后无法再次打开设置' }
    $remotePage=[Windows.Automation.AutomationElement]::FromHandle($reopenedEditor)
    $add=Find-Setting $remotePage '添加主机' ([Windows.Automation.ControlType]::Button)
    $add.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    for ($i=0;$i -lt 80;$i++) {
        $hostEditor=[XstTestWindow]::OwnedPanel($reopenedEditor,'添加远程主机')
        if ($hostEditor -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 50
    }
    if ($hostEditor -eq [IntPtr]::Zero) { throw '未打开独立的远程主机表单' }
    $form=[Windows.Automation.AutomationElement]::FromHandle($hostEditor)
    $cancel=Find-Setting $form '取消' ([Windows.Automation.ControlType]::Button)
    [XstTestWindow]::CheckHostEditor($reopenedEditor,$hostEditor)
    $cancel.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    for ($i=0;$i -lt 80 -and [XstTestWindow]::IsWindowVisible($hostEditor);$i++){Start-Sleep -Milliseconds 50}
    if ([XstTestWindow]::IsWindowVisible($hostEditor) -or (Test-Path $hostsPath)) {
        throw '取消添加主机后弹窗未关闭或意外写入了配置'
    }
    [XstTestWindow]::SendMessage($reopenedEditor,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
    function Use-PaneMenu([double]$x,[double]$y,[string]$name,[string]$parent='') {
        [XstTestWindow]::OpenContext($handle,$x,$y)
        foreach ($caption in @($parent,$name)) {
            if (!$caption) { continue }
            $ae=[Windows.Automation.AutomationElement]
            $pidCondition=[Windows.Automation.PropertyCondition]::new($ae::ProcessIdProperty,$app.Id)
            $condition=[Windows.Automation.AndCondition]::new(
                [Windows.Automation.PropertyCondition]::new($ae::NameProperty,$caption),
                [Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty,[Windows.Automation.ControlType]::MenuItem))
            $item=$null
            for ($i=0;$i -lt 60 -and !$item;$i++) {
                foreach($window in $ae::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$pidCondition)) {
                    $item=$window.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
                    if($item) {
                        if($item.Current.IsOffscreen){
                            $scrollItem=$null
                            if($item.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern,[ref]$scrollItem)){
                                $scrollItem.ScrollIntoView()
                            }
                        }
                        if(!$item.Current.IsOffscreen){break}
                    }
                    $item=$null
                }
                if(!$item){Start-Sleep -Milliseconds 50}
            }
            if(!$item){throw "未找到 WinUI 右键菜单项 $caption"}
            if($parent -and $caption -eq $parent){
                $item.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
            } else {
                $item.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
            }
        }
        Start-Sleep -Milliseconds 250
    }
    Use-PaneMenu .5 .6 '向右分屏'
    $menuRight=Record-Shell 'menu-right'
    Use-PaneMenu .2 .6 '向左分屏'
    $menuLeft=Record-Shell 'menu-left'
    Use-PaneMenu .8 .6 '向上分屏'
    $menuUp=Record-Shell 'menu-up'
    Use-PaneMenu .38 .65 '向下分屏'
    $menuDown=Record-Shell 'menu-down'
    if (@($first[0],$menuRight[0],$menuLeft[0],$menuUp[0],$menuDown[0] | Sort-Object -Unique).Count -ne 5) {
        throw '鼠标命中面板的四向分屏未创建独立会话'
    }
    Use-PaneMenu .1 .65 '关闭当前终端'
    Use-PaneMenu .8 .3 '关闭当前终端'
    Use-PaneMenu .2 .8 '关闭当前终端'
    Use-PaneMenu .8 .65 '关闭当前终端'
    if ((Record-Shell 'restored-menu-root')[0] -ne $first[0]) { throw '关闭命中面板后未保留原 shell' }

    if (Test-Path (Join-Path $env:SystemRoot 'System32/OpenSSH/ssh.exe')) {
        # Keep the test local. Delay the SSH handshake while a real job continues in the original PTY.
        $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
        $listener.Start()
        try {
            $fixture=@{id=[guid]::NewGuid().ToString();name='回环测试';host='127.0.0.1';port=$listener.LocalEndpoint.Port}
            [IO.File]::WriteAllText($hostsPath, (@{version=1;hosts=@($fixture)} | ConvertTo-Json -Depth 5))
            Send-Command ('Start-Sleep -Seconds 2; [IO.File]::WriteAllText(''{0}'',"$PID")' -f (Join-Path $runDir 'covered-job').Replace("'","''"))
            Use-PaneMenu .5 .6 '回环测试' '连接远程主机'
            for ($i=0;$i -lt 80 -and !$listener.Pending();$i++) { Start-Sleep -Milliseconds 100 }
            if (!$listener.Pending()) { throw '右键连接没有启动指定 SSH 目标' }
            $peer=$listener.AcceptTcpClient()
            try {
                Invoke-Action 14
                $panel=[XstTestWindow]::Find($app.Id,'xst.remote.files')
                if ($panel -eq [IntPtr]::Zero) { throw '远程文件面板未打开' }
                for ($i=0;$i -lt 80 -and !$listener.Pending();$i++) { Start-Sleep -Milliseconds 100 }
                if (!$listener.Pending()) { throw 'SFTP 后台未开始连接' }
                $sftpPeer=$listener.AcceptTcpClient()
                try {
                    [XstTestWindow]::SendMessage($panel,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
                    $stream=$sftpPeer.GetStream()
                    $stream.ReadTimeout=3500
                    $buffer=New-Object byte[] 4096
                    try {
                        do { $count=$stream.Read($buffer,0,$buffer.Length) } while ($count -gt 0)
                    } catch [IO.IOException] {
                        $reason=$_.Exception.GetBaseException()
                        if ($reason -isnot [Net.Sockets.SocketException] -or
                            $reason.SocketErrorCode -ne [Net.Sockets.SocketError]::ConnectionReset) { throw }
                    }
                } finally { $sftpPeer.Dispose() }
                for ($i=0;$i -lt 80 -and !(Test-Path (Join-Path $runDir 'covered-job'));$i++) { Start-Sleep -Milliseconds 100 }
                if ([IO.File]::ReadAllText((Join-Path $runDir 'covered-job')) -ne $first[0]) { throw '进入 SSH 后原任务未继续执行' }
                Invoke-Action 11
                $leaf=(Read-TestLayout).root
                if ($leaf.underneath.Count -ne 1 -or $leaf.remoteHost -ne $fixture.id -or !$leaf.underneath[0].shell) {
                    throw 'SSH 未按主机 ID 保留在原面板上层'
                }
            } finally { $peer.Dispose() }
        } finally { $listener.Stop() }
        for ($i=0;$i -lt 80;$i++) {
            [XstTestWindow]::SendMessage($handle,0x111,[IntPtr]111,[IntPtr]::Zero) | Out-Null
            if (!(Read-TestLayout).root.underneath) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($i -eq 80) { throw 'SSH 结束后原面板没有恢复' }
        if ((Record-Shell 'after-menu-ssh')[0] -ne $first[0]) { throw 'SSH 退出后未恢复原 shell 和输入焦点' }
    }
    Invoke-Action 2
    $right=Record-Shell 'right'
    Invoke-Action 27
    if ((Record-Shell 'previous-pane')[0] -ne $first[0]) { throw '上一个分屏未恢复原 shell 焦点' }
    Invoke-Action 28
    if ((Record-Shell 'next-pane')[0] -ne $right[0]) { throw '下一个分屏未恢复右侧 shell 焦点' }
    function Set-TestPaneTitle([string]$value,[int]$key) {
        [XstTestWindow]::EditRightPaneTitle($handle)
        $edit=Find-Setting $terminalUi '分屏标题' ([Windows.Automation.ControlType]::Edit)
        $edit.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($value)
        [XstTestWindow]::KeyInEditor($handle,$key)
        Start-Sleep -Milliseconds 150
    }
    Set-TestPaneTitle '编译 · Build' 0x0D
    Set-TestPaneTitle '不应保存' 0x1B
    function Assert-PaneOrder([string]$split,[int]$active) {
        Invoke-Action 11
        $layout=Read-TestLayout
        if($layout.root.vertical -isnot [bool] -or $layout.root.vertical -ne ($split -eq 'right') -or
           $layout.active -ne $active -or !$layout.root.first -or !$layout.root.second){
            throw "拖动后的方向或活动分屏错误 $split $active"
        }
    }
    [XstTestWindow]::DragPane($handle,.75,0,.25,.5,$true)
    Assert-PaneOrder 'right' 1
    [XstTestWindow]::DragPane($handle,.75,0,.25,.5)
    Assert-PaneOrder 'right' 0
    if ((Read-TestLayout).root.first.title -cne '编译 · Build') {
        throw '双击编辑、取消或交换分屏时未保留标题'
    }
    if ((Record-Shell 'swapped-pane')[0] -ne $right[0]) { throw '换位后未保留原 shell' }
    [XstTestWindow]::DragPane($handle,.25,0,.75,.1)
    Assert-PaneOrder 'down' 0
    [XstTestWindow]::DragPane($handle,.5,0,.92,.75)
    Assert-PaneOrder 'right' 1
    Test-DividerDrag $false 36 'horizontal-drag'
    $resized=Record-Shell 'resized'
    if ($resized[0] -ne $right[0] -or [int]$resized[1] -le [int]$right[1]) { throw '拖动分隔条后 PTY 尺寸错误' }
    $savedDirectory = Join-Path $runDir '分屏 工作目录'
    New-Item -ItemType Directory -Path $savedDirectory | Out-Null
    Send-Command ("Set-Location -LiteralPath '" + $savedDirectory.Replace("'","''") + "'")
    $null = Record-Shell 'parent-changed-dir'
    # The shell can write its probe before ConPTY delivers the next prompt's directory.
    for ($i=0;$i -lt 20;$i++) {
        Invoke-Action 11
        if ((Read-TestLayout).root.second.directory -eq $savedDirectory) { break }
    }
    if ($i -eq 20) { throw '终端未收到当前目录更新' }
    Invoke-Action 3
    $bottom=Record-Shell 'bottom'
    [XstTestWindow]::DragPane($handle,.67,.5,.16,.5)
    Assert-PaneOrder 'right' 0
    [XstTestWindow]::DragPane($handle,.16,0,.67,.75)
    Assert-PaneOrder 'right' 2
    if ((Record-Shell 'nested-swap')[0] -ne $bottom[0]) { throw '嵌套换位后输入未回到原 shell' }
    Send-Command "[IO.File]::WriteAllText((Join-Path (Get-Location) 'before-save'), 'ok')"
    $null = Record-Shell 'changed-dir'
    if (!(Test-Path -LiteralPath (Join-Path $savedDirectory 'before-save'))) { throw '保存前 shell 未进入测试目录' }
    Invoke-Action 11
    if (!(Test-Path $layoutPath)) { throw '布局未保存' }
    Invoke-Action 12
    $reopened = Record-Shell 'layout-restored'
    if ($reopened[0] -eq $bottom[0] -or $reopened[1] -ne $bottom[1] -or
        [Math]::Abs([int]$reopened[2] - [int]$bottom[2]) -gt 1) { throw '未恢复独立的嵌套分屏' }
    Test-DividerDrag $true 78 'vertical-drag'
    $resizedBottom=Record-Shell 'bottom-after-drag'
    if ($resizedBottom[0] -ne $reopened[0] -or [int]$resizedBottom[2] -le [int]$reopened[2]) { throw '嵌套分屏拖动后 PTY 高度未增加' }
    $report = Join-Path $runDir 'restored-dir'
    Send-Command ("[IO.File]::WriteAllText('" + $report.Replace("'","''") + "',(Get-Location).Path)")
    for ($attempt=0; $attempt -lt 50 -and !(Test-Path $report); $attempt++) { Start-Sleep -Milliseconds 100 }
    $actualDirectory = [IO.File]::ReadAllText($report)
    if (!(Test-Path -LiteralPath (Join-Path $actualDirectory 'before-save'))) {
        $snapshot = [IO.File]::ReadAllText($layoutPath)
        throw "活动分屏目录未恢复。期望 $savedDirectory，实际 $actualDirectory，布局 $snapshot"
    }
    Invoke-Action 10
    $terminalUi=[Windows.Automation.AutomationElement]::FromHandle($handle)
    $findBox=Find-Setting $terminalUi '搜索输出' ([Windows.Automation.ControlType]::Edit)
    Send-Command "Write-Output (('find-' + 'probe') * 2)"
    $findBox.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue('find-probe')
    $counterElement=$terminalUi.FindFirst([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,'TerminalMatchCount'))
    for ($i=0;$i -lt 80;$i++) {
        $before=$counterElement.Current.Name
        if ($before -match '^([1-9][0-9]*)/([1-9][0-9]*)$' -and [int]$Matches[2] -ge 2) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($before -notmatch '^([1-9][0-9]*)/([1-9][0-9]*)$' -or [int]$Matches[2] -lt 2) {
        throw "匹配计数错误 $before"
    }
    $prev=Find-Setting $terminalUi '上一项' ([Windows.Automation.ControlType]::Button)
    $prev.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    for($i=0;$i -lt 40 -and $counterElement.Current.Name -eq $before;$i++){Start-Sleep -Milliseconds 50}
    if ($counterElement.Current.Name -eq $before) { throw '切换匹配后序号未更新' }
    $index,$count = $counterElement.Current.Name -split '/'
    $expected = "$index/$([int]$count + 1)"
    Send-Command "Write-Output ('find-' + 'probe')"
    for ($i=0; $i -lt 80 -and $counterElement.Current.Name -ne $expected; $i++) { Start-Sleep -Milliseconds 50 }
    if ($counterElement.Current.Name -ne $expected) {
        throw "新增输出后应保留当前命中并更新总数，应为 $expected，实际为 $($counterElement.Current.Name)"
    }
    (Find-Setting $terminalUi '关闭搜索' ([Windows.Automation.ControlType]::Button)).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Invoke-Action 4
    Invoke-Action 4
    Invoke-Action 4
    if ((Record-Shell 'original-layout')[0] -ne $bottom[0]) { throw '恢复操作影响了原标签' }
    Invoke-Action 1
    Send-Command "[IO.File]::WriteAllText((Join-Path (Get-Location) 'tab-cwd'), 'ok')"
    $third=Record-Shell 'third'
    if (!(Test-Path -LiteralPath (Join-Path $savedDirectory 'tab-cwd'))) { throw '新标签未继承当前分屏目录' }
    Invoke-Action 5
    Invoke-Action 1
    $tab=Record-Shell 'tab'
    [XstTestWindow]::CheckFrame($handle)
    Invoke-Action 26 # Ctrl+9 selects the last tab
    if ((Record-Shell 'right-neighbor')[0] -ne $third[0]) { throw '新建标签未插入当前标签右侧' }
    Invoke-Action 5
    if ((Record-Shell 'switched')[0] -ne $bottom[0]) { throw '标签切换后的输入目标错误' }
    Invoke-Action 5
    Invoke-Action 5
    Send-Command 'exit'
    Start-Sleep -Milliseconds 600
    Invoke-Action 0
    $firstWindow=$handle
    $handle=[XstTestWindow]::Find($app.Id,'xst-terminal',$firstWindow.ToInt64())
    if ($handle -eq [IntPtr]::Zero) { throw '未创建第二个窗口' }
    $windowIcons=@((Read-WindowIcon $handle 0),(Read-WindowIcon $handle 1))
    # Older and newly created windows share the resource handles at the same DPI.
    foreach ($kind in 0,1) {
        if ($windowIcons[$kind] -eq $otherCatIcons[$kind]) { throw '新窗口使用了默认猫图标' }
    }
    $windowShell=Record-Shell 'window' ([Environment]::GetFolderPath('UserProfile'))
    Send-Command 'exit'
    Start-Sleep -Milliseconds 600
    $handle=$firstWindow
    if (@($first[0],$right[0],$bottom[0],$tab[0] | Sort-Object -Unique).Count -ne 4) { throw '会话未隔离' }
    if ([int]$bottom[1] -ge [int]$first[1] -or [int]$bottom[2] -ge [int]$first[2]) { throw '分屏尺寸未到达 ConPTY' }
    Send-Command 'exit'
    Start-Sleep -Seconds 1
    if ((Record-Shell 'restored')[0] -ne $bottom[0]) { throw '标签关闭后焦点错误' }
    Invoke-Action 4
    if ((Record-Shell 'restored-split')[0] -ne $right[0]) { throw '分屏关闭后焦点错误' }
    [XstTestWindow]::PostMessage($handle,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
    if (!$app.WaitForExit(10000)) { throw '窗口未退出' }
    foreach ($childProcessId in $first[0],$right[0],$bottom[0],$tab[0],$third[0],$windowShell[0]) {
        if (Get-Process -Id $childProcessId -ErrorAction SilentlyContinue) { throw "Shell 未回收 $childProcessId" }
    }
    $restartConfig=Read-TestConfig
    if ($restartConfig.windows.closeBehavior -cne 'close') { throw '关闭行为未持久化' }
    $restartConfig.windows.closeBehavior='tray'
    Write-TestConfig $restartConfig
    $env:XST_CONFIG_DIR = $runDir
    try {
        $app=Start-Process -FilePath "$OutputDirectory/xst.exe" -ArgumentList '.' -WorkingDirectory $launchDir -PassThru
    } finally {
        $env:XST_CONFIG_DIR = $previousConfig
    }
    for ($i=0;$i -lt 100;$i++) {
        $handle=[XstTestWindow]::Find($app.Id)
        if ($handle -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($handle -eq [IntPtr]::Zero) { throw '图标持久化验证未找到重启窗口' }
    Invoke-Action 8
    $editor=[XstTestWindow]::Find($app.Id,'xst-editor')
    $settings=[Windows.Automation.AutomationElement]::FromHandle($editor)
    $classic=Find-Setting $settings '经典' $radio
    if (!$classic.GetCurrentPattern($selection).Current.IsSelected) { throw '重启后未保留经典图标选择' }
    [XstTestWindow]::SendMessage($editor,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
    $beforeTray=Record-Shell 'tray-before' $launchDir
    Invoke-Action 0
    $extra=[XstTestWindow]::Find($app.Id,'xst-terminal',$handle.ToInt64())
    if (!$extra.ToInt64()) {throw '未创建同进程的第二个窗口'}
    [XstTestWindow]::SendMessage($extra,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
    if ([XstTestWindow]::Find($app.Id,'xst-terminal',$handle.ToInt64()).ToInt64()) {throw '关闭的窗口仍留在进程中'}
    $env:XST_CONFIG_DIR=$runDir
    try { $peer=Start-Process "$OutputDirectory/xst.exe" -WorkingDirectory $runDir -PassThru -WindowStyle Hidden }
    finally { $env:XST_CONFIG_DIR=$previousConfig }
    try {
        for($i=0;$i -lt 100;$i++) {
            $peerWindow=[XstTestWindow]::Find($peer.Id)
            if($peerWindow.ToInt64()){break}
            Start-Sleep -Milliseconds 100
        }
        if(!$peerWindow.ToInt64()){throw '未找到另一次独立启动的终端'}
        [XstTestWindow]::SendMessage($peerWindow,0x10,[IntPtr]::Zero,[IntPtr]::Zero)|Out-Null
        if (!$peer.WaitForExit(10000)) {throw '其他终端仍在时，独立启动的窗口未退出'}
        if (![XstTestWindow]::IsWindowVisible($handle)) {throw '关闭其他窗口时影响了剩余窗口'}
        for ($cycle=0;$cycle -lt 2;$cycle++) {
            [XstTestWindow]::SendMessage($handle,0x10,[IntPtr]::Zero,[IntPtr]::Zero) | Out-Null
            $tray=[XstTestWindow]::Find($app.Id,'xst-tray')
            if (!$tray.ToInt64() -or ![XstTestWindow]::HasTrayIcon($tray) -or [XstTestWindow]::IsWindowVisible($handle)) {
                throw '最后一个窗口未进入托盘'
            }
            [XstTestWindow]::SendMessage($tray,0x8009,[IntPtr]::Zero,[IntPtr]0x400) | Out-Null
            Wait-TrayIcon $true
            if (![XstTestWindow]::IsWindowVisible($handle) -or
                [XstTestWindow]::Find($app.Id,'xst-terminal',$handle.ToInt64()).ToInt64() -or
                (Record-Shell "tray-after-$cycle")[0] -ne $beforeTray[0]) {
                throw '托盘未单独恢复最后一个窗口及原会话'
            }
        }
        [XstTestWindow]::PostMessage($tray,0x800b,[IntPtr]::Zero,[IntPtr]::Zero)|Out-Null
        if(!$app.WaitForExit(10000)){throw '从托盘退出后进程仍在运行'}
    } finally { if(!$peer.HasExited){$peer.Kill();$peer.WaitForExit()} }
    'Windows 图标与搜索设置、ConPTY、标签、分屏尺寸、关闭与进程回收测试通过'
} finally {
    $env:XST_TEST_TRAY_SCOPE=$previousTrayScope
    if (!$app.HasExited) { $app.Kill(); $app.WaitForExit(); Start-Sleep -Milliseconds 250 }
    $target=[IO.Path]::GetFullPath($runDir)
    if ([IO.Path]::GetDirectoryName($target) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($target) -match '^xst-test-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Continue
    }
}
