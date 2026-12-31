;; Editor sound asset browser and single-file player. No workstation state.
;; The host owns begin/end_frame and feeds events not consumed by event().
;; Call prepare() between frames (draw also polls), busy() to keep redraws
;; active, and close() on hide/exit to cancel and join both worker owners.
module core.os.render.viewer.apps.editor.player(accepts,create,open,prepare,draw,event,close,busy)
use core
use core.math (min,max,clamp,abs)
use core.os (getcwd,thread_spawn,thread_join)
use core.os.fs as fs
use core.os.path as path
use core.os.atomic as atom
use core.str as str
use core.os.sound.stream as stream
use core.os.sound.source as source
use core.os.sound.mixer as mixer
use core.os.sound.backend.io as device
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

def BROWSER="editor_player_browser"
def DETAIL="editor_player_detail"
def WINDOW_OPTS={"titlebar":false,"resizable":false,"movable":false,"collapsible":false,"closable":false,"pinned":true,"scrollable":true}

fn accepts(str file) bool {
   def ext=str.lower(path.extname(file))
   ext==".wav" || ext==".wave" || ext==".flac" || ext==".mp3" || ext==".mp2" || ext==".mp1" ||
   ext==".ogg" || ext==".oga" || ext==".opus" || ext==".aiff" || ext==".aif" || ext==".aifc" || ext==".au" || ext==".snd"
}

fn _absolute(str base,str file) str {
   path.normalize(path.is_abs(file) ? file : path.join(base,file))
}

fn _cancel(dict job) {
   if job.len>0 { atom.atomic_store(job["stop"],1) }
}

fn _release(dict job) {
   for field in ["stop","done","cursor","seek","gain"] { atom.atomic_free(job.get(field,0)) }
}

fn _join(dict job,any handle) {
   if int(handle)>0 { _=thread_join(handle) }
   _release(job)
}

fn _scan_worker(dict job) {
   defer { atom.atomic_store(job["done"],1) }
   def names=fs.list_dir_checked(job["folder"])
   mut dirs,files=[],[]
   if is_list(names) {
      for name in sort(names) {
         if atom.atomic_load(job["stop"])!=0 { break }
         def full=path.join(job["folder"],name)
         if fs.is_dir(full) { dirs=dirs.append([name,full,true]) }
         elif accepts(name) && fs.is_file(full) { files=files.append([name,full,false]) }
      }
      job["result"]["rows"]=dirs.extend(files)
      job["result"]["ok"]=true
   }
}

fn _start_scan(dict s) {
   if !s.get("scan_pending",false) || s["scan"].len>0 { return }
   s["scan_pending"]=false
   def job={"folder":s["folder"],"stop":atom.atomic_i64(),"done":atom.atomic_i64(),"result":{}}
   if job["stop"] && job["done"] {
      def handle=thread_spawn(_scan_worker,job)
      if int(handle)>0 { s["scan_thread"]=handle s["scan"]=job return }
   }
   _release(job)
   s["scanned"]=true
   s["folder_error"]="Could not start folder scan."
}

fn _filter(dict s) {
   def query=str.lower(str.strip(s["query"]))
   if query=="" { s["filtered"]=s["rows"] s["reveal"]=true return }
   mut rows=[]
   for row in s["rows"] {
      if str.str_contains(str.lower(row[0]),query) { rows=rows.append(row) }
   }
   s["filtered"]=rows
   s["reveal"]=true
}

fn _visit(dict s,str folder,bool refresh=false) bool {
   def target=_absolute(s["folder"],folder)
   if !fs.is_dir(target) { s["folder_error"]="Cannot open folder: "+folder return false }
   if !refresh && target==s["folder"] && s.get("scanned",false) { s["address"]=target return true }
   _cancel(s["scan"])
   s["folder"]=target
   s["address"]=target
   s["folder_error"]=""
   if !refresh { s["rows"]=[] s["filtered"]=[] s["query"]="" }
   s["scanned"]=false
   s["scan_pending"]=true
   s["reveal"]=true
   _start_scan(s)
   true
}

