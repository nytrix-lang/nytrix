;; Optional in-process SoundFont synthesis via the native FluidSynth 2.x ABI.
;; Open, enumerate and close on the control thread. Once published, a handle
;; has one audio owner; the audio calls never resolve symbols or load samples.
module core.os.sound.daw.soundfont(available,open,close,presets,note_on,note_off,all_sounds_off,pitch_bend,pressure,key_pressure,cc,pitch_sensitivity,render,CHANNELS)
use core
use core.os (is_file)
use core.os.ffi as ffi
use core.os.prim as os
use core.str as str

def int CHANNELS=64
;; A raw record retains its own library reference and prebound C functions.
;; No mutable global loader state races independent project/control threads.
def int LIB=0,SETTINGS=8,SYNTH=16,SFID=24
def int DELETE_SYNTH=32,DELETE_SETTINGS=40,NOTE_ON=48,NOTE_OFF=56
def int PANIC=64,BEND=72,PRESSURE=80,CC=88,WRITE_FLOAT=96
def int KEY_PRESSURE=104,PITCH_SENS=112
def int HANDLE_BYTES=120

#windows {
   #link "kernel32"
   extern "" {
      fn MultiByteToWideChar(u32 codepage,u32 flags,ptr input,i32 size,ptr output,i32 count) i32
      fn LoadLibraryExW(ptr name,ptr file,u32 flags) ptr
   }
} #endif

fn _library(str name) any {
   #windows {
      ;; Restrict DLL lookup to the application, configured user directories
      ;; and system directories; never search the opened project's directory.
      def int n=MultiByteToWideChar(65001,8,cstr(name),-1,0,0)
      if n<=0 { return 0 }
      def ptr wide=zalloc(n*2)
      if !wide { return 0 }
      defer { free(wide) }
      if MultiByteToWideChar(65001,8,cstr(name),-1,wide,n)!=n { return 0 }
      def ptr lib=LoadLibraryExW(wide,0,0x1000)
      return lib ? __tag_native(lib) : 0
   } #endif
   ffi.dlopen(name,ffi.RTLD_NOW()|ffi.RTLD_LOCAL())
}

fn _supported() bool {
   (os.IS_LINUX || os.IS_MACOS || os.IS_WINDOWS) && (os.IS_X86_64 || os.IS_AARCH64)
}

fn _fluid_library() any {
   if !_supported() { return 0 }
   def list names=os.IS_WINDOWS ? ["libfluidsynth-3.dll","fluidsynth-3.dll","libfluidsynth.dll"] :
      (os.IS_MACOS ? ["libfluidsynth.3.dylib","/opt/homebrew/lib/libfluidsynth.3.dylib","/usr/local/lib/libfluidsynth.3.dylib","libfluidsynth.dylib"] :
       ["libfluidsynth.so.3","libfluidsynth.so"])
   for name in names {
      def lib=_library(name)
      if !lib { continue }
      mut bool ok=true
      for symbol in ["fluid_version","fluid_is_soundfont","new_fluid_settings","delete_fluid_settings","fluid_settings_setint","fluid_settings_setnum",
         "new_fluid_synth","delete_fluid_synth","fluid_synth_sfload","fluid_synth_program_select",
         "fluid_synth_set_channel_type","fluid_synth_get_sfont_by_id","fluid_sfont_iteration_start","fluid_sfont_iteration_next",
         "fluid_preset_get_name","fluid_preset_get_banknum","fluid_preset_get_num","fluid_synth_noteon",
         "fluid_synth_noteoff","fluid_synth_all_sounds_off","fluid_synth_pitch_bend","fluid_synth_channel_pressure",
         "fluid_synth_key_pressure","fluid_synth_cc","fluid_synth_pitch_wheel_sens","fluid_synth_write_float"] {
         if !ffi.dlsym(lib,symbol) { ok=false break }
      }
      if ok {
         ;; A filename or partial symbol match alone cannot establish
         ;; compatibility with the 2.x settings/iteration ABI.
         def ptr version=zalloc(16)
         if version {
            ffi.void3(ffi.dlsym(lib,"fluid_version"),version,ptr_add(version,4),ptr_add(version,8))
            ok=load32(version)==2
            free(version)
            if ok { return lib }
         }
      }
      _=ffi.dlclose(lib)
   }
   0
}

