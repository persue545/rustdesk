using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

static class RouteStatus {
    static int busy;

    internal static string Parse(string status, IPAddress peer) {
        foreach (string line in status.Split('\n')) {
            var fields = line.Trim().Split((char[])null, 2, StringSplitOptions.RemoveEmptyEntries);
            if (fields.Length != 2 || fields[0] != peer.ToString()) continue;
            var path = Regex.Match(fields[1], @"\bactive;\s+(direct|relay|peer-relay)\s+([^,\s]+)");
            if (!path.Success) return "unknown";
            if (path.Groups[1].Value != "direct") return "relay";
            string endpoint = path.Groups[2].Value;
            int port = endpoint.LastIndexOf(':');
            IPAddress ip;
            if (port <= 0 || !IPAddress.TryParse(endpoint.Substring(0, port).Trim('[', ']'), out ip)) return "unknown";
            return ip.AddressFamily == AddressFamily.InterNetwork ? "v4" : "v6";
        }
        return "unknown";
    }

    internal static string Read(IPAddress peer) {
        var cli = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Tailscale", "tailscale.exe");
        using (var process = Process.Start(new ProcessStartInfo(cli, "status") {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true
        })) {
            var stdout = process.StandardOutput.ReadToEndAsync();
            if (!process.WaitForExit(1800)) { process.Kill(); return "unknown"; }
            return process.ExitCode == 0 ? Parse(stdout.Result, peer) : "unknown";
        }
    }

    internal static void Reply(UdpClient socket, IPEndPoint peer, string token) {
        if (Interlocked.Exchange(ref busy, 1) != 0) return;
        ThreadPool.QueueUserWorkItem(delegate {
            try {
                string path;
                try { path = Read(peer.Address); }
                catch (Exception) { path = "unknown"; }
                var data = Encoding.ASCII.GetBytes(path + " " + token);
                socket.Client.SendTo(data, peer);
            } catch (SocketException) {
            } catch (ObjectDisposedException) {
            } finally { Interlocked.Exchange(ref busy, 0); }
        });
    }
}
