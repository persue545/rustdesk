using System;
using System.Drawing;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

internal sealed partial class WindowGather {
    // Restore pre-test workspaces without activating other applications.
    internal void RestoreTestWindows() {
        foreach (var item in windows) {
            uint pid;
            if (GetWindowThreadProcessId(item.Handle, out pid) != item.Thread || pid != item.Process) continue;
            var p = item.Before;
            p.Flags |= 4;
            SetWindowPlacement(item.Handle, ref p);
        }
    }
}

class DisplaySessionTest {
    static void Pump() {
        for (int i=0; i<15; i++) { Application.DoEvents(); Thread.Sleep(40); }
    }
    static string[] Layout() {
        return Screen.AllScreens.Select(s => s.DeviceName + s.Bounds + s.Primary).OrderBy(s => s).ToArray();
    }
    static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    [STAThread] static int Main() {
        try { return Run(); } catch(Exception e) { Console.Error.WriteLine(e.GetType().Name+" "+e.Message); return 1; }
    }
    static int Run() {
        WallpaperPrivacy.SetProcessDpiAwarenessContext(new IntPtr(-4));
        var before = Layout();
        var secondary = Screen.AllScreens.First(s => !s.Primary);
        var originalWindows = WindowGather.Capture();
        var area = secondary.WorkingArea;
        using(var normal = new Form())
        using(var max = new Form())
        using(var minimized = new Form())
        using(var wall = new WallpaperPrivacy()) {
            try {
                foreach(var form in new[]{ normal, max, minimized }) {
                    form.StartPosition = FormStartPosition.Manual;
                    form.Bounds = new Rectangle(area.Left+70,area.Top+90,500,300);
                    form.Text = "Remote display test"; form.Show();
                }
                max.WindowState = FormWindowState.Maximized;
                minimized.WindowState = FormWindowState.Minimized;
                Pump();
                Check(!Screen.FromHandle(normal.Handle).Primary && !Screen.FromHandle(max.Handle).Primary,"fixture placement");
                Console.WriteLine("normal="+normal.Handle+" max="+max.Handle+" min="+minimized.Handle+" before="+normal.Bounds+" primary="+Screen.PrimaryScreen.Bounds+" secondary="+secondary.Bounds);
                DisplayLease.Enter(); Pump();
                Console.WriteLine("screens="+Screen.AllScreens.Length+" normal="+normal.Bounds+" max="+max.WindowState+" min="+minimized.WindowState);
                Check(Screen.AllScreens.Length==1,"expected one active display");
                var active = Screen.PrimaryScreen.WorkingArea;
                Console.WriteLine("active="+active+" normalState="+normal.WindowState);
                Check(active.Contains(normal.Bounds) && normal.WindowState==FormWindowState.Normal,"normal window");
                Check(max.WindowState==FormWindowState.Maximized && active.IntersectsWith(max.Bounds),"maximized window");
                Check(minimized.WindowState==FormWindowState.Minimized,"minimized state");
                minimized.WindowState=FormWindowState.Normal; Pump(); DisplayLease.RecoverWindows(); Pump();
                Console.WriteLine("reopened="+minimized.Bounds);
                Check(active.Contains(minimized.Bounds),"minimized restore bounds");
                foreach(var style in new[]{"black","train","tide","lantern","cloud","night","jade","amber","cogito","black"})
                    Check(wall.Apply(style)==1,"style "+style);
                Console.WriteLine("single active monitor; normal/maximized/minimized windows accessible; black and all eight images applied");
            } finally {
                try { DisplayLease.Restore(); Pump(); }
                finally { originalWindows.RestoreTestWindows(); }
            }
            Check(before.SequenceEqual(Layout()),"original layout");
            Console.WriteLine("original layout restored including primary and bounds");
        }
        return 0;
    }
}
