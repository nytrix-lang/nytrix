;; Run against the independent platform_vst3.c native bundle.
use core
use core.os.args as args
use core.os.sound.daw.plugin.descriptor as desc
use core.os.sound.daw.plugin.vst3 as vst

def str file=args.value("--file","")
def str id="2A112233445566778899AABBCCDDEEFF"
assert(file!="","pass --file")
def rows=desc.describe(file)
assert(rows.len==1 && rows[0]["id"]==id,"native VST3 factory canonical ID")
def h=vst.open(file,id,48000)

if h.len==0 { eprint("VST3-OPEN-FAILED") exit(1) }
def ptr instance=h.get("instance",0)
assert(instance && h.get("latency",0)==73,"VST3 open/latency")
assert(vst.start(instance),"VST3 start")
def ptr pcm=zalloc(512*8)
assert(pcm,"allocate PCM")
for i in range(1024) { store32_f32(pcm,0.5,i*4) }
assert(vst.process(instance,pcm,512),"VST3 process")
assert(abs(load32_f32(pcm,0)-0.25)<0.00001,"gain")
assert(vst.parameter(instance,91,0.0),"parameter")
assert(vst.process(instance,pcm,512),"process muted")
assert(abs(load32_f32(pcm,0))<0.00001,"muted")
vst.stop(instance)
vst.close(h)
free(pcm)
print("PLATFORM-VST3-OK")
exit(0)
