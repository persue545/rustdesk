using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;

namespace RustDeskAudio {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class Enumerator {}
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevices {
        void EnumAudioEndpoints(int flow, int mask, out IntPtr collection);
        void GetDefaultAudioEndpoint(int flow, int role, out IDevice device);
        void GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevice {
        void Activate(ref Guid id, uint flags, IntPtr parameters, out IntPtr instance);
        void OpenPropertyStore(uint mode,out IProperties store);
        void GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        void GetState(out int state);
    }
    [StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid id; public uint pid; }
    [StructLayout(LayoutKind.Explicit,Size=24)] struct Variant {
        [FieldOffset(0)] public ushort type;
        [FieldOffset(8)] public IntPtr ptr;
    }
    [ComImport,Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IProperties {
        void GetCount(out uint n); void GetAt(uint i,out PropertyKey k);
        void GetValue(ref PropertyKey k,out Variant value);
    }
    [ComImport,Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")] class Policy {}
    [ComImport,Guid("F8679F50-850A-41CF-9C72-430F290290C8"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicy {
        void Mix();void Format();void Reset();void SetFormat();void Period();void SetPeriod();
        void Share();void SetShare();void GetProperty();void SetProperty();
        void SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id,int role);
    }
    static class Audio {
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref Variant v);
        static readonly IDevices devices=(IDevices)new Enumerator();
        public static string Default(int role) {
            IDevice d;devices.GetDefaultAudioEndpoint(0,role,out d);
            try {string id;d.GetId(out id);return id;} finally {Marshal.ReleaseComObject(d);}
        }
        public static bool Active(string id) {
            IDevice d;devices.GetDevice(id,out d);
            try {int state;d.GetState(out state);return state==1;} finally {Marshal.ReleaseComObject(d);}
        }
        public static bool RemoteSpeaker(string id) {
            IDevice d;devices.GetDevice(id,out d);
            try {IProperties s;d.OpenPropertyStore(0,out s);
                try {var k=new PropertyKey{id=new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"),pid=14};Variant v;s.GetValue(ref k,out v);
                    try {var name=v.type==31 ? Marshal.PtrToStringUni(v.ptr) : "";
                        return new[]{"Steam Streaming Speakers","ToDesk Virtual Audio","tranScreen Audio"}.Any(x=>name.IndexOf(x,StringComparison.OrdinalIgnoreCase)>=0);
                    } finally {PropVariantClear(ref v);}
                } finally {Marshal.ReleaseComObject(s);}
            } finally {Marshal.ReleaseComObject(d);}
        }
        public static void Restore(string id,int role) {
            var p=(IPolicy)new Policy();try {p.SetDefaultEndpoint(id,role);}finally{Marshal.ReleaseComObject(p);}
        }
    }
    // A missing starting observation provides no restore target. Multiple peer
    // sockets and short reconnects share one baseline until the last one closes.
    class Session {
        string[] idle, baseline, lastLive;
        bool connected; long closedAt=-1;
        public void Sample(bool live,long ms,string[] current, Action<int,string,string> finish) {
            if(live) {
                if(!connected){baseline=idle;connected=true;}
                lastLive=current;closedAt=-1;return;
            }
            if(connected) {
                if(closedAt<0) closedAt=ms;
                if(ms-closedAt<5000)return;
                connected=false;
                if(baseline!=null)for(int i=0;i<3;i++){
                    if(baseline[i]!=null && current[i]!=null && baseline[i]!=current[i] && lastLive[i]==current[i])finish(i,baseline[i],current[i]);
                }
                baseline=null;idle=null;return;
            }
            idle=current;
        }
    }
    static class Program {
        static readonly string LogFile=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"audio-restore.log");
        static void Log(string s) {
            // A locked or full log must not stop playback device restoration.
            try { File.AppendAllText(LogFile,DateTime.Now.ToString("s")+" "+s+Environment.NewLine); }
            catch(IOException) { }
            catch(UnauthorizedAccessException) { }
        }
        static void Finish(int role,string before,string observed) {
            try {
                if(Audio.RemoteSpeaker(observed) && Audio.Active(before) && Audio.Default(role)==observed) {
                    Audio.Restore(before,role);
                    Log(Audio.Default(role)==before ? "Restored playback role "+role : "Restore unconfirmed for role "+role);
                }
            }catch(COMException e){Log("Skipped playback role "+role+" HRESULT "+e.ErrorCode);}
        }
        static int Main(string[] args) {
            if(args.Length==1 && args[0]=="inspect"){
                for(int i=0;i<3;i++){string id=Audio.Default(i);Console.WriteLine("role {0}: active={1} remoteSpeaker={2}",i,Audio.Active(id),Audio.RemoteSpeaker(id));}
                return 0;
            }
            if(args.Length==1 && args[0]=="test"){
                var s=new Session();var orig=new[]{"a","b","c"}; var switched=new[]{"x","b","c"};int count=0;
                Action<int,string,string> check=(i,a,b)=>{if(i!=0||a!="a"||b!="x")throw new Exception();count++;};
                s.Sample(true,0,switched,check);s.Sample(false,100,switched,check);s.Sample(false,6000,switched,check);
                if(count!=0)return 1;
                s.Sample(false,6100,orig,check);s.Sample(true,6200,switched,check);s.Sample(false,7000,switched,check);
                s.Sample(true,9000,switched,check);s.Sample(false,11000,switched,check);
                if(count!=0)return 1;s.Sample(false,16000,switched,check);return count==1?0:1;
            }
            var host=Environment.GetEnvironmentVariable("DISPLAY_HOST");
            var pad=Environment.GetEnvironmentVariable("DISPLAY_PAD");
            if(string.IsNullOrEmpty(host) || string.IsNullOrEmpty(pad) || host==pad) {
                Console.Error.WriteLine("Configure distinct DISPLAY_HOST and DISPLAY_PAD addresses.");
                return 2;
            }
            using(var m=new Mutex(false,"Local\\RustDeskAudioRestore")){
                if(!m.WaitOne(0))return 0;
                var session=new Session();var timer=Stopwatch.StartNew();
                while(true){
                    try {
                        bool live=IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpConnections().Any(c=>
                            c.State==TcpState.Established && c.LocalEndPoint.Port==21118 &&
                            c.LocalEndPoint.Address.MapToIPv4().ToString()==host &&
                            (c.RemoteEndPoint.Address.MapToIPv4().ToString()==pad || c.LocalEndPoint.Address.Equals(c.RemoteEndPoint.Address)));
                        var ids=new string[3];
                        for(int i=0;i<3;i++){try{ids[i]=Audio.Default(i);}catch(COMException){}}
                        session.Sample(live,timer.ElapsedMilliseconds,ids,Finish);
                    }catch(NetworkInformationException){/* An unknown network state must not end the session. */}
                    Thread.Sleep(1000);
                }
            }
        }
    }
}
