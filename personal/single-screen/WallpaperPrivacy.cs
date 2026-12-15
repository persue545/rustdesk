using System;
using System.Linq;
using System.IO;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

sealed class WallpaperPrivacy : IDisposable {
    [DllImport("user32.dll")] internal static extern bool SetProcessDpiAwarenessContext(IntPtr mode);
    [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr hwnd,uint mode);
    [DllImport("user32.dll")] static extern bool GetWindowDisplayAffinity(IntPtr hwnd,out uint mode);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out Box rect);
    [StructLayout(LayoutKind.Sequential)] struct Box {public int left,top,right,bottom; public Rectangle Bounds {get{return Rectangle.FromLTRB(left,top,right,bottom);}}}
    delegate bool MonitorCallback(IntPtr monitor,IntPtr dc,ref Box box,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc,IntPtr clip,MonitorCallback cb,IntPtr data);
    static readonly Dictionary<string,string> Files=new Dictionary<string,string> {
        {"train","Last-Train.png"},{"chrome","Chrome-Loop.png"},{"tide","Last-Ferry.png"},{"lantern","Far-Window.png"},{"cloud","Cloud-Bank.png"},{"night","Night-Mountains.png"},{"amber","Amber-Dunes.png"},{"jade","Jade-Tide.png"},{"cogito","Cogito.png"},{"black",null}
    };
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint colorKey, byte alpha, uint flags);
    sealed class Cover : Form {
        // A layered, transparent window passes mouse input to other processes.
        // Alpha stays opaque so the monitor continues to display the cover.
        protected override void OnHandleCreated(EventArgs e) {
            base.OnHandleCreated(e);
            if(!SetLayeredWindowAttributes(Handle, 0, 255, 2)) throw new IOException("Cannot create click-through cover");
        }
        public Image Picture;
        public Cover(){FormBorderStyle=FormBorderStyle.None;BackColor=Color.Black;TopMost=true;ShowInTaskbar=false;StartPosition=FormStartPosition.Manual;DoubleBuffered=true;AutoScaleMode=AutoScaleMode.None;}
        protected override bool ShowWithoutActivation {get{return true;}}
        protected override CreateParams CreateParams {get{var p=base.CreateParams;p.ExStyle |= 0x08000000|0x80|0x20|0x80000;return p;}}
        protected override void WndProc(ref Message m){if(m.Msg==0x84){m.Result=new IntPtr(-1);return;}base.WndProc(ref m);}
        protected override void OnPaint(PaintEventArgs e){
            e.Graphics.Clear(Color.Black);if(Picture==null)return;
            double scale=Math.Max((double)ClientSize.Width/Picture.Width,(double)ClientSize.Height/Picture.Height);
            int w=(int)Math.Ceiling(Picture.Width*scale),h=(int)Math.Ceiling(Picture.Height*scale);
            e.Graphics.InterpolationMode=InterpolationMode.HighQualityBilinear;
            e.Graphics.DrawImage(Picture,(ClientSize.Width-w)/2,(ClientSize.Height-h)/2,w,h);
        }
    }
    readonly Dictionary<Rectangle,Cover> covers=new Dictionary<Rectangle,Cover>();
    Image image;
    string style;
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    public bool Active {get{return style!=null;}}
    void PaintAll(Image picture){
        foreach(var cover in covers.Values)cover.Picture=picture;
        foreach(var cover in covers.Values)cover.Refresh();
        if(DwmFlush()!=0)throw new IOException("Compositor did not confirm paint");
    }
    public int ConfirmBlack(){int count=Apply("black");PaintAll(null);return count;}
    public int Apply(string next){
        string file;
        if(!Files.TryGetValue(next,out file))throw new ArgumentException("Unknown wallpaper");
        if(next==style)return Sync();
        var old=image;
        image=null;
        style="black";
        try{
            int count=Sync();
            PaintAll(null);
            if(file==null)return count;
            Bitmap fresh;
            using(var source=Image.FromFile(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"PrivacyWallpapers",file))){
                fresh=new Bitmap(source);
            }
            image=fresh;
            int ready=Sync();
            PaintAll(fresh);
            style=next;
            return ready;
        }catch{
            var failed=image;
            image=null;
            try{PaintAll(null);}finally{if(failed!=null)failed.Dispose();}
            throw;
        }finally{if(old!=null)old.Dispose();}
    }
    public int Sync(){
        if(style==null)return 0;
        var bounds=new HashSet<Rectangle>();
        if(!EnumDisplayMonitors(IntPtr.Zero,IntPtr.Zero,delegate(IntPtr m,IntPtr dc,ref Box box,IntPtr d){bounds.Add(box.Bounds);return true;},IntPtr.Zero)||bounds.Count==0)throw new IOException("No active monitor");
        foreach(var rect in bounds){
            Cover c;if(!covers.TryGetValue(rect,out c)){
                c=new Cover{Bounds=rect,Picture=image};
                try{
                if(!SetWindowDisplayAffinity(c.Handle,0x11))throw new IOException("Capture exclusion unavailable");
                c.Show();c.Refresh();covers.Add(rect,c);
                }catch{c.Dispose();throw;}
            }
            if(!SetWindowPos(c.Handle,new IntPtr(-1),rect.X,rect.Y,rect.Width,rect.Height,0x10))throw new IOException("Placement failed");
            uint affinity;Box actual;
            if(!c.Visible||!GetWindowRect(c.Handle,out actual)||actual.Bounds!=rect||!GetWindowDisplayAffinity(c.Handle,out affinity)||affinity!=0x11)throw new IOException("Unverified cover");
        }
        foreach(var r in covers.Keys.Where(r=>!bounds.Contains(r)).ToArray()){covers[r].Dispose();covers.Remove(r);}
        Application.DoEvents();return covers.Count;
    }
    public void Dispose(){foreach(var c in covers.Values)c.Dispose();covers.Clear();if(image!=null)image.Dispose();image=null;style=null;Application.DoEvents();}
}