fn _supported(int channels,int rate,int frames) bool {
   frames>0 && channels>=1 && channels<=2 && rate>=8000 && rate<=192000
}

fn _inspect(dict job) dict {
   def st=stream.open(job["file"])
   if !is_dict(st) { return {} }
   defer { _=stream.close(st) }
   ;; Keep the format list attached to the stream dictionary until its
   ;; scalar fields are read; passing the any return of stream.format()
   ;; through another function can mis-lower native list access.
   def fmt=st.get("format",[])
   if !is_list(fmt) || fmt.len<3 { return {} }
   def frames=stream.length(st)
   def channels=fmt.get(0,0)
   def rate=fmt.get(1,0)
   def bits=fmt.get(2,0)
   if !_supported(channels,rate,frames) { return {} }
   ;; Bound the analysis independently from playback. Sequential reads also
   ;; avoid repeatedly rebuilding compressed decoder state at random offsets.
   def int extent=min(frames,min(rate*15,1440000))
   def int count=min(extent,240)
   mut peaks=[]
   mut i=0
   while i<count { peaks=peaks.append(0.0) i+=1 }
   mut pos=0
   while pos<extent {
      if atom.atomic_load(job["stop"])!=0 { return {} }
      def clip=stream.read_range(st,pos,min(32768,extent-pos))
      if !is_list(clip) { return {} }
      def ptr pcm=clip[1].get("ptr",0)
      def int got=int(source.length(clip))
      if !pcm || got<=0 || got>extent-pos { if pcm { free(pcm) } return {} }
      def int sf=source.sample_format(clip)
      def int depth=int(source.source_bits(clip))
      mut frame=0
      while frame<got {
         def int bin=min(count-1,int((pos+frame)*count/extent))
         mut peak=float(peaks[bin])
         for c in range(channels) {
            def v=abs(mixer.sample_at(pcm,frame,c,channels,sf,depth))
            if v>peak { peak=min(1.0,v) }
         }
         peaks[bin]=peak
         frame+=1
      }
      free(pcm)
      pos+=got
   }
   {"channels":channels,"rate":rate,"bits":bits,"frames":frames,"wave_frames":extent,"peaks":peaks}
}

fn _output(dict job) bool {
   def st=stream.open(job["file"])
   if !is_dict(st) { return false }
   defer { _=stream.close(st) }
   def fmt=st.get("format",[])
   if !is_list(fmt) || fmt.len<3 { return false }
   def int frames=stream.length(st)
   def channels=fmt.get(0,0)
   def rate=fmt.get(1,0)
   if !_supported(channels,rate,frames) || channels!=job["channels"] || rate!=job["rate"] || frames!=job["frames"] { return false }
   if atom.atomic_load(job["stop"])!=0 { return true }
   def context=device.connect(device.create())
   if !context { return false }
   defer { _=device.disconnect(context) }
   if device.get_output_device_count(context)<1 { return false }
   def target=device.get_output_device(context,device.get_default_output_device_index(context))
   if !target { return false }
   def out=device.outstream_open(device.outstream_create(target),device.FORMAT_S16LE,rate,channels,nil)
   if !out { return false }
   defer { _=device.outstream_destroy(out) }
   if !device.outstream_start(out) { return false }
   def ptr scratch=malloc(512*channels*2)
   if !scratch { return false }
   defer { free(scratch) }
   mut pos=int(job["first"])
   mut fade_start=pos
   while atom.atomic_load(job["stop"])==0 {
      def int requested=int(atom.atomic_exchange(job["seek"],-1))
      if requested>=0 {
         pos=min(frames,requested)
         fade_start=pos
         atom.atomic_store(job["cursor"],pos)
      }
      if pos>=frames { return true }
      ;; Decode a bounded block and submit small packets so FLAC and other
      ;; range decoders do not repeatedly decode the same source frame.
      def int block=st.get("kind")=="flac" ? 32768 : 4096
      def clip=stream.read_range(st,pos,min(block,frames-pos))
      if !is_list(clip) { return false }
      def ptr pcm=clip[1].get("ptr",0)
      def int got=int(source.length(clip))
      if !pcm || got<=0 || got>min(block,frames-pos) { if pcm { free(pcm) } return false }
      def int sf=source.sample_format(clip),bits=int(source.source_bits(clip))
      mut offset=0
      while offset<got && atom.atomic_load(job["stop"])==0 && atom.atomic_load(job["seek"])<0 {
         def int n=min(512,got-offset)
         def f64 gain=float(atom.atomic_load(job["gain"]))/1000.0
         for f in range(n) {
            def f64 fade=float(min(128,min(pos+f-fade_start,frames-pos-f-1)))/128.0
            for c in range(channels) {
               def f64 v=mixer.sample_at(pcm,offset+f,c,channels,sf,bits)*gain*fade
               def int sample=v==v ? int(clamp(v,-1.0,1.0)*32767.0) : 0
               store16(scratch,sample&65535,(f*channels+c)*2)
            }
         }
         if atom.atomic_load(job["stop"])!=0 { break }
         if !device.outstream_write_frames(out,scratch,n) { free(pcm) return false }
         offset+=n pos+=n
         atom.atomic_store(job["cursor"],pos)
      }
      free(pcm)
   }
   true
}

