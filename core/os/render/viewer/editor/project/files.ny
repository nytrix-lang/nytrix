;; Reconcile open Editor buffers when returning from the Files workspace.
;; A missing source is not proof of a rename. Keep the buffer and guard writes
;; rather than guessing another destination or losing unsaved text.
module core.os.render.viewer.editor.project.files(supported, snapshot, reconcile, save_guard, accept_saved, sync_history)
use core
use core.os.path as path
use core.os.sys as sys
use core.math (min,max)
use core.common as common
use core.str as str
use core.math.hash as digest
use core.math.simd as simd
use core.math.bin as bin
use core.os.render.viewer.editor as ed
use core.os.render.viewer.editor.buffer.session as session

;; The largest editable file allowed by session's configuration. Larger
;; preview sources use metadata only; an unverified writable file is guarded.
def MAX_BYTES = 128 * 1024 * 1024

fn supported() bool {
   #linux {
      #if x86_64 || aarch64 { return true } #endif
   } #endif
   false
}

fn _source(dict b) str {
   def file=to_str(b.get("path",""))
   if file.len>0 { return file }
   ;; A diff/output can mention a source without being a file preview.
   ;; Reloading it from disk would destroy its generated content.
   def kind=to_str(b.get("kind",""))
   if ["image","model","font","audio","video","archive","binary","large-text","dir","file"].contains(kind) {
      return to_str(b.get("source_path",""))
   }
   ""
}

fn _stat(int fd,str file) dict {
   #linux {
      #if x86_64 || aarch64 {
         mut number=332
         #aarch64 { number=291 } #endif
         def ptr info=zalloc(256)
         if !info { return {"state":"unknown"} }
         defer { free(info) }
         ;; Follow path aliases, but never read a special file. Descriptor
         ;; checks below ensure the opened inode is the one we inspected.
         def rc=sys.syscall(number,fd,file,fd==-100 ? 0 : 4096,2047,info)
         if rc==-2 || rc==-20 { return {"state":"missing"} }
         if rc!=0 || (load32(info,0)&963)!=963 { return {"state":"unknown"} }
         def mode=load16(info,28)
         def kind=mode&61440
         if kind!=32768 && kind!=16384 { return {"state":"special"} }
         def identity=to_str(load64_i(info,136))+"/"+to_str(load64_i(info,32))
         def meta=identity+"/"+to_str(mode)+"/"+to_str(load64_i(info,40))+
            "/"+to_str(load64_i(info,96))+"/"+to_str(load32(info,104))+
            "/"+to_str(load64_i(info,112))+"/"+to_str(load32(info,120))
         return {"state":kind==32768 ? "file" : "directory","identity":identity,
            "meta":meta,"size":load64_i(info,40)}
      } #endif
   } #endif
   ;; Fail closed when this host cannot establish a file's identity safely.
   {"state":"unknown"}
}

fn _checksum(str file,dict info) str {
   def int size=int(info.get("size",-1))
   if size<0 || size>MAX_BYTES { return "" }
   ;; O_NONBLOCK | O_CLOEXEC: even a racing substitution with a FIFO
   ;; must not hang the Editor. Validate the descriptor before reading.
   def int fd=__open_raw(file,0x80800,0)
   if fd<0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def opened=_stat(fd,"")
   if opened.get("state")!="file" || opened.get("meta")!=info.get("meta") { return "" }
   def ptr hash=digest.sha256_start()
   if !hash { return "" }
   defer { free(hash) }
   def capacity=262144
   def ptr buf=malloc(capacity+72)
   if !buf { return "" }
   defer { free(buf) }
   mut int total=0
   mut int used=0
   while total<size {
      def room=capacity-used
      def count=size-total<room ? size-total : room
      def int n=__read_fd_raw(fd,ptr_add(buf,used),count)
      if n<=0 { return "" }
      total+=n
      used+=n
      if used==capacity {
         _=simd.sha256_blocks(hash,buf,capacity/64)
         used=0
      }
   }
   if __read_fd_raw(fd,ptr_add(buf,used),1)!=0 || _stat(fd,"").get("meta")!=info.get("meta") ||
      _stat(-100,file).get("meta")!=info.get("meta") { return "" }
   def result=digest.sha256_finish(hash,buf,used,total)
   result.len==32 ? bin.bytes_to_hex(result) : ""
}

