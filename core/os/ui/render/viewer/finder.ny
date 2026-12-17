;; Folder navigation and ranked filename matching for native tools. Rows
;; in quick open carry relative paths. Directory rows cache folded basenames.
module core.os.ui.render.viewer.finder(audio_file,create,scan_folder,accept_folder,visit,travel,refresh,ranked,visible,select_row,selected,change,pin,resolve)
use core
use core.str as str
use core.os.fs as fs
use core.os.path as path
use core.os (getcwd)
use core.os.ui.render.viewer.files.ops as ops

fn _score(str q,str n,str rel) int {
   if q.len==0 { return 0 }
   if n==q { return 0 }
   if str.startswith(n,q) { return 1 }
   if str.str_contains(n,q) { return 2 }
   if str.str_contains(rel,q) { return 3 }
   mut i,k=0,0
   while i<rel.len && k<q.len {
      if load8(q,k)==load8(rel,i) { k+=1 }
      i+=1
   }
   k==q.len ? 4 : -1
}

fn ranked(list rows,str query,int limit) list {
   "Return stable row indices, scoring each candidate once."
   def q=str.lower(str.strip(query))
   mut bins=[[],[],[],[],[]]
   mut i=0
   while i<rows.len && bins[0].len<limit {
      def row=rows[i]
      def k=_score(q,str.lower(row[0]),str.lower(row[2]))
      if k>=0 && bins[k].len<limit { bins[k]=bins[k].append(i) }
      i+=1
   }
   mut result=[]
   for bucket in bins {
      for idx in bucket {
         if result.len>=limit { return result }
         result=result.append(idx)
      }
   }
   result
}

fn resolve(dict s,str spec) str {
   def base=to_str(s.get("dir",getcwd()))
   path.normalize(path.is_abs(spec) ? spec : path.join(base,spec))
}

fn create(str root, bool deferred=false) dict {
   def s={"dir":getcwd(),"address":"","groups":[],"history":[],"cursor":-1,"pins":[],
      "selected":"","query":"","hidden":false,"models":false,"descending":false,"message":""}
   s["deferred"]=deferred
   if deferred { s["dir"]=resolve(s,root) }
   _ = visit(s,deferred ? s.get("dir") : root)
   s
}

fn scan_folder(str folder) list {
   def names=fs.list_dir_checked(folder)
   if !is_list(names) { return [] }
   ;; Cache folded names and type metadata once. Only the viewport is paged.
   mut folders,files=[],[]
   for name in sort(names) {
      def full=path.join(folder,name)
      def is_dir=fs.is_dir(full)
      def folded=str.lower(name)
      def model=str.endswith(folded,".glb") || str.endswith(folded,".gltf")
      def row=[name,full,folded,is_dir,model]
      if is_dir { folders=folders.append(row) } else { files=files.append(row) }
   }
   [folders,files]
}

fn accept_folder(dict s,str next,list groups,int position) bool {
   "Commit a complete snapshot and its history change together. Failed reads keep the previous view."
   s["pending"]={}
   if groups.len!=2 { s["message"]="Cannot read this folder. Check the path and permissions." return false }
   s["dir"]=next s["address"]=next s["groups"]=groups s["defaultRows"]=nil
   s["selected"]="" s["message"]="" s["dirty"]=true s["editing"]=""
   if position>=0 { s["cursor"]=position s["query"]="" return true }
   if position==-2 && s.get("cursor")>=0 { return true }
   def old=s.get("history")
   def cursor=int(s.get("cursor"))
   if cursor>=0 && old.get(cursor)==next { return true }
   mut h=[]
   mut i=cursor>62 ? cursor-62 : 0
   while i<=cursor { h=h.append(old[i]) i+=1 }
   s["history"]=h.append(next)
   s["cursor"]=s.get("history").len-1
   s["query"]=""
   true
}

fn _read(dict s,str folder,int position) bool {
   if !s.get("deferred",false) { return accept_folder(s,folder,scan_folder(folder),position) }
   s["pending"]={"folder":folder,"position":position}
   s["message"]=""
   true
}

