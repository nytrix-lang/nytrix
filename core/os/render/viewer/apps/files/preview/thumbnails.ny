;; A small shared thumbnail cache for virtualized browser rows.
;; Only visible candidates are scheduled; the existing bounded decoder runs
;; on one background worker. GPU creation/eviction stays on the render owner.
module core.os.render.viewer.apps.files.preview.thumbnails(changed, create, eligible, raster, sprite, prepare, invalidate, close)
use core
use core.str as str
use core.os (ticks)
use core.os.path as path
use core.os.sys as sys
use core.math.parse.img.ops as img
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.apps.files.preview as preview
use core.os.render.viewer.apps.files.preview.cache as source
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.staging as stage

def edge=96
def capacity=96
def check_ns=2000000000
def retry_ns=10000000000
mut dict _eligible_cache = dict(64)

fn create(str cache_root="") dict {
   {"decoder":preview.create(cache_root,true),"entries":dict(128),"next":"","file":"",
      "stamp":"","epoch":0,"jobEpoch":0,"frame":0}
}

fn eligible(str file) bool {
   def hit=_eligible_cache.get(file,nil)
   if hit!=nil { return bool(hit) }
   def ok=[".png",".apng",".jpg",".jpeg",".svg",".webp",".gif",".bmp",".tga",".hdr",".exr",
      ".glb",".gltf",".obj",".ply",".stl",".fbx",".dae",".ttf",".otf"].contains(str.lower(path.extname(file)))
   if _eligible_cache.len < 4096 { _eligible_cache[file]=ok }
   ok
}

fn raster(dict item) dict {
   if !["Image","Model","Font"].contains(item.get("kind","")) { return dict(0) }
   def im=item.get("image",{})
   if !is_dict(im) { return dict(0) }
   def w=int(im.get("width",0)),h=int(im.get("height",0))
   def pixels=im.get("data","")
   if w<=0 || h<=0 || w>32768 || h>32768 || w>16777216/h ||
   int(im.get("channels",0))!=4 || !is_str(pixels) || pixels.len!=w*h*4 { return dict(0) }
   if w<=edge && h<=edge { return {"width":w,"height":h,"channels":4,"data":pixels} }
   def nw=w>=h ? edge : (w*edge+h/2)/h
   def nh=h>=w ? edge : (h*edge+w/2)/w
   def rw=nw<1 ? 1 : nw,rh=nh<1 ? 1 : nh
   def resized=img.resize(im,rw,rh)
   if !is_dict(resized) || resized.get("data","").len!=rw*rh*4 { return dict(0) }
   resized
}

fn _stamp(str file) str {
   ;; Without a safe regular-file identity the row falls back to its icon.
   ;; A portable existence test is not enough to exclude FIFOs and devices.
   if !ops.supported() { return "" }
   ;; O_PATH is common to both supported Linux ABIs. Inspect the inode
   ;; without opening a device or FIFO for I/O; no-follow rejects symlinks
   ;; through source_info's regular-file check.
   def fd=__open_raw(file,stage.read_flags()|0x200000,0)
   if fd<0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   source.source_stamp(fd)
}

fn _drop_texture(dict s,dict entry) {
   def tex=int(entry.get("tex",-1))
   if tex>0 && int(entry.get("backend",-1))==gfx.get_active_backend() {
      ;; Vulkan destroy is immediate; previous submitted frames can still
      ;; sample the texture before the next begin_frame waits on its fence.
      ;; Retire once per prepare batch, only when releasing actual textures.
      if gfx.get_active_backend()==gfx.BACKEND_VK && s.get("retiredFrame",-1)!=s.get("frame") {
         _=vk.wait_idle()
         s["retiredFrame"]=s.get("frame")
      }
      _=gfx.texture_destroy(tex)
   }
   entry["tex"]=-1
   entry["sprite"]=-1
}

