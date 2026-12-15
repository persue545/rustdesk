using System;
using System.Net;
using System.Net.Sockets;
using System.Text;

class RouteStatusTest {
    static void Main(string[] args) {
        var peer=IPAddress.Parse(args[0]);
        string[] rows={"active; direct 192.0.2.4:3412, tx 1 rx 2",
            "active; direct [2001:db8::1]:3412, tx 1 rx 2","active; relay \"hkg\", tx 1 rx 2",
            "active; peer-relay other, tx 1 rx 2","idle; offline","active; direct invalid, tx 1 rx 2"};
        string[] expected={"v4","v6","relay","relay","unknown","unknown"};
        for(int i=0;i<rows.Length;i++) {
            if(RouteStatus.Parse("100.0.0.1 other x android active; relay us,\n"+peer+"  pad user android "+rows[i],peer)!=expected[i])
                throw new Exception("Fixture failed "+i);
        }
        using(var client=new UdpClient(new IPEndPoint(IPAddress.Loopback,0)))
        using(var server=new UdpClient(new IPEndPoint(IPAddress.Loopback,0))) {
            string token=Guid.NewGuid().ToString("N");
            RouteStatus.Reply(server,(IPEndPoint)client.Client.LocalEndPoint,token);
            client.Client.ReceiveTimeout=3500;
            var from=new IPEndPoint(IPAddress.Any,0);
            if(Encoding.ASCII.GetString(client.Receive(ref from))!="unknown "+token || !from.Equals(server.Client.LocalEndPoint))
                throw new Exception("UDP correlation failed");
        }
        Console.WriteLine("Fixtures and UDP passed. Current peer: "+RouteStatus.Read(peer));
    }
}