fn _audio_worker(dict job) {
   defer { atom.atomic_store(job["done"],1) }
   try {
      if job["mode"]=="inspect" { job["result"]["item"]=_inspect(job) }
      else { job["result"]["ok"]=_output(job) }
   } catch _ {
      job["result"]["ok"]=false
   }
}

fn _start_audio(dict s,str mode) bool {
   if s["job"].len>0 || s["file"]=="" { return false }
   def job={"mode":mode,"file":s["file"],"serial":s["serial"],"stop":atom.atomic_i64(),"done":atom.atomic_i64(),"result":{}}
   if mode=="play" {
      def item=s["item"]
      job["frames"]=item["frames"] job["channels"]=item["channels"] job["rate"]=item["rate"]
      job["first"]=s["cursor"]
      job["cursor"]=atom.atomic_i64(int(s["cursor"]))
      job["seek"]=atom.atomic_i64(-1)
      job["gain"]=atom.atomic_i64(int(float(s["gain"])*1000.0))
   }
   if job["stop"] && job["done"] && (mode=="inspect" || (job["cursor"] && job["seek"] && job["gain"])) {
      def handle=thread_spawn(_audio_worker,job)
      if int(handle)>0 { s["job_thread"]=handle s["job"]=job return true }
   }
   _release(job)
   s["error"]="Could not start the audio worker."
   false
}

fn prepare(dict s) {
   def scan=s["scan"]
   if scan.len>0 && atom.atomic_load(scan["done"])!=0 {
      def current=scan["folder"]==s["folder"] && atom.atomic_load(scan["stop"])==0
      _join(scan,s["scan_thread"])
      s["scan"]={} s["scan_thread"]=0
      if current {
         s["scanned"]=true
         if scan["result"].get("ok",false) { s["rows"]=scan["result"]["rows"] _filter(s) }
         else { s["folder_error"]="Cannot read this folder." }
      }
   }
   _start_scan(s)
   def job=s["job"]
   if job.len>0 {
      def same=job["serial"]==s["serial"]
      def stopped=atom.atomic_load(job["stop"])!=0
      if same && !stopped && job["mode"]=="play" && atom.atomic_load(job["seek"])<0 {
         s["cursor"]=atom.atomic_load(job["cursor"])
      }
      if atom.atomic_load(job["done"])!=0 {
         _join(job,s["job_thread"])
         s["job"]={} s["job_thread"]=0
         if same && !stopped {
            if job["mode"]=="inspect" {
               s["item"]=job["result"].get("item",{})
               if s["item"].len==0 { s["error"]="Cannot decode this audio file. Mono or stereo, 8–192 kHz is required." }
            } elif !job["result"].get("ok",false) { s["error"]="Playback failed. Check the audio output and source file." }
         }
      }
   }
   if s.get("inspect_pending",false) && s["job"].len==0 {
      s["inspect_pending"]=false
      _=_start_audio(s,"inspect")
   }
}