fn _abi_library() any {
   ;; The rate setting takes (pointer, string pointer, double). The existing
   ;; dynamic FFI integer call gates cannot marshal this mixed signature.
   ;; libffi is used only while preparing a synth (never during rendering).
   def list names=os.IS_WINDOWS ? ["libffi-8.dll","libffi-7.dll","libffi.dll"] :
      (os.IS_MACOS ? ["/usr/lib/libffi.dylib","libffi.dylib"] : ["libffi.so.8","libffi.so.7","libffi.so"])
   for name in names {
      def lib=_library(name)
      if !lib { continue }
      if ffi.dlsym(lib,"ffi_prep_cif") && ffi.dlsym(lib,"ffi_call") &&
         ffi.dlsym(lib,"ffi_type_pointer") && ffi.dlsym(lib,"ffi_type_double") && ffi.dlsym(lib,"ffi_type_sint32") {
         return lib
      }
      _=ffi.dlclose(lib)
   }
   0
}

fn available() bool {
   "Check installed native ABI dependencies without creating an audio device."
   def lib=_fluid_library()
   if !lib { return false }
   _=ffi.dlclose(lib)
   def abi=_abi_library()
   if !abi { return false }
   _=ffi.dlclose(abi)
   true
}

fn _set_rate(any lib,ptr settings,int rate) bool {
   def abi=_abi_library()
   if !abi { return false }
   defer { _=ffi.dlclose(abi) }
   def prep=ffi.dlsym(abi,"ffi_prep_cif")
   def call=ffi.dlsym(abi,"ffi_call")
   def ptr p=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_pointer"))
   def ptr d=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_double"))
   def ptr i=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_sint32"))
   def ptr mem=zalloc(160)
   if !mem { return false }
   defer { free(mem) }
   def ptr types=ptr_add(mem,64),args=ptr_add(mem,96)
   store64(types,p,0) store64(types,p,8) store64(types,d,16)
   def int convention=os.IS_WINDOWS ? 1 : (os.IS_X86_64 ? 2 : 1)
   if ffi.any5(prep,mem,convention,3,i,types)!=0 { return false }
   def name=cstr("synth.sample-rate")
   store64(mem,settings,120) store64(mem,name,128)
   store64_f64(mem,float(rate),136)
   store64(args,ptr_add(mem,120),0) store64(args,ptr_add(mem,128),8) store64(args,ptr_add(mem,136),16)
   ffi.void4(call,mem,__ffi_untag_ptr(ffi.dlsym(lib,"fluid_settings_setnum")),ptr_add(mem,144),args)
   load32(mem,144)==0
}

fn _filename(str file) bool {
   if file=="" || file.len>4096 { return false }
   for i in range(file.len) { if load8(file,i)==0 { return false } }
   is_file(file)
}

fn _fn(ptr h,int offset) any {
   ;; Reconstruct the native callable from its raw address, including
   ;; unaligned functions whose low bits happen to equal the native tag.
   def ptr p=load64(h,offset)
   if (int(p)&7)==6 { return ptr_add(0,int(p)*8+6) }
   __tag_native(p)
}

fn close(ptr h) {
   "Destroy on the control thread after all audio use has ceased."
   if !h { return }
   def ptr synth=load64(h,SYNTH),settings=load64(h,SETTINGS),lib=load64(h,LIB)
   if synth { ffi.void1(_fn(h,DELETE_SYNTH),synth) }
   if settings { ffi.void1(_fn(h,DELETE_SETTINGS),settings) }
   free(h)
   if lib { _=ffi.dlclose(lib) }
}

