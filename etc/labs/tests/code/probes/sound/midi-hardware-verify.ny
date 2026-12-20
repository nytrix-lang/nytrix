;; Manual physical ALSA/UMP acceptance probe. Requires explicitly selected
;; hardware; automated virtual-port regression lives in midi-alsa-clock.nshape.
;;
;; Clock source must emit 24 MIDI clocks per quarter note at the specified BPM.
;;   ny etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input="DEVICE" --bpm=120 --seconds=30
;;
;; For physical I/O, connect the interface's MIDI OUT to its MIDI IN. The
;; output may be a different device from the input (e.g. USB/5-pin adapters).
;;   ny etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input="IN" --output="OUT" --mode=loopback
;;
;; Select a real device with midi.list_devices(); "Midi Through" is a kernel
;; software port and does not qualify as physical hardware evidence.
use core
use core.os (ticks)
use core.os.args as args
use core.os.sound.midi as midi
use core.os.sound.ump as ump
use core.str as str

fn show_devices() {
   for d in midi.list_devices() {
      print(to_str(d.get("id",""))+"  "+to_str(d.get("name",""))+"  in="+to_str(d.get("input",false))+" out="+to_str(d.get("output",false)))
   }
}

fn select_device(str query,bool input) any {
   ;; An acceptance run must identify one endpoint, even if several devices
   ;; have identical names or contain the same search term.
   mut matches=[]
   for d in midi.list_devices() {
      if bool(d.get(input ? "input" : "output",false)) &&
      (to_str(d.get("id",""))==query || to_str(d.get("name",""))==query) {
         matches=matches.append(d)
      }
   }
   matches.len==1 ? matches[0] : 0
}

fn virtual_port(dict d) bool {
   ;; This known ALSA kernel loopback is useful for software regression but
   ;; cannot be accepted as evidence from a physical MIDI cable.
   str.startswith(to_str(d.get("name","")),"Midi Through:")
}

fn send_off(any output,dict device,int group) {
   if to_str(device.get("backend",""))=="alsa-ump" {
      def dict msg={"type":"midi2","words":[0x40856100 | (group<<24),0]}
      _=midi.write_message(output,msg)
   } else { _=midi.write_message(output,midi.note_off(5,97)) }
}

fn usage() {
   print("Usage: ny etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --list | --input=EXACT_ID_OR_NAME [--mode=clock|loopback] [--output=EXACT_ID_OR_NAME] [--bpm=120] [--seconds=30] [--max-ppm=2000] [--group=0..15] [--software-test]")
}

if args.flag("--help") || args.flag("-h") { usage() exit(0) }
def input_name=args.value("--input","")
def output_name=args.value("--output","")
def mode=args.value("--mode","clock")
def bpm=args.int_value("--bpm",120)
def seconds=args.int_value("--seconds",30)
def max_ppm=args.int_value("--max-ppm",2000)
def group=args.int_value("--group",0)
def software_test=args.flag("--software-test")

if args.flag("--list") { show_devices() exit(0) }
if input_name=="" || (mode!="clock" && mode!="loopback") || bpm<30 || bpm>300 || seconds<5 || seconds>3600 || max_ppm<0 || group<0 || group>15 {
   usage()
   exit(2)
}

if mode=="loopback" && output_name=="" {
   print("Physical loopback requires --output and a cable between physical OUT and IN")
   exit(2)
}

def in_dev=select_device(input_name,true)

if !is_dict(in_dev) {
   print("NO UNIQUE INPUT DEVICE: "+input_name)
   show_devices()
   exit(2)
}

if !software_test && virtual_port(in_dev) { print("SOFTWARE PORT: Midi Through cannot qualify as physical I/O") exit(2) }
def input=midi.open_input(in_dev)

if !is_dict(input) { print("INPUT OPEN FAILED: "+input_name) exit(2) }
print("Input: "+to_str(in_dev.get("id",""))+" "+to_str(in_dev.get("name",""))+" ("+to_str(in_dev.get("backend",""))+")")

