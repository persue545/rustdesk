"""Pin only the isolated service's WireGuard payloads. Keep disco/STUN available."""
from pathlib import Path
import json
root=Path(__file__).resolve().parent
src=root.parent/'tailscale-src/wgengine/magicsock'
mapping={}
def patch(name, edits):
    path=src/name
    data=path.read_text('utf-8')
    for old,new in edits:
        assert data.count(old)==1,(name,old)
        data=data.replace(old,new)
    target=root/('pinned-'+name+'.txt')
    target.write_text(data,'utf-8')
    mapping[str(path)]=str(target)
patch('magicsock.go', [
('type Conn struct {','type Conn struct {\n routePort uint16 // Immutable port assigned by the isolated gateway.'),
('c.port.Store(uint32(opts.Port))','c.routePort = opts.Port\n c.port.Store(uint32(opts.Port))'),
('if debugAlwaysDERP() {\n\t\tc.logf("disabled','if c.routePort == 41373 || (c.routePort==41371 && network!="udp4") || (c.routePort==41372 && network!="udp6") || debugAlwaysDERP() {\n\t\tc.logf("disabled'),
('if !c.havePrivateKey.Load() {\n\t\t// If we have no private key','if isGeneveEncap || c.routePort == 41373 || (c.routePort == 41371) != ipp.Addr().Unmap().Is4() { return false,false }\n if !c.havePrivateKey.Load() {\n\t\t// If we have no private key')])
patch('derp.go',[('if c.onDERPRecv != nil &&','if c.routePort != 41373 { return 0,nil }\n if c.onDERPRecv != nil &&')])
patch('endpoint.go',[('var err error\n\tif hasUDPTransport && udpAddr.ap.IsValid() {','''// The control plane can still use DERP for endpoint discovery.
    if de.c.routePort == 41373 {
        udpAddr = epAddr{}
        if !derpAddr.IsValid() { return errNoUDPOrDERP }
    } else {
        derpAddr = netip.AddrPort{}
        if !udpAddr.isDirect() || (de.c.routePort == 41371) != udpAddr.ap.Addr().Unmap().Is4() { return errNoUDPOrDERP }
    }
    var err error
    if hasUDPTransport && udpAddr.ap.IsValid() {''')])
(root/'overlay.json').write_text(json.dumps({'Replace':mapping}),'utf-8')