fn refresh(dict s) bool { _read(s,to_str(s.get("dir")),-2) }

fn visit(dict s,str spec) bool {
   spec.len>0 && _read(s,resolve(s,spec),-1)
}

fn travel(dict s,int delta) bool {
   def pos=int(s.get("cursor"))+delta
   def h=s.get("history")
   pos>=0 && pos<h.len && _read(s,to_str(h[pos]),pos)
}

fn pin(dict s) {
   def here=s.get("dir")
   def pins=s.get("pins")
   mut result=[]
   for entry in pins { if entry!=here { result=result.append(entry) } }
   if result.len==pins.len { result=result.append(here) }
   s["pins"]=result
}

fn audio_file(str folded) bool {
   "Recognize lower-case audio filenames and workstation projects."
   def ext=path.extname(folded)
   ext==".nydaw" || ext==".ogg" || ext==".flac" || ext==".wav" || ext==".mp3" || ext==".aiff" || ext==".opus"
}

fn visible(dict s,str query,bool models,bool hidden,bool descending) list {
   if !s.get("dirty",true) && s.get("query")==query && s.get("models")==models &&
   s.get("hidden")==hidden && s.get("descending")==descending { return s.get("filtered") }
   s["query"]=query s["models"]=models s["hidden"]=hidden s["descending"]=descending
   def q=str.lower(str.strip(query))
   if q=="" && !hidden && !models && !descending && is_list(s.get("defaultRows")) {
      s["filtered"]=s.get("defaultRows") s["dirty"]=false s["reveal"]=true
      s["selected"]="" s["editing"]=""
      return s.get("filtered")
   }
   mut bins=[[],[],[],[],[]]
   for rows in s.get("groups",[]) {
      mut i=0
      while i<rows.len {
         def row=rows[descending ? rows.len-1-i : i]
         i+=1
         if !hidden && str.startswith(row[0],".") { continue }
         if models && !row[3] && !(s.get("audio",false) ? audio_file(row[2]) : row[4]) { continue }
         def score=_score(q,row[2],row[2])
         if score>=0 { bins[score]=bins[score].append(row) }
      }
   }
   mut result=bins[0]
   mut k=1
   while k<bins.len {
      def list bucket=bins[k]
      for hit in bucket { result=result.append(hit) }
      k+=1
   }
   s["filtered"]=result s["dirty"]=false s["reveal"]=true
   s["selected"]="" s["editing"]=""
   result
}

fn select_row(dict s,int idx) bool {
   def rows=s.get("filtered",[])
   if idx<0 || idx>=rows.len { return false }
   s["selected"]=rows[idx][1] s["index"]=idx s["message"]="" s["editing"]=""
   true
}

fn selected(dict s) list {
   def row=s.get("filtered",[]).get(int(s.get("index",0)),[])
   row.len>1 && row[1]==s.get("selected") ? row : []
}

fn _rename(str src,str dest) bool {
   #linux {
      #if x86_64 || aarch64 { return ops.rename_new(src,dest)==0 } #endif
   } #endif
   ;; Include dangling links in the collision check on hosts without renameat2.
   for name in fs.list_dir(path.dirname(dest)) {
      if name==path.basename(dest) { return false }
   }
   !is_err(fs.rename(src,dest))
}

fn change(dict s,str action,str name) bool {
   if name.len==0 || name=="." || name==".." || str.find(name,"/")>=0 || str.find(name,"\\")>=0 {
      s["message"]="Enter one file or folder name." return false
   }
   def dest=resolve(s,name)
   if action=="folder" {
      if is_err(fs.make_dir(dest)) { s["message"]="Cannot create the folder here." return false }
   } elif action=="rename" {
      def row=selected(s)
      if row.len==0 { return false }
      if !_rename(row[1],dest) { s["message"]="Cannot rename this item. Check the name and permissions." return false }
   } else { return false }
   s["query"]=""
   refresh(s)
}