fn _stamp(str file,bool readonly=false) dict {
   def info=_stat(-100,file)
   if !readonly && info.get("state")=="file" && int(info.get("size",-1))<=MAX_BYTES {
      def hash=_checksum(file,info)
      if hash.len==0 { return {"state":"unknown"} }
      info["digest"]=hash
   }
   info
}

fn _read_editable(str file,dict stamp) dict {
   ;; Use the same editable bounds as the session reader, but keep the
   ;; descriptor verified and the exact bytes in a managed allocation.
   ;; Do not pass an unverified/truncated/binary source to the text editor.
   def int size=int(stamp.get("size",-1))
   def limit=common.env_int_clamped("NY_EDITOR_MAX_EDIT_BYTES",2*1024*1024,4096,MAX_BYTES)
   if stamp.get("state")!="file" || size<0 || size>limit { return {} }
   def int fd=__open_raw(file,0x80800,0)
   if fd<0 { return {} }
   defer { sys.sys_close_quiet(fd) }
   if _stat(fd,"").get("meta")!=stamp.get("meta") { return {} }
   def any storage=bytes_new_raw(size+1)
   if !storage { return {} }
   def ptr buf=storage
   mut int total=0
   while total<size {
      def int n=__read_fd_raw(fd,ptr_add(buf,total),size-total)
      if n<=0 { return {} }
      total+=n
   }
   if __read_fd_raw(fd,ptr_add(buf,size),1)!=0 || _stat(fd,"").get("meta")!=stamp.get("meta") ||
      _stat(-100,file).get("meta")!=stamp.get("meta") { return {} }
   store8(buf,0,size)
   def raw=init_str(buf,size)
   if digest.sha256_hex(raw)!=stamp.get("digest","") || !str.utf8_valid(raw) { return {} }
   def max_lines=common.env_int_clamped("NY_EDITOR_MAX_EDIT_LINES",50000,1000,1000000)
   mut int lines=1
   mut int bad=0
   mut int i=0
   mut bool cr=false
   while i<size {
      def c=load8(raw,i)
      if c==0 { return {} }
      if i<4096 && c<32 && c!=9 && c!=10 && c!=13 { bad+=1 }
      if c==13 { cr=true }
      if c==10 || (c==13 && (i+1>=size || load8(raw,i+1)!=10)) {
         lines+=1
         if lines>max_lines { return {} }
      }
      i+=1
   }
   if bad>max(8,min(size,4096)/80) { return {} }
   mut text=raw
   if cr {
      ;; Normalize CRLF and lone CR without using the generic replace
      ;; routine's raw allocation/length sidecar on native builds.
      def any normalized=bytes_new_raw(size+1)
      if !normalized { return {} }
      def ptr dst=normalized
      mut int used=0
      i=0
      while i<size {
         def c=load8(raw,i)
         if c==13 {
            store8(dst,10,used)
            if i+1<size && load8(raw,i+1)==10 { i+=1 }
         } else { store8(dst,c,used) }
         used+=1
         i+=1
      }
      store8(dst,0,used)
      text=init_str(dst,used)
   }
   def fresh=ed.buffer(path.basename(file),file,text)
   fresh["kind"]=session.file_kind(file)
   fresh
}

fn _fresh_buffer(str file,dict stamp,bool readonly) dict {
   if readonly && (stamp.get("state")=="directory" ||
      ["image","model","font","audio","video","archive","binary"].contains(session.file_kind(file))) {
      ;; These session classifications generate a metadata preview without
      ;; opening the source as text. Retain the normal preview format.
      return session.read_buffer(file)
   }
   _read_editable(file,stamp)
}

fn _verified(dict stamp,bool readonly=false) bool {
   def state=stamp.get("state","unknown")
   if state=="directory" { return readonly }
   state=="file" && (readonly || to_str(stamp.get("digest","")).len>0)
}

fn _same(dict a,dict b) bool {
   a.get("state") == b.get("state") && a.get("meta","") == b.get("meta","") &&
      a.get("digest","") == b.get("digest","")
}

fn _conflict(str file,str reason) str {
   reason+" ("+path.basename(file)+"). Keep the buffer; use Save As to a different path or reopen the disk file."
}