fn _prepare(str file,int rate) ptr {
   if rate<8000 || rate>192000 || !_filename(file) { return 0 }
   def lib=_fluid_library()
   if !lib { return 0 }
   ;; FluidSynth can also load DLS on some builds. This backend is for
   ;; SoundFont banks; reject a non-SoundFont header before creating a synth.
   if ffi.any1(ffi.dlsym(lib,"fluid_is_soundfont"),cstr(file))==0 {
      _=ffi.dlclose(lib)
      return 0
   }
   def ptr h=zalloc(HANDLE_BYTES)
   if !h { _=ffi.dlclose(lib) return 0 }
   mut bool ready=false
   store64(h,__ffi_untag_ptr(lib),LIB)
   store64(h,__ffi_untag_ptr(ffi.dlsym(lib,"delete_fluid_synth")),DELETE_SYNTH)
   store64(h,__ffi_untag_ptr(ffi.dlsym(lib,"delete_fluid_settings")),DELETE_SETTINGS)
   defer { if !ready { close(h) } }
   def ptr settings=__ffi_untag_ptr(ffi.pointer0(ffi.dlsym(lib,"new_fluid_settings")))
   if !settings { return 0 }
   store64(h,settings,SETTINGS)
   def set=ffi.dlsym(lib,"fluid_settings_setint")
   ;; Do not create a FluidSynth driver, sequencer or worker pool. Disable
   ;; deferred sample loading. Native chorus/reverb are part of SF presets;
   ;; the DAW's own routing/FX process their resulting stereo signal.
   for row in [["synth.midi-channels",CHANNELS],["synth.polyphony",256],["synth.cpu-cores",1],
      ["synth.threadsafe-api",0],["synth.dynamic-sample-loading",0],["synth.reverb.active",1],["synth.chorus.active",1]] {
      if ffi.any3(set,settings,cstr(row[0]),row[1])!=0 { return 0 }
   }
   if !_set_rate(lib,settings,rate) { return 0 }
   def ptr synth=__ffi_untag_ptr(ffi.pointer1(ffi.dlsym(lib,"new_fluid_synth"),settings))
   if !synth { return 0 }
   store64(h,synth,SYNTH)
   def int sfid=int(ffi.any3(ffi.dlsym(lib,"fluid_synth_sfload"),synth,cstr(file),0))&4294967295
   if sfid>2147483647 { return 0 }
   store32(h,sfid,SFID)
   def list funcs=["fluid_synth_noteon","fluid_synth_noteoff","fluid_synth_all_sounds_off",
      "fluid_synth_pitch_bend","fluid_synth_channel_pressure","fluid_synth_cc","fluid_synth_write_float",
      "fluid_synth_key_pressure","fluid_synth_pitch_wheel_sens"]
   for i in range(funcs.len) { store64(h,__ffi_untag_ptr(ffi.dlsym(lib,funcs[i])),NOTE_ON+i*8) }
   ready=true
   h
}

fn open(str path,int rate,int bank=0,int program=0) ptr {
   "Preload an SF2/SF3 and select an actual preset on all independent MIDI channels. Returns zero on failure."
   if bank<0 || bank>16383 || program<0 || program>127 { return 0 }
   def ptr h=_prepare(path,rate)
   if !h { return 0 }
   def ptr lib=load64(h,LIB),synth=load64(h,SYNTH)
   def select=ffi.dlsym(lib,"fluid_synth_program_select")
   def type=ffi.dlsym(lib,"fluid_synth_set_channel_type")
   def int sfid=load32(h,SFID)
   for ch in range(CHANNELS) {
      ;; Channel 9 must not silently select the GM percussion bank. Explicit
      ;; selection also permits a percussion preset on any independent slot.
      if ffi.any3(type,synth,ch,bank==128 ? 1 : 0)!=0 ||
         ffi.any5(select,synth,ch,sfid,bank,program)!=0 {
         close(h)
         return 0
      }
   }
   h
}

