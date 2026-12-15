using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;

class DisplayLease {
    // Keep recovery independent of the UDP owner. A crash can leave a saved
    // layout even when no tablet is present to trigger another request.
    internal sealed class LayoutRecovery {
        readonly Action enter, restore;
        internal long RetryAt { get; private set; }
        internal bool Pending { get { return RetryAt != long.MaxValue; } }
        internal LayoutRecovery(Action enter, Action restore) {
            this.enter=enter; this.restore=restore;
        }
        static bool TryLayout(Action action) {
            try { action(); return true; }
            catch(Exception e) {
                if (!(e is IOException || e is InvalidOperationException ||
                      e is InvalidDataException || e is UnauthorizedAccessException ||
                      e is System.ComponentModel.Win32Exception || e is ArgumentException)) throw;
                Console.Error.WriteLine("Display transition: "+e.Message);
                return false;
            }
        }
        internal bool TryRestore(long now) {
            RetryAt=TryLayout(restore) ? long.MaxValue : now+1000;
            return !Pending;
        }
        internal bool TryEnter(long now) {
            if(Pending) return false;
            if(TryLayout(enter)) return true;
            // Enter may have failed after persisting and applying the change.
            TryRestore(now);
            return false;
        }
    }
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags,out uint paths,out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags,ref uint paths,[Out] byte[] path,ref uint modes,[Out] byte[] mode,IntPtr topology);
    [DllImport("user32.dll")] static extern int SetDisplayConfig(uint paths,byte[] path,uint modes,byte[] mode,uint flags);
    const int PathSize=72, ModeSize=64;
    const uint Supplied=32, Apply=128, Validate=64;
    static readonly string Journal=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"state","layout.bin");
    sealed class Layout {
        public byte[] Paths,Modes;
        public int Count {get{return Paths.Length/PathSize;}}
        public int Primary() {
            for(int i=0;i<Count;i++){
                uint index=BitConverter.ToUInt32(Paths,i*PathSize+12);
                if(index>=Modes.Length/ModeSize) continue;
                int m=(int)index*ModeSize;
                if(BitConverter.ToUInt32(Modes,m)==1 && BitConverter.ToInt32(Modes,m+28)==0 && BitConverter.ToInt32(Modes,m+32)==0) return i;
            }
            throw new InvalidDataException("No primary display");
        }
        public void Set(byte[] paths,uint action){
            int code=SetDisplayConfig((uint)(paths.Length/PathSize),paths,(uint)(Modes.Length/ModeSize),Modes,action|Supplied);
            if(code!=0)throw new InvalidOperationException("Display configuration: "+code);
        }
    }
    static Layout Read(){
        for(int i=0;i<5;i++){uint n,m;int err=GetDisplayConfigBufferSizes(2,out n,out m);
            if(err!=0) throw new InvalidOperationException("Display sizes: "+err);
            var p=new byte[n*PathSize];var v=new byte[m*ModeSize];err=QueryDisplayConfig(2,ref n,p,ref m,v,IntPtr.Zero);
            if(err==122)continue;if(err!=0)throw new InvalidOperationException("Display query: "+err);
            Array.Resize(ref p,(int)n*PathSize);Array.Resize(ref v,(int)m*ModeSize);return new Layout{Paths=p,Modes=v};
        }throw new IOException("Displays changing");
    }
    static WindowGather gathered;
    internal static void RecoverWindows(){if(gathered!=null)gathered.RecoverOffscreen();}
    internal static void Enter(){
        Layout l=Read(); if(l.Count<2)return;
        byte[] primary=new byte[PathSize];Buffer.BlockCopy(l.Paths,l.Primary()*PathSize,primary,0,PathSize);
        l.Set(primary,Validate);
        Directory.CreateDirectory(Path.GetDirectoryName(Journal));
        using(var f=new FileStream(Journal+".tmp",FileMode.Create,FileAccess.Write,FileShare.None))
        using(var w=new BinaryWriter(f)){w.Write(l.Paths.Length);w.Write(l.Paths);w.Write(l.Modes.Length);w.Write(l.Modes);w.Flush();f.Flush(true);}
        var secondaryWindows = WindowGather.Capture();
        File.Move(Journal+".tmp",Journal);l.Set(primary,Apply);
        if(Read().Count!=1)throw new IOException("Single-screen transition failed");
        // Windows can minimize disconnected-monitor windows after the topology
        // query has already returned one monitor. Wait for the shell transition.
        for (int i = 0; i < 20; i++) {
            System.Windows.Forms.Application.DoEvents();
            Thread.Sleep(50);
        }
        secondaryWindows.MoveToPrimary();
        gathered=secondaryWindows;
    }
    internal static void Restore(){
        gathered=null;
        if(!File.Exists(Journal))return;
        using(var r=new BinaryReader(File.OpenRead(Journal))){
            int n=r.ReadInt32();if(n<=0||n>72*128||n%72!=0)throw new InvalidDataException();
            var p=r.ReadBytes(n);int m=r.ReadInt32();if(m<=0||m>64*512||m%64!=0)throw new InvalidDataException();
            var v=r.ReadBytes(m);if(v.Length!=m)throw new EndOfStreamException();
            var l=new Layout{Paths=p,Modes=v};try{l.Set(p,Apply);}
            catch(InvalidOperationException){if(SetDisplayConfig(0,null,0,null,Apply|4)!=0)throw;}
            if(Read().Count<2)throw new IOException("Still waiting for a second display");
        }
        File.Delete(Journal);
    }
    // Display and wallpaper use independent tokens. Never uncover the desktop
    // on behalf of a replacement session, even after the old heartbeat expires.
    internal static bool CanReplaceCover(long now, long expiry, string style, Func<bool> connected) {
        return now >= expiry && style != "off" && connected();
    }
    static bool Session(string peer){
        var sessions = IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpConnections()
            .Where(c => c.State == TcpState.Established && c.LocalEndPoint.Port == 21118).ToArray();
        if (sessions.Any(c => c.RemoteEndPoint.Address.MapToIPv4().ToString() == peer)) return true;
        var forwarded = sessions.FirstOrDefault(c => c.RemoteEndPoint.Address.Equals(c.LocalEndPoint.Address));
        if (forwarded == null) return false;
        try {
            var uri = new UriBuilder("http", forwarded.LocalEndPoint.Address.ToString(), 41690, "/active").Uri;
            var request = (HttpWebRequest)WebRequest.Create(uri);
            request.Proxy = null;
            request.AllowAutoRedirect = false;
            request.Timeout = request.ReadWriteTimeout = 400;
            using (var response = request.GetResponse())
            using (var input = new StreamReader(response.GetResponseStream())) return input.ReadLine() == peer;
        } catch (WebException) { return false; } catch (IOException) { return false; }
    }
    [STAThread]
    static int Main(string[] args){
        WallpaperPrivacy.SetProcessDpiAwarenessContext(new IntPtr(-4));
        try{
            if(args.Length==1 && args[0]=="inspect"){var l=Read();Console.WriteLine("Active="+l.Count+" primaryIndex="+l.Primary());return 0;}
            using(var m=new Mutex(false,"Local\\RustDeskPrimaryDisplayLease")){
                if(!m.WaitOne(0))return 0;
                if(args.Length==1 && args[0]=="test"){Restore();try{Enter();Thread.Sleep(3500);Console.WriteLine("During="+Read().Count);}finally{Restore();}Console.WriteLine("Restored="+Read().Count);return 0;}
                if(args.Length!=2)return 2;
                var local=IPAddress.Parse(args[0]);var peer=IPAddress.Parse(args[1]);
                using(var wall=new WallpaperPrivacy())
                using(var u=new UdpClient(new IPEndPoint(local,41689))){
                    string wallpaperOwner=null;int revision=-1;long wallExpiry=0;long nextCheck=0;bool showing=false;
                    string owner=null,closed=null;var time=Stopwatch.StartNew();long expiry=0;
                    var layout=new LayoutRecovery(Enter,Restore);
                    while(true){
                        if(time.ElapsedMilliseconds>=layout.RetryAt){
                            layout.TryRestore(time.ElapsedMilliseconds);
                            if(showing)nextCheck=0;
                        }
                        if(showing && time.ElapsedMilliseconds>=wallExpiry && owner==null){wall.Dispose();showing=false;}
                        if(showing && time.ElapsedMilliseconds>=nextCheck){
                            try{wall.Sync();}catch(IOException){/* Keep existing covers and retry the layout. */}
                            nextCheck=time.ElapsedMilliseconds+500;
                        }
                        if(owner!=null && time.ElapsedMilliseconds>=expiry){
                            closed=owner;owner=null;
                            layout.TryRestore(time.ElapsedMilliseconds);
                            if(showing)nextCheck=0;
                            continue;
                        }
                        // Incoming traffic wakes Poll immediately. With no live leases there is no timer to service.
                        long deadline=showing?Math.Min(nextCheck,layout.RetryAt):layout.RetryAt;
                        if(owner!=null)deadline=Math.Min(deadline,expiry);
                        int wait=deadline==long.MaxValue?-1:(int)(Math.Min(60000,Math.Max(0,deadline-time.ElapsedMilliseconds))*1000);
                        if(!u.Client.Poll(wait,SelectMode.SelectRead))continue;
                        var from=new IPEndPoint(IPAddress.Any,0);byte[] b;
                        try{b=u.Receive(ref from);}catch(SocketException e){if(e.SocketErrorCode==SocketError.TimedOut||e.SocketErrorCode==SocketError.ConnectionReset)continue;throw;}
                        if(!from.Address.Equals(peer)||b.Length>64)continue;
                        var fields=Encoding.ASCII.GetString(b).Split(' ');Guid id;
                        if(fields.Length!=2||!Guid.TryParseExact(fields[1],"N",out id))continue;
                        var token=fields[1];var cmd=fields[0];string reply=null;
                        if(cmd=="route"){RouteStatus.Reply(u,from,token);continue;}
                        if(cmd=="paths"){
                            try {
                                var request=(HttpWebRequest)WebRequest.Create(new UriBuilder("http",local.ToString(),41690,"/routes").Uri);
                                request.Proxy=null;request.AllowAutoRedirect=false;
                                request.Timeout=request.ReadWriteTimeout=400;
                                using(var response=request.GetResponse())
                                using(var reader=new StreamReader(response.GetResponseStream())){
                                    var json=reader.ReadLine();
                                    if(json!=null && json.Length<256){
                                        var bytes=Encoding.ASCII.GetBytes(token+" "+json);
                                        u.Send(bytes,bytes.Length,from);
                                    }
                                }
                            } catch(WebException){} catch(IOException){}
                            continue;
                        }
                        if(cmd.StartsWith("wall:")){
                            var parts=cmd.Split(':');int seq;
                            if(parts.Length!=3||!int.TryParse(parts[1],out seq)||seq<0)continue;
                            string style=parts[2];
                            bool replacement=wallpaperOwner!=token && showing;
                            if(replacement && !CanReplaceCover(time.ElapsedMilliseconds,wallExpiry,style,()=>Session(args[1])))continue;
                            if(wallpaperOwner!=token){wallpaperOwner=token;revision=-1;}
                            if(seq<revision)continue;
                            if(style=="off"){wall.Dispose();showing=false;revision=seq;reply="off:"+seq;}
                            else if(seq==revision && !showing){reply="failed:"+seq;}
                            else if(replacement || Session(args[1])){
                                revision=seq;
                                try{int count=style=="guard"?wall.ConfirmBlack():wall.Apply(style);showing=true;wallExpiry=time.ElapsedMilliseconds+18000;reply="shown:"+seq+":"+count;}
                                catch{
                                    showing=wall.Active;
                                    wallExpiry=time.ElapsedMilliseconds+18000;
                                    reply="failed:"+seq;
                                    if(showing){
                                        try{int count=wall.ConfirmBlack();reply="black:"+seq+":"+count;}
                                        catch{reply="retry:"+seq; /* Preserve surviving covers until recovery or disconnect. */}
                                    }
                                }
                            }else{reply="failed:"+seq;}
                        }else if(cmd=="end" && owner==token){
                            owner=null;closed=token;
                            if(layout.TryRestore(time.ElapsedMilliseconds))reply="off";
                            if(showing)nextCheck=0;
                        }
                        else if(cmd=="start" && owner==null && token!=closed && Session(args[1])){
                            if(layout.TryEnter(time.ElapsedMilliseconds)){
                                owner=token;expiry=time.ElapsedMilliseconds+35000;reply="applied";
                            }
                            if(showing)nextCheck=0;
                        }else if(cmd=="start" && owner==token){reply="applied";}
                        else if(cmd=="keep" && owner==token && Session(args[1])){RecoverWindows();expiry=time.ElapsedMilliseconds+35000;reply="alive";}
                        else if(token==closed)reply="expired";
                        if(reply!=null){var response=Encoding.ASCII.GetBytes(reply+" "+token);u.Send(response,response.Length,from);}
                    }
                }
            }
        }catch(Exception e){Console.Error.WriteLine(e.Message);try{Restore();}catch{}return 1;}
    }
}
