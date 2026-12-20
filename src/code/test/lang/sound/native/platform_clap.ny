;; Run against gain.c built as a native CLAP shared library/bundle.
;; --state must identify a nonexistent file in a writable directory.
use core
use core.os.args as args
use core.os.sound.daw.plugin.descriptor as desc
use core.os.sound.daw.plugin.clap as clap
use core.os.sound.daw.plugin.stateio as state

def str file=args.value("--file","")
def str output=args.value("--state","")
def str id="org.nytrix.gain"
assert(file!="" && output!="","pass --file and --state")
def rows=desc.describe(file)
assert(rows.len==1 && rows[0]["id"]==id,"native CLAP factory")
print("CLAP-DESCRIBE-OK")
def h=clap.open(file,id,48000)

if h.len==0 { eprint("CLAP-OPEN-FAILED") exit(1) }
def ptr instance=h.get("instance",0)
assert(instance,"CLAP open (requires native libffi)")
assert(clap.start(instance),"CLAP start")
def ptr pcm=zalloc(512*8)
assert(pcm,"allocate PCM")
for i in range(1024) { store32_f32(pcm,0.5,i*4) }
assert(clap.parameter(instance,91,0.25),"parameter")
assert(clap.process(instance,pcm,512),"process")
assert(abs(load32_f32(pcm,0)-0.125)<0.00001,"gain")
clap.stop(instance)
assert(clap.save_state(instance,output),"binary state save")
assert(!clap.save_state(instance,output),"no overwrite")
clap.close(h)
def ptr raw=zalloc(9)
assert(state.read(output,raw,9)==8 && load64_f64(raw)==0.25,"binary state bytes")
free(raw)
def restored=clap.open(file,id,48000,output)

if restored.len==0 { eprint("CLAP-RELOAD-FAILED") exit(1) }
def ptr instance2=restored.get("instance",0)
assert(instance2 && clap.start(instance2),"state reload and start")
for i in range(1024) { store32_f32(pcm,0.5,i*4) }
assert(clap.process(instance2,pcm,512) && abs(load32_f32(pcm,0)-0.125)<0.00001,"recalled gain")
clap.stop(instance2)
clap.close(restored)
free(pcm)
print("PLATFORM-CLAP-OK")
exit(0)