fn presets(str path) list {
   "Iterate and copy real native preset descriptors; no guessed GM names."
   def ptr h=_prepare(path,44100)
   if !h { return [] }
   defer { close(h) }
   def ptr lib=load64(h,LIB)
   def ptr sf=__ffi_untag_ptr(ffi.pointer2uint32(ffi.dlsym(lib,"fluid_synth_get_sfont_by_id"),load64(h,SYNTH),load32(h,SFID)))
   if !sf { return [] }
   def start=ffi.dlsym(lib,"fluid_sfont_iteration_start"),next=ffi.dlsym(lib,"fluid_sfont_iteration_next")
   def bank=ffi.dlsym(lib,"fluid_preset_get_banknum"),program=ffi.dlsym(lib,"fluid_preset_get_num"),name=ffi.dlsym(lib,"fluid_preset_get_name")
   ffi.void1(start,sf)
   mut list rows=[]
   ;; The complete legal MIDI bank/program namespace is finite.
   while rows.len<2097152 {
      def ptr preset=__ffi_untag_ptr(ffi.pointer1(next,sf))
      if !preset { break }
      def int b=int(ffi.any1(bank,preset)),p=int(ffi.any1(program,preset))
      def ptr title=__ffi_untag_ptr(ffi.pointer1(name,preset))
      rows=rows.append([b,p,title ? str.cstr_to_str(title) : ""])
   }
   rows
}

fn _channel(int ch) bool { ch>=0 && ch<CHANNELS }
fn _midi(int v) bool { v>=0 && v<=127 }

fn note_on(ptr h,int note,int velocity,int channel=0) bool {
   if !h || !_channel(channel) || !_midi(note) || !_midi(velocity) { return false }
   if velocity==0 { return note_off(h,note,channel) }
   ffi.any4(_fn(h,NOTE_ON),load64(h,SYNTH),channel,note,velocity)==0
}

fn note_off(ptr h,int note,int channel=0) bool {
   h && _channel(channel) && _midi(note) &&
      ffi.any3(_fn(h,NOTE_OFF),load64(h,SYNTH),channel,note)==0
}

fn all_sounds_off(ptr h,int channel=-1) bool {
   "Panic one channel or all channels (the default)."
   if !h || (channel!=-1 && !_channel(channel)) { return false }
   if channel>=0 { return ffi.any2(_fn(h,PANIC),load64(h,SYNTH),channel)==0 }
   mut bool ok=true
   for ch in range(CHANNELS) {
      if ffi.any2(_fn(h,PANIC),load64(h,SYNTH),ch)!=0 { ok=false }
   }
   ok
}

fn pitch_bend(ptr h,int value,int channel=0) bool {
   "14-bit MIDI pitch bend; center is 8192."
   h && _channel(channel) && value>=0 && value<=16383 &&
      ffi.any3(_fn(h,BEND),load64(h,SYNTH),channel,value)==0
}

fn pitch_sensitivity(ptr h,int semitones,int channel=0) bool {
   h && _channel(channel) && _midi(semitones) &&
      ffi.any3(_fn(h,PITCH_SENS),load64(h,SYNTH),channel,semitones)==0
}

fn pressure(ptr h,int value,int channel=0) bool {
   h && _channel(channel) && _midi(value) &&
      ffi.any3(_fn(h,PRESSURE),load64(h,SYNTH),channel,value)==0
}

fn key_pressure(ptr h,int note,int value,int channel=0) bool {
   h && _channel(channel) && _midi(note) && _midi(value) &&
      ffi.any4(_fn(h,KEY_PRESSURE),load64(h,SYNTH),channel,note,value)==0
}

fn cc(ptr h,int controller,int value,int channel=0) bool {
   h && _channel(channel) && _midi(controller) && _midi(value) &&
      ffi.any4(_fn(h,CC),load64(h,SYNTH),channel,controller,value)==0
}

fn render(ptr h,ptr pcm,int frames) bool {
   "Overwrite frames*8 caller-owned bytes with interleaved stereo f32 PCM."
   if !h || !pcm || frames<0 || frames>2147483647 { return false }
   if frames==0 { return true }
   ffi.any8(_fn(h,WRITE_FLOAT),load64(h,SYNTH),frames,pcm,0,2,pcm,1,2)==0
}