fn snapshot(dict st) dict {
   "Capture existing file-backed sources at Files entry. Does not change the editor."
   mut result=dict(16)
   for b in st.get("buffers",[]) {
      def file=session.file_identity(_source(b))
      if file.len>0 && !result.contains(file) { result[file]=_stamp(file,bool(b.get("readonly",false))) }
   }
   result
}

fn _remember(dict b,str file,dict stamp) dict {
   b["workspace_path"]=file
   b["workspace_stamp"]=stamp
   b
}

fn _set_conflict(dict b,str file,str reason) dict {
   b["workspace_path"]=file
   b["workspace_conflict"]=_conflict(file,reason)
   b
}

fn _clamp_view(dict b) {
   def lines=b.get("lines",[""])
   def int row=int(max(0,min(max(0,lines.len-1),int(b.get("view_line",0)))))
   if b.contains("view_line") { b["view_line"]=row }
   if b.contains("view_col") { b["view_col"]=ed.char_snap(to_str(lines.get(row,"")),int(b.get("view_col",0))) }
   if b.contains("view_scroll") { b["view_scroll"]=max(0,min(max(0,lines.len-1),int(b.get("view_scroll",0)))) }
}

fn reconcile(dict st,dict before) dict {
   "Compare disk with entry and prior verified stamps; never guess a rename."
   mut buffers=st.get("buffers",[])
   mut bool changed=false
   mut bool active_reload=false
   mut int conflicts=0
   mut int reloaded=0
   mut observed=dict(16)
   mut int i=0
   while i<buffers.len {
      mut b=buffers.get(i,{})
      def file=session.file_identity(_source(b))
      if file.len==0 { i+=1 continue }
      def entry=before.get(file,{})
      if !observed.contains(file) { observed[file]=_stamp(file,bool(b.get("readonly",false))) }
      def now=observed.get(file,{})
      def readonly=bool(b.get("readonly",false))
      def dirty=bool(b.get("dirty",false))
      def prior=b.get("workspace_stamp",{})
      def known=to_str(b.get("workspace_path",""))==file && is_dict(prior) && prior.len>0
      def previous=to_str(b.get("workspace_conflict",""))
      if previous.len>0 {
         ;; Re-entering Files must not bless an unresolved conflict, even
         ;; if the old pathname is later recreated with identical bytes.
         conflicts+=1
      } elif !_verified(now,readonly) || !_verified(entry,readonly) ||
         (known && !_verified(prior,readonly)) {
         def reason=now.get("state")=="missing" ? "File missing or moved" : "Cannot verify source file"
         b=_set_conflict(b,file,reason)
         conflicts+=1
         changed=true
      } else {
         def external=!_same(entry,now) || (known && !_same(prior,now))
         ;; For a first visit, also detect clean text that was stale before
         ;; entering Files. Dirty text has no reliable prior disk baseline.
         def check_clean=!dirty && !readonly && digest.sha256_hex(ed.join_lines(b.get("lines",[""])))!=now.get("digest","")
         if dirty && external {
            b=_set_conflict(b,file,"File changed outside the Editor")
            conflicts+=1
            changed=true
         } elif external || check_clean {
            def fresh=_fresh_buffer(file,now,readonly)
            def after=_stamp(file,readonly)
            if session.file_identity(_source(fresh))!=file || !_verified(after,readonly) || !_same(now,after) ||
               (fresh.get("readonly",false) && fresh.get("kind","")=="file") {
               b=_set_conflict(b,file,"Cannot safely reload changed source")
               conflicts+=1
               changed=true
            } else {
               def different=external || ed.join_lines(b.get("lines",[""]))!=ed.join_lines(fresh.get("lines",[""])) ||
                  b.get("kind","")!=fresh.get("kind","") || readonly!=bool(fresh.get("readonly",false))
               if different {
                  ;; Preserve per-tab view state and other editor metadata.
                  for key in ["name","path","source_path","lines","kind","readonly","dirty"] {
                     if fresh.contains(key) { b[key]=fresh.get(key) }
                     elif b.contains(key) { b=delete(b,key) }
                  }
                  _clamp_view(b)
                  changed=true
                  reloaded+=1
                  if i==int(st.get("active",0)) { active_reload=true }
               }
               b=_remember(b,file,after)
            }
         } else { b=_remember(b,file,now) }
      }
      buffers[i]=b
      i+=1
   }
   st["buffers"]=buffers
   if active_reload {
      st=ed.clamp_cursor(st)
      st["scroll"]=max(0,min(max(0,ed.current_lines(st).len-1),int(st.get("scroll",0))))
      st["sel_active"]=false
      st["drag_select"]=false
      st["extra_cursors"]=[]
      st["multi_selects"]=[]
   }
   def message=conflicts>0 ? to_str(conflicts)+" file conflict(s); original buffers retained. Resolve before saving." :
      reloaded>0 ? "Reloaded "+to_str(reloaded)+" changed file(s)." : ""
   if message.len>0 { st=session.set_status(st,message) }
   {"st":st,"changed":changed,"conflicts":conflicts,"reloaded":reloaded,"message":message}
}