if mode=="loopback" {
   def out_dev=select_device(output_name,false)
   if !is_dict(out_dev) { _=midi.close_stream(input) print("NO UNIQUE OUTPUT DEVICE: "+output_name) show_devices() exit(2) }
   if !software_test && virtual_port(out_dev) { _=midi.close_stream(input) print("SOFTWARE PORT: Midi Through cannot qualify as physical I/O") exit(2) }
   def output=midi.open_output(out_dev)
   if !is_dict(output) { _=midi.close_stream(input) print("OUTPUT OPEN FAILED: "+output_name) exit(2) }
   print("Output: "+to_str(out_dev.get("id",""))+" "+to_str(out_dev.get("name",""))+" ("+to_str(out_dev.get("backend",""))+")")
   ;; Drain input before the outbound test so stale hardware messages cannot
   ;; count as a response. Select uncommon pitch/controller values.
   _=midi.read_messages(input,0)
   ;; Use native 64-bit MIDI 2.0 voice packets with the endpoint's chosen
   ;; group; legacy ALSA sequencing uses the ordinary MIDI 1.0 codec.
   mut bool sent=false
   if to_str(out_dev.get("backend",""))=="alsa-ump" {
      sent=midi.write_message(output,{"type":"midi2","words":[0x40956100 | (group<<24),103<<25]}) &&
      midi.write_message(output,{"type":"midi2","words":[0x40b56600 | (group<<24),83<<25]})
   } else {
      sent=midi.write_message(output,midi.note_on(5,97,103)) &&
      midi.write_message(output,midi.control_change(5,102,83))
   }
   if !sent {
      send_off(output,out_dev,group)
      _=midi.close_stream(output) _=midi.close_stream(input)
      print("OUTPUT WRITE FAILED") exit(1)
   }
   mut bool note=false
   mut bool control=false
   def deadline=ticks()+3000000000
   while ticks()<deadline && (!note || !control) {
      for msg in midi.read_messages(input,100) {
         mut list decoded=[msg]
         if to_str(msg.get("type",""))=="midi2" {
            def list words=msg.get("words",[])
            if words.len==0 || ((int(words[0])>>24)&15)!=group { continue }
            decoded=ump.decode(words)
         }
         for ev in decoded {
            if to_str(ev.get("type",""))=="note_on" && int(ev.get("channel",-1))==5 && int(ev.get("note",-1))==97 && int(ev.get("velocity",0))>0 { note=true }
            if to_str(ev.get("type",""))=="control_change" && int(ev.get("channel",-1))==5 && int(ev.get("controller",-1))==102 && int(ev.get("value",-1))==83 { control=true }
         }
      }
   }
   send_off(output,out_dev,group)
   _=midi.close_stream(output)
   _=midi.close_stream(input)
   if !note || !control {
      print("MIDI LOOPBACK FAIL: note="+to_str(note)+" cc="+to_str(control))
      exit(1)
   }
   print((software_test ? "SOFTWARE MIDI LOOPBACK PASS" : "PHYSICAL MIDI LOOPBACK PASS")+": note on and controller 102 received")
   exit(0)
}

print("Receive external MIDI clock at "+to_str(bpm)+" BPM for "+to_str(seconds)+" seconds")
def int expected_pulses=bpm*24*seconds/60+1
def int target_interval=60000000000/(bpm*24)
mut int first=0
mut int last=0
mut int count=0
mut int min_delta=0
mut int max_delta=0
mut int nonmonotonic=0
mut int untimestamped=0
mut int long_gaps=0
def deadline=ticks()+(seconds+15)*1000000000
while ticks()<deadline && count<expected_pulses {
   for msg in midi.read_messages(input,100) {
      mut list decoded=[msg]
      if to_str(msg.get("type",""))=="midi2" {
         def list words=msg.get("words",[])
         if words.len==0 || ((int(words[0])>>24)&15)!=group { continue }
         decoded=ump.decode(words)
      }
      for ev in decoded {
         if to_str(ev.get("type",""))!="clock" { continue }
         def str time_source=to_str(msg.get("time_source","host-read"))
         if time_source!="alsa-queue" && time_source!="alsa-rawmidi" { untimestamped+=1 }
         def t=int(msg.get("time_ns",0))
         if t<=0 { nonmonotonic+=1 continue }
         if count==0 { first=t }
         if count>0 {
            def d=t-last
            if d<=0 { nonmonotonic+=1 }
            if d>target_interval*3/2 { long_gaps+=1 }
            if count==1 || d<min_delta { min_delta=d }
            if d>max_delta { max_delta=d }
         }
         last=t
         count+=1
      }
   }
}

_=midi.close_stream(input)

if count<expected_pulses || nonmonotonic>0 || untimestamped>0 || long_gaps>0 || last<=first {
   print("EXTERNAL CLOCK FAIL: received="+to_str(count)+" required="+to_str(expected_pulses)+" invalid_timestamps="+to_str(nonmonotonic)+" host_read_timestamps="+to_str(untimestamped)+" long_gaps="+to_str(long_gaps))
   exit(1)
}

def int expected_ns=(count-1)*target_interval
def int elapsed=last-first
def f64 measured_bpm=60000000000.0*float(count-1)/(24.0*float(elapsed))
def int error_ns=elapsed-expected_ns
def int absolute_error=error_ns<0 ? -error_ns : error_ns
def f64 drift_ppm=float(absolute_error)*1000000.0/float(expected_ns)
print("External clock pulses: "+to_str(count)+"; measured BPM: "+to_str(measured_bpm))
print("Clock-rate error: "+to_str(drift_ppm)+" ppm; min/max arrival spacing: "+to_str(float(min_delta)/1000000.0)+"/"+to_str(float(max_delta)/1000000.0)+" ms")

if drift_ppm>float(max_ppm) {
   print("EXTERNAL CLOCK DRIFT FAIL: exceeds "+to_str(max_ppm)+" ppm")
   exit(1)
}

print((software_test ? "SOFTWARE CLOCK DRIFT PASS" : "EXTERNAL CLOCK DRIFT PASS")+" (kernel receive timestamps)")