fn _remove(dict s,str file) {
   def dict entries=s.get("entries")
   if entries.contains(file) { _drop_texture(s,entries.get(file)) }
   _=entries.remove(file)
}

fn _room(dict s,str file) bool {
   def dict entries=s.get("entries")
   if entries.contains(file) || entries.len<capacity { return true }
   mut oldest=""
   mut age=ticks()+1
   def frame=int(s.get("frame",0))
   def list keys=dict_keys(entries)
   for key in keys {
      def str name=to_str(key)
      def dict entry=entries.get(name,{})
      ;; Do not evict an entry drawn in the last frame to make room for a
      ;; later visible row. A viewport larger than capacity must not churn.
      if int(entry.get("seen",-1))==frame { continue }
      def last=int(entry.get("used",0))
      if last<age { oldest=name age=last }
   }
   if oldest=="" { return false }
   _remove(s,oldest)
   true
}

fn _store(dict s,str file,dict entry) {
   if !_room(s,file) {
      _drop_texture(s,entry)
      return
   }
   def dict entries=s.get("entries")
   if entries.contains(file) { _remove(s,file) }
   entries[file]=entry
}

fn _record(dict s,str stamp,int tex,any sprite,bool shared,int now) dict {
   {"tex":tex,"sprite":sprite,"stamp":stamp,"epoch":s.get("epoch"),"used":now,
      "seen":s.get("frame"),"check":now+check_ns,"retry":now+retry_ns,
      "stale":false,"shared":shared,"backend":gfx.get_active_backend()}
}

fn _upload(dict im) int {
   if im.len==0 { return -1 }
   def backend=gfx.get_active_backend()
   if backend!=gfx.BACKEND_GL && backend!=gfx.BACKEND_VK { return -1 }
   def w=int(im.get("width")),h=int(im.get("height"))
   def before=gfx.texture_count()
   _=gfx.texture_create_rgba(w,h,im.get("data"),37,1,33071,33071,false)
   ;; The generic recovery path can fall back to another texture ID when
   ;; allocation fails. Vulkan resets its last-created ID before upload;
   ;; GL's live count increases only for a newly allocated texture.
   if backend==gfx.BACKEND_GL && gfx.texture_count()<=before { return -1 }
   def tex=gfx.texture_last_created_id()
   if tex<=0 { return -1 }
   if gfx.texture_size(tex)!=[w,h] {
      _=gfx.texture_destroy(tex)
      return -1
   }
   tex
}

fn changed(dict watched,str skip="") bool {
   for file in dict_keys(watched) {
      if file!=skip && _stamp(file)!=watched.get(file) { return true }
   }
   false
}

fn _retire_stale(dict s) {
   def dict entries=s.get("entries")
   def list keys=dict_keys(entries)
   for key in keys {
      def dict entry=entries.get(to_str(key),{})
      if bool(entry.get("stale",false)) && int(entry.get("tex",-1))>0 {
         _drop_texture(s,entry)
      }
   }
}

fn sprite(dict s,str file) any {
   if !ops.supported() || !eligible(file) { return -1 }
   def now=ticks()
   def entry=s.get("entries").get(file,{})
   if entry.len>0 {
      entry["used"]=now
      entry["seen"]=s.get("frame")
      if !entry.get("stale",false) {
         ;; A changed source can invalidate a standards cache entry within
         ;; the same second. Never return the old row once we detect it.
         if int(entry.get("epoch",-1))!=int(s.get("epoch",0)) ||
         int(entry.get("backend",-1))!=gfx.get_active_backend() {
            entry["stale"]=true
         } elif now>=int(entry.get("check",0)) {
            def stamp=_stamp(file)
            entry["check"]=now+check_ns
            if stamp!=entry.get("stamp") || changed(entry.get("watched",{}),file) { entry["stale"]=true }
            elif int(entry.get("tex",-1))>0 {
               def spr=entry.get("sprite",{})
               if gfx.texture_size(int(entry.get("tex")))!=[int(spr.get("width",0)),int(spr.get("height",0))] {
                  ;; The renderer may have discarded this texture already.
                  entry["tex"]=-1
                  entry["sprite"]=-1
                  entry["stale"]=true
               }
            }
         }
         if !entry.get("stale",false) {
            if now>=int(entry.get("retry",0)) && int(entry.get("tex",-1))<=0 {
               entry["stale"]=true
            } else { return entry.get("sprite",-1) }
         }
      }
   }
   if s.get("next","")=="" && s.get("file","")!=file { s["next"]=file }
   -1
}