fn save_guard(dict b,str target_path="") str {
   "Return an empty string if this destination is safe relative to the known source. Newly detected conflicts are sticky."
   def source=session.file_identity(_source(b))
   def tracked=to_str(b.get("workspace_path",source))
   def dest=session.file_identity(target_path.len>0 ? target_path : source)
   def conflict=to_str(b.get("workspace_conflict",""))
   if dest.len==0 { return conflict }
   if tracked.len==0 { return conflict }
   mut same=dest==tracked || dest==source
   if !same {
      ;; A different lexical spelling may still alias the tracked file.
      ;; New Save As destinations retain the host's normal overwrite check.
      def target=_stat(-100,dest)
      def original=_stat(-100,tracked)
      def identity=to_str(target.get("identity",""))
      same=identity.len>0 && identity==original.get("identity","")
   }
   if !same { return "" }
   if conflict.len>0 { return conflict }
   def prior=b.get("workspace_stamp",{})
   if !is_dict(prior) || prior.len==0 { return "" }
   def now=_stamp(dest)
   if !_verified(prior) || !_verified(now) || !_same(prior,now) {
      def reason=now.get("state")=="missing" ? "File missing or moved" : "File changed outside the Editor"
      _=_set_conflict(b,tracked,reason)
      return to_str(b.get("workspace_conflict",""))
   }
   ""
}

fn accept_saved(dict b) dict {
   "Call only after an explicitly permitted, successful write to the buffer's current path."
   def file=session.file_identity(_source(b))
   if file.len==0 { return b }
   def stamp=_stamp(file)
   if !_verified(stamp) { return _set_conflict(b,file,"Cannot verify saved file") }
   b["workspace_conflict"]=""
   _remember(b,file,stamp)
}

fn sync_history(dict hist,dict st,bool reset=false) dict {
   "Discard obsolete snapshots after external changes, or rebase guard metadata only."
   if reset {
      hist["undo"]=[]
      hist["redo"]=[]
      return hist
   }
   mut by_path=dict(16)
   for b in st.get("buffers",[]) {
      def file=session.file_identity(_source(b))
      if file.len>0 { by_path[file]=b }
   }
   for stack in ["undo","redo"] {
      for snap in hist.get(stack,[]) {
         mut bs=snap.get("buffers",[])
         mut int i=0
         while i<bs.len {
            mut b=bs.get(i,{})
            def file=session.file_identity(_source(b))
            if file.len>0 {
               def current=by_path.get(file,{})
               if current.len==0 {
                  b=_set_conflict(b,file,"Historical buffer has no verified source")
               } elif current.contains("workspace_stamp") || current.contains("workspace_conflict") {
                  ;; A historical conflict must not be cleared merely by
                  ;; closing/reopening another buffer at the same path.
                  def old_conflict=to_str(b.get("workspace_conflict",""))
                  for key in ["workspace_path","workspace_stamp","workspace_conflict"] {
                     if current.contains(key) { b[key]=current.get(key) }
                     elif b.contains(key) { b=delete(b,key) }
                  }
                  if old_conflict.len>0 && to_str(b.get("workspace_conflict","")).len==0 {
                     b["workspace_conflict"]=old_conflict
                  }
               }
               bs[i]=b
            }
            i+=1
         }
         snap["buffers"]=bs
      }
   }
   hist
}