fn busy(dict s) bool {
   s["job"].len>0 || s["scan"].len>0 || s.get("scan_pending",false) || s.get("inspect_pending",false)
}

fn create(str root) dict {
   def initial=_absolute(getcwd(),root=="" ? getcwd() : root)
   def folder=fs.is_dir(initial) ? initial : (fs.is_file(initial) ? path.dirname(initial) : getcwd())
   def s={"root":folder,"folder":folder,"address":folder,"rows":[],"filtered":[],"query":"","scan":{},"job":{},
      "scan_thread":0,"job_thread":0,"file":"","item":{},"serial":0,"cursor":0,"gain":0.25,"error":"","folder_error":""}
   _=_visit(s,folder,true)
   if accepts(initial) && fs.is_file(initial) { _=open(s,initial) }
   s
}

fn open(dict s,str file) bool {
   "Queue a sound selection. True means an existing supported filename was accepted; decode status arrives in prepare()."
   mut full=_absolute(getcwd(),file)
   if !fs.is_file(full) { full=_absolute(s["folder"],file) }
   if !accepts(full) || !fs.is_file(full) { return false }
   if full==s["file"] && (s["item"].len>0 || s.get("inspect_pending",false) ||
      (s["job"].len>0 && s["job"]["serial"]==s["serial"] && atom.atomic_load(s["job"]["stop"])==0)) { return true }
   _cancel(s["job"])
   s["serial"]=int(s["serial"])+1
   s["file"]=full s["item"]={} s["cursor"]=0 s["error"]=""
   s["inspect_pending"]=true
   if path.dirname(full)!=s["folder"] { _=_visit(s,path.dirname(full)) }
   prepare(s)
   true
}

fn _playing(dict s) bool {
   def job=s["job"]
   job.len>0 && job["mode"]=="play" && job["serial"]==s["serial"] && atom.atomic_load(job["stop"])==0
}

fn _stop(dict s) {
   if _playing(s) { _cancel(s["job"]) s["cursor"]=0 }
}

fn _toggle(dict s) {
   if _playing(s) { _stop(s) return }
   if s["job"].len>0 || s["item"].len==0 { return }
   if int(s["cursor"])>=int(s["item"]["frames"]) { s["cursor"]=0 }
   s["error"]=""
   _=_start_audio(s,"play")
}

fn _seek(dict s,int frame) {
   def pos=int(clamp(frame,0,int(s["item"].get("frames",0))))
   s["cursor"]=pos
   if _playing(s) { atom.atomic_store(s["job"]["seek"],pos) }
}

fn event(dict s,int typ,any data) bool {
   "Handle player shortcuts; the host sends all other events to GUI."
   if typ!=key.EVENT_KEY_PRESSED || !is_dict(data) || gui.editing_text() || gui.any_popup_open() { return false }
   if int(data.get("mods",data.get("mod",0)))!=0 { return false }
   def k=int(data.get("key",0))
   if k==key.KEY_F5 { _=_visit(s,s["folder"],true) return true }
   if gui.focused_id()=="" && k==key.KEY_SPACE && s["item"].len>0 { _toggle(s) return true }
   false
}

