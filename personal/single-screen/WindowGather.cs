using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

// WINDOWPLACEMENT uses workspace coordinates for top-level application windows.
// Capture before disconnecting a monitor: Windows may minimize its applications.
internal sealed partial class WindowGather {
    [StructLayout(LayoutKind.Sequential)]
    struct Point32 { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    struct Placement {
        public int Length, Flags, Show;
        public Point32 Min, Max;
        public Rect Normal;
    }
    struct Entry {
        public IntPtr Handle;
        public uint Process, Thread;
        public Rectangle WorkArea;
        public Placement Before;
    }
    delegate bool EnumCallback(IntPtr handle, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumCallback callback, IntPtr data);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr handle);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr handle, out uint process);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr handle, int index);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr handle, StringBuilder name, int length);
    [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr handle, ref Placement placement);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr handle);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr handle, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] static extern bool SetWindowPlacement(IntPtr handle, ref Placement placement);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr handle, int attr, out int value, int size);
    readonly List<Entry> windows = new List<Entry>();
    public static WindowGather Capture() {
        var result = new WindowGather();
        EnumWindows(delegate(IntPtr handle, IntPtr unused) {
            if (!IsWindowVisible(handle)) return true;
            var screen = Screen.FromHandle(handle);
            if (screen.Primary) return true;
            int ex = GetWindowLong(handle, -20);
            if ((ex & (0x80 | 0x08000000)) != 0) return true; // tool / no-activate surfaces
            int cloaked;
            if (DwmGetWindowAttribute(handle, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
            var name = new StringBuilder(256);
            GetClassName(handle, name, name.Capacity);
            switch (name.ToString()) {
                case "Progman": case "WorkerW": case "Shell_TrayWnd": case "Shell_SecondaryTrayWnd": return true;
            }
            var place = new Placement { Length = Marshal.SizeOf(typeof(Placement)) };
            if (!GetWindowPlacement(handle, ref place)) return true;
            uint pid;
            uint tid = GetWindowThreadProcessId(handle, out pid);
            // Convert the old monitor work area to WINDOWPLACEMENT's coordinate space.
            var area = new Rectangle(screen.Bounds.Location, screen.WorkingArea.Size);
            result.windows.Add(new Entry { Handle = handle, Process = pid, Thread = tid, WorkArea = area, Before = place });
            return true;
        }, IntPtr.Zero);
        return result;
    }
    // Some apps restore their own saved (secondary-monitor) rectangle when
    // first opened from the taskbar. Only inspect windows from this lease.
    public void RecoverOffscreen() {
        var target = Screen.PrimaryScreen.WorkingArea;
        foreach (var item in windows) {
            uint pid;
            Rect rect;
            if (GetWindowThreadProcessId(item.Handle, out pid) != item.Thread || pid != item.Process
                || !IsWindowVisible(item.Handle) || IsIconic(item.Handle) || !GetWindowRect(item.Handle, out rect)) continue;
            if (target.IntersectsWith(Rectangle.FromLTRB(rect.Left, rect.Top, rect.Right, rect.Bottom))) continue;
            int width = Math.Min(target.Width, rect.Right - rect.Left);
            int height = Math.Min(target.Height, rect.Bottom - rect.Top);
            if (width > 0 && height > 0)
                SetWindowPos(item.Handle, IntPtr.Zero, target.Left, target.Top, width, height, 0x4014);
        }
    }
    public int MoveToPrimary() {
        var screen = Screen.PrimaryScreen;
        var target = new Rectangle(screen.Bounds.Location, screen.WorkingArea.Size);
        int moved = 0;
        foreach (var item in windows) {
            uint pid;
            if (GetWindowThreadProcessId(item.Handle, out pid) != item.Thread || pid != item.Process) continue;
            var p = item.Before;
            int width = Math.Min(target.Width, p.Normal.Right - p.Normal.Left);
            int height = Math.Min(target.Height, p.Normal.Bottom - p.Normal.Top);
            if (width <= 0 || height <= 0) continue;
            int x = target.Left + Math.Max(0, Math.Min(target.Width - width, p.Normal.Left - item.WorkArea.Left));
            int y = target.Top + Math.Max(0, Math.Min(target.Height - height, p.Normal.Top - item.WorkArea.Top));
            p.Normal = new Rect { Left = x, Top = y, Right = x + width, Bottom = y + height };
            p.Max = new Point32 { X = -1, Y = -1 };
            p.Min = new Point32 { X = -1, Y = -1 };
            p.Flags = (p.Flags & 2) | 4; // preserve restore-to-maximized; do not wait on a hung UI thread
            if (!SetWindowPlacement(item.Handle, ref p)) continue;
            if (p.Show == 1) {
                // Restoring a DPI-changing window can reapply its previous
                // screen coordinates. Position the visible window explicitly.
                SetWindowPos(item.Handle, IntPtr.Zero,
                    x + screen.WorkingArea.Left - screen.Bounds.Left,
                    y + screen.WorkingArea.Top - screen.Bounds.Top,
                    width, height, 0x4000 | 0x10 | 0x4);
            }
            moved++;
        }
        return moved;
    }
}
