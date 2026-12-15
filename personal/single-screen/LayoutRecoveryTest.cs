using System;
using System.IO;

// Pure state test. No display APIs, windows, sockets or journal files.
class LayoutRecoveryTest {
    static void Check(bool ok,string label) {
        if(!ok) throw new Exception(label);
    }

    static int Main() {
        int starts=0, restores=0;
        var lease=new DisplayLease.LayoutRecovery(
            delegate {
                starts++;
                if(starts==1) throw new IOException("simulated failure after layout change");
            },
            delegate {
                restores++;
                if(restores==1) throw new InvalidOperationException("simulated startup failure");
                if(restores==3) throw new UnauthorizedAccessException("simulated journal lock");
                if(restores==5) throw new InvalidDataException("simulated invalid journal");
            });
        Check(lease.RetryAt==0,"startup check due");
        Check(!lease.TryRestore(0) && lease.RetryAt==1000,"retry without traffic");
        Check(!lease.TryEnter(500) && starts==0,"pending layout protected");
        Check(lease.TryRestore(1000) && !lease.Pending,"startup restored");
        Check(!lease.TryEnter(1100) && restores==3,"failed entry attempts rollback");
        Check(lease.RetryAt==2100 && !lease.TryEnter(1500),"backoff after failed rollback");
        Check(lease.TryRestore(2100) && lease.TryEnter(3000),"entry after recovery");
        Check(!lease.TryRestore(4000) && !lease.TryEnter(4100),"preserve invalid journal");
        Check(lease.TryRestore(5000) && lease.RetryAt==long.MaxValue,"idle after recovery");
        Check(!DisplayLease.CanReplaceCover(17999,18000,"black",()=>true),"live cover stays owned");
        Check(!DisplayLease.CanReplaceCover(18001,18000,"off",()=>true),"other token cannot reveal desktop");
        Check(!DisplayLease.CanReplaceCover(18001,18000,"black",()=>false),"no session");
        Check(DisplayLease.CanReplaceCover(18000,18000,"black",()=>true),"handover keeps cover");
        Console.WriteLine("Layout recovery and cover handover: 13 checks passed");
        return 0;
    }
}
