package common
import (
 "errors"
 "net"
 "time"
 "testing"
 "io"
)
type resetConn struct{net.Conn}
func (resetConn)Read([]byte)(int,error){return 0,errors.New("connection reset")}
func TestPipeDropsResetImmediately(t *testing.T){
 a,aPeer:=net.Pipe();defer aPeer.Close()
 b,bPeer:=net.Pipe();defer bPeer.Close()
 done:=make(chan struct{})
 go func(){Pipe(resetConn{a},b);close(done)}()
 select{case <-done:case <-time.After(time.Second):t.Fatal("reverse direction stranded after reset")}
}
func TestPipeKeepsHalfClosedResponse(t *testing.T){
 listen,err:=net.ListenTCP("tcp4",&net.TCPAddr{IP:net.IPv4(127,0,0,1)})
 if err!=nil{t.Fatal(err)}
 defer listen.Close()
 pair:=func()(*net.TCPConn,*net.TCPConn){
  a,err:=net.DialTCP("tcp4",nil,listen.Addr().(*net.TCPAddr));if err!=nil{t.Fatal(err)}
  b,err:=listen.AcceptTCP();if err!=nil{t.Fatal(err)}
  a.SetDeadline(time.Now().Add(time.Second*2))
  return a,b
 }
 a,one:=pair();defer a.Close()
 b,two:=pair();defer b.Close()
 go Pipe(one,two)
 for _,route:=range [][2]*net.TCPConn{{a,b},{b,a}}{
  if _,err:=route[0].Write([]byte("round trip"));err!=nil{t.Fatal(err)}
  if err:=route[0].CloseWrite();err!=nil{t.Fatal(err)}
  p,err:=io.ReadAll(route[1]);if err!=nil||string(p)!="round trip"{t.Fatalf("incomplete: %q %v",p,err)}
 }
}