fn prepare(dict s,bool visible=true) {
   def decoder=s.get("decoder")
   def file=to_str(s.get("file",""))
   ;; This runs at the frame boundary, so no already-queued GUI draw can
   ;; reference an evicted texture. sprite() only marks entries stale.
   _retire_stale(s)
   if file!="" {
      if !visible || int(s.get("jobEpoch"))!=int(s.get("epoch")) {
         preview.cancel(decoder)
         s["jobEpoch"]=-1
      }
      def item=preview.poll(decoder)
      if !decoder.get("thread",0) {
         if visible && int(s.get("jobEpoch"))==int(s.get("epoch")) && _room(s,file) {
            def stamp=to_str(s.get("stamp"))
            def now=ticks()
            if stamp==_stamp(file) {
               def im=raster(item)
               def tex=_upload(im)
               def ref=tex>0 ? {"tex":tex,"thumbnail":true,"desktop":true,"width":im.get("width"),"height":im.get("height")} : -1
               def record=_record(s,stamp,tex,ref,bool(decoder.get("thumbnail_hit",false)),now)
               record["watched"]=decoder.get("watched",{})
               _store(s,file,record)
            } else {
               ;; We observed a change during the worker's lifetime. Even
               ;; for a previously cold row, don't retry with an external
               ;; thumbnail that might match only the same mtime second.
               def entry=_record(s,stamp,-1,-1,false,now)
               entry["stale"]=true
               _store(s,file,entry)
            }
         }
         preview.cancel(decoder)
         ;; Don't retain full-size decoded images/geometry for small rows.
         decoder["cache"]=[]
         s["file"]=""
      }
   }
   def next=to_str(s.get("next",""))
   s["next"]=""
   if !visible || s.get("file","")!="" || next=="" || !_room(s,next) {
      s["frame"]=int(s.get("frame",0))+1
      return
   }
   def stamp=_stamp(next)
   if stamp=="" {
      def now=ticks()
      _store(s,next,_record(s,"",-1,-1,false,now))
      s["frame"]=int(s.get("frame",0))+1
      return
   }
   s["file"]=next
   s["stamp"]=stamp
   s["jobEpoch"]=s.get("epoch")
   ;; Cold rows can consume shared PNGs. For a known invalidated or changed
   ;; row the full private decoder validates source bytes and dependencies,
   ;; then republishes a fresh thumbnail even within a single mtime tick.
   def prior=s.get("entries").get(next,{})
   decoder["thumbnail_only"]=!prior.get("stale",false)
   preview.request(decoder,next)
   s["frame"]=int(s.get("frame",0))+1
}

fn invalidate(dict s) {
   s["epoch"]=int(s.get("epoch",0))+1
   s["next"]=""
   if s.get("file","")!="" { preview.cancel(s.get("decoder")) }
   def dict entries=s.get("entries")
   def list keys=dict_keys(entries)
   for file in keys {
      def dict entry=entries.get(to_str(file),{})
      entry["stale"]=true
   }
}

fn close(dict s) {
   preview.close(s.get("decoder"))
   s["retiredFrame"]=-1
   def dict entries=s.get("entries")
   def list keys=dict_keys(entries)
   for file in keys { _remove(s,to_str(file)) }
   s["next"]=""
   s["file"]=""
}