fn close(dict s) {
   "Stop and join all workers; keep the browser and completed item for reopening."
   def scan=s["scan"],job=s["job"]
   _cancel(scan) _cancel(job)
   if scan.len>0 { _join(scan,s["scan_thread"]) }
   if job.len>0 { _join(job,s["job_thread"]) }
   s["scan"]={} s["job"]={} s["scan_thread"]=0 s["job_thread"]=0
   s["scan_pending"]=false s["inspect_pending"]=false s["cursor"]=0
   gui.show_window(BROWSER,false) gui.show_window(DETAIL,false)
}

fn _browser(dict s,f64 x,f64 y,f64 w,f64 h) {
   gui.apply_window_rect(BROWSER,[x,y,w,h])
   gui.show_window(BROWSER,true)
   if !gui.begin_window(BROWSER,"",x,y,w,h,WINDOW_OPTS) { return }
   def z=gui.scale()
   gui.text("Sound assets")
   gui.layout_row([0.0,0.0,0.0],4.0*z)
   if gui.button("up","Parent") { _=_visit(s,path.dirname(s["folder"])) }
   if gui.button("root","Root") { _=_visit(s,s["root"]) }
   if gui.button("refresh","Refresh") { _=_visit(s,s["folder"],true) }
   gui.layout_row([0.0,46.0*z],4.0*z)
   s["address"]=gui.input_text("folder","",s["address"],"Folder path")
   if gui.button("go","Go") { _=_visit(s,s["address"]) }
   def query=gui.input_text("filter","",s["query"],"Filter sound assets")
   if query!=s["query"] { s["query"]=query _filter(s) }
   if s["folder_error"]!="" { gui.text_colored(s["folder_error"],"warn") }
   elif s["scan"].len>0 || s.get("scan_pending",false) { gui.text_colored("Scanning folder…","text_dim") }
   else { gui.text_colored(to_str(s["filtered"].len)+" entries","text_dim") }
   def rows=s["filtered"]
   def rh=float(int(26.0*z+0.5))
   def step=rh+float(int(gui.layout_gap()+0.5))
   def area_h=max(60.0*z,gui.remaining_h())
   gui.set_scroll_area_content_hint("entries",float(rows.len)*step+4.0*z)
   if s.get("reveal",false) { _=gui.scroll_area_ensure_visible("entries",0.0,step,area_h) s["reveal"]=false }
   if gui.begin_scroll_area("entries",0.0,area_h) {
      mut i=max(0,int(gui.scroll_area_scroll_y()/step)-1)
      def end=min(rows.len,i+int(gui.scroll_area_visible_h()/step)+4)
      if i>0 { gui.spacer_px(float(i)*step) }
      if rows.len==0 && s["scan"].len==0 { gui.text_colored("No matching folders or sounds.","text_dim") }
      while i<end {
         def row=rows[i]
         def dir=bool(row[2])
         if gui.selectable("asset:"+row[1],dir ? row[0]+" /" : row[0],row[1]==s["file"],0.0,rh,dir ? "Folder" : "Audio") {
            if dir { _=_visit(s,row[1]) } else { _=open(s,row[1]) }
         }
         i+=1
      }
      if end<rows.len { gui.spacer_px(float(rows.len-end)*step) }
      gui.end_scroll_area()
   }
   gui.end_window()
}

fn _time(int frame,int rate) str {
   str.to_fixed(float(frame)/float(max(1,rate)),1)+" s"
}

