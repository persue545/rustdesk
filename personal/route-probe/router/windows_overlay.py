import json,shutil
from pathlib import Path
root=Path(__file__).resolve().parent
src,=(root.parent/"modules/golang.zx2c4.com").glob("wireguard@*/tun/netstack/tun.go")
local=root.parent/"wireguard-win"
if not local.exists():
    shutil.copytree(src.parents[2],local,copy_function=shutil.copyfile)
src=local/"tun/netstack/tun.go"
(root/"windows.mod").write_text((root/"go.mod").read_text()+"\nreplace golang.zx2c4.com/wireguard => ../wireguard-win\n")
shutil.copyfile(root/"go.sum",root/"windows.sum")
text=src.read_text(encoding="utf8")
assert text.count("tcp.NewProtocol,")==1 and text.count("tun.stack.Close()")==1
for mode in ("cubic","reno"):
    code=text.replace("tun.stack.Close()","tun.stack.Destroy()")
    if mode=="cubic":
        code=code.replace("tcp.NewProtocol,", "tcp.NewProtocolCUBIC,")
    target=root/f"win-{mode}.go.txt"
    target.write_text(code,encoding="utf8")
    overlay=json.loads((root/"overlay.json").read_text())
    overlay["Replace"][str(src)]=str(target)
    (root/f"win-{mode}.json").write_text(json.dumps(overlay),encoding="utf8")
