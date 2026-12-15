// Replay real encoded packet sizes over a deterministic FIFO link. This
// measures deadline misses in the model, not the remote tablet's display FPS.
import 'dart:io';
import 'dart:math';
import '../lib/models/wan_stream.dart';

Future<List<int>> packets(String encoder, int quality) async {
  final rate = 6000 * quality ~/ 50;
  final out = await Process.run(encoder, [
    '-hide_banner','-loglevel','error','-f','lavfi','-i',
    'testsrc2=size=1280x720:rate=60','-frames:v','180','-c:v','libx264',
    '-preset','ultrafast','-tune','zerolatency','-b:v','${rate}k',
    '-maxrate','${rate}k','-bufsize','${rate ~/ 2}k','-g','60',
    '-f','framecrc','pipe:1'
  ]);
  if(out.exitCode!=0) throw StateError(out.stderr.toString());
  final frames=out.stdout.toString().split('\n').where((s)=>s.startsWith('0,'))
      .map((s)=>int.parse(s.split(',')[4].trim())).toList();
  if(frames.length!=180) throw StateError('Unexpected packet count');
  return frames;
}

void main(List<String> args) async {
  final high=WanStreamPolicy.smoothQuality(false), low=WanStreamPolicy.smoothQuality(true);
  final sizes=<int,List<int>>{};
  for(final q in [50,high,low]) {sizes[q]=await packets(args.single,q);}
  for(final capacity in [3.0,3.5,4.0]) {
    double run(int start, bool adaptive) {
      final policy=WanStreamPolicy(), loss=Random(29);
      double queue=0;
      int timely=0, q=start;
      for(int i=0;i<3600;i++) {
        final weak=i>=600 && i<2400;
        final mbps=weak?capacity:12.0;
        final bytesPerMs=mbps*125;
        queue=max(0.0,queue-1000/60*bytesPerMs);
        queue+=sizes[q]![i%180];
        if(weak && loss.nextDouble()<0.02) queue+=bytesPerMs*45;
        final delay=queue/bytesPerMs;
        if(weak && delay+60<=220) timely++;
        if(i%60==0) {
          final decision=policy.observe(120+delay.round());
          if(adaptive && decision!=null) q=WanStreamPolicy.smoothQuality(decision);
        }
      }
      return timely/30;
    }
    final control=run(50,false), fixed=run(high,false), adapted=run(high,true);
    print('720p60 H264 / ${capacity}Mbps / simulated 2% stalls: timely frames/s, fixed 50=${control.toStringAsFixed(1)}, fixed 35=${fixed.toStringAsFixed(1)}, adaptive=${adapted.toStringAsFixed(1)}');
    if(adapted<=fixed || adapted<=control) throw StateError('No improvement over fixed quality');
  }
}