fn _detail(dict s,f64 x,f64 y,f64 w,f64 h) {
   gui.apply_window_rect(DETAIL,[x,y,w,h])
   gui.show_window(DETAIL,true)
   if !gui.begin_window(DETAIL,"",x,y,w,h,WINDOW_OPTS) { return }
   def z=gui.scale()
   gui.text(s["file"]=="" ? "Sound player" : path.basename(s["file"]))
   if s["file"]!="" { gui.tooltip(s["file"]) }
   gui.separator()
   def item=s["item"]
   if item.len==0 {
      if s["error"]!="" {
         gui.text_colored(s["error"],"warn")
         if gui.button("retry","Retry") { _=open(s,s["file"]) }
      } elif s["file"]!="" { gui.text_colored("Reading audio and waveform…","text_dim") }
      else { gui.text_colored("Choose a sound from the asset browser.","text_dim") }
      gui.end_window()
      return
   }
   def int frames=int(item["frames"]),rate=int(item["rate"]),extent=int(item["wave_frames"])
   def int cursor=int(s["cursor"])
   def active=_playing(s)
   def channels=item["channels"]==1 ? "Mono" : "Stereo"
   gui.text_colored(channels+"  ·  "+to_str(rate)+" Hz  ·  "+to_str(item["bits"])+"-bit decoded", "text_dim")
   gui.text(_time(cursor,rate)+" / "+_time(frames,rate))
   gui.spacer_px(4.0*z)
   gui.text_colored(extent<frames ? "Waveform · first "+_time(extent,rate) : "Waveform · entire track","text_dim")
   def width=max(1.0,gui.remaining_w()-4.0*z)
   def height=min(170.0*z,max(60.0*z,gui.remaining_h(140.0*z)))
   gui.spacer_px(height)
   def r=gui.last_item_rect()
   def left=float(r[0]),mid=float(r[1])+height*0.5
   def peaks=item["peaks"]
   def step=width/float(max(1,peaks.len))
   def accent=gui.theme_color("accent"),axis=gui.theme_color("border"),passed=gui.theme_color("text")
   gui.paint_rect(left,mid,width,1.0,axis)
   for i in range(peaks.len) {
      def amplitude=max(1.0,float(peaks[i])*height*0.48)
      gui.paint_rect(left+float(i)*step,mid-amplitude,max(0.5,step-1.0),2.0*amplitude,
         float(i)*float(extent)/float(peaks.len)<float(cursor) ? passed : accent)
   }
   def marker=left+width*float(min(cursor,extent))/float(extent)
   if cursor<=extent { gui.paint_rect(marker,mid-height*0.5,1.0,height,passed) }
   gui.spacer_px(4.0*z)
   def old=float(cursor)/float(rate)
   def next=gui.slider_float("position","Position (s)",old,0.0,float(frames)/float(rate))
   if next!=old { _seek(s,int(next*float(rate)+0.5)) }
   def gain=gui.slider_float("volume","Volume",float(s["gain"]),0.0,1.0)
   if gain!=s["gain"] {
      s["gain"]=gain
      if active { atom.atomic_store(s["job"]["gain"],int(gain*1000.0)) }
   }
   gui.layout_row([0.0,0.0],6.0*z)
   gui.begin_disabled(!active && s["job"].len>0)
   if gui.button("play",active ? "Stop" : (s["job"].len>0 ? "Stopping…" : "Play")) { _toggle(s) }
   gui.end_disabled()
   if gui.button("rewind","Rewind") { _seek(s,0) }
   if s["error"]!="" { gui.text_colored(s["error"],"warn") }
   gui.end_window()
}

fn draw(dict s,f64 x,f64 y,f64 w,f64 h) {
   "Draw responsive pinned asset and playback panes inside an active GUI frame."
   if !s.get("scanned",false) && s["scan"].len==0 && !s.get("scan_pending",false) { s["scan_pending"]=true }
   if s["file"]!="" && s["item"].len==0 && s["error"]=="" && s["job"].len==0 { s["inspect_pending"]=true }
   prepare(s)
   if w<=0.0 || h<=0.0 { return }
   def z=gui.scale()
   def gap=6.0*z
   if w>=620.0*z {
      def left=min(420.0*z,max(245.0*z,w*0.36))
      _browser(s,x,y,left,h)
      _detail(s,x+left+gap,y,max(1.0,w-left-gap),h)
   } else {
      def top=min(310.0*z,max(130.0*z,h*0.44))
      _browser(s,x,y,w,max(1.0,min(top,h-gap)))
      _detail(s,x,y+top+gap,w,max(1.0,h-top-gap))
   }
}
