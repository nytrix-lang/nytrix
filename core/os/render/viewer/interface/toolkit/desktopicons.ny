;; Desktop icon and Shared MIME text database lookup. No process launches or
;; per-file content reads: the manager can resolve visible rows by filename.
module core.os.render.viewer.interface.toolkit.desktopicons(data_roots, icon_roots, make_context, mime_type, icon_names, lookup, artwork, clear_cache)
use core
use core.common as common
use core.str as str
use core.os as os
use core.os.path as path
use core.os.fs as fs
use core.math.parse.img.svg as svg
use core.math.parse.img.png as png
use core.math.parse.img.ops as image_ops

mut any _current = nil

fn _unique(list items, str item) list {
   if item=="" { return items }
   for old in items { if old==item { return items } }
   items.append(item)
}

fn _absolute(str value) str {
   path.is_abs(value) ? path.normalize(value) : ""
}

fn data_roots(str home, str user_data, str system_data) list {
   "XDG data directories in precedence order; ignore relative entries."
   mut roots=[]
   def personal=_absolute(user_data)
   if personal!="" { roots=_unique(roots,personal) }
   elif path.is_abs(home) { roots=_unique(roots,path.join(home,".local/share")) }
   def dirs=system_data=="" ? "/usr/local/share:/usr/share" : system_data
   for entry in str.split(dirs,":") { roots=_unique(roots,_absolute(entry)) }
   roots
}

fn icon_roots(str home,list data) list {
   mut roots=[]
   if path.is_abs(home) { roots=_unique(roots,path.join(home,".icons")) }
   for root in data { roots=_unique(roots,path.join(root,"icons")) }
   roots
}

fn _component(str name) bool {
   if name=="" || name=="." || name==".." || path.has_sep(name) { return false }
   for i in range(name.len) {
      def c=load8(name,i)
      if c<32 || c==58 || c==127 { return false }
   }
   true
}

fn _relative_dir(str name) bool {
   if name=="" || path.is_abs(name) { return false }
   for part in str.split(name,"/") { if !_component(part) { return false } }
   true
}

fn _mime_valid(str mime) bool {
   def parts=str.split(mime,"/")
   parts.len==2 && _component(parts[0]) && _component(parts[1])
}

fn _lines(str file) list {
   if !fs.is_file(file) { return [] }
   def result=os.file_read_lines(file)
   if is_ok(result) { return unwrap(result) }
   []
}

fn _ini(str file) dict {
   mut sections={}
   mut section=""
   for line in _lines(file) {
      if str.startswith(line,"#") || str.startswith(line,";") { continue }
      if str.startswith(line,"[") && str.endswith(line,"]") {
         section=str._substr(line,1,line.len-1)
         if !sections.contains(section) { sections[section]={} }
         continue
      }
      def sep=str.find(line,"=")
      if section=="" || sep<1 { continue }
      def key=str.strip(str._substr(line,0,sep))
      def value=str.strip(str._substr(line,sep+1,line.len))
      def values=sections[section]
      values[key]=value
   }
   sections
}

fn _theme_setting(str config,str desktop) str {
   def kde=_ini(path.join(config,"kdeglobals")).get("Icons",{})
   def kde_name=to_str(kde.get("Theme",""))
   if str.str_contains(str.lower(desktop),"kde") && _component(kde_name) { return kde_name }
   for name in ["gtk-4.0/settings.ini","gtk-3.0/settings.ini"] {
      def gtk=_ini(path.join(config,name)).get("Settings",{})
      def value=to_str(gtk.get("gtk-icon-theme-name",""))
      if _component(value) { return value }
   }
   _component(kde_name) ? kde_name : ""
}

fn _configured_theme(str home) str {
   mut roots=[]
   mut personal=_absolute(common.env_trim("XDG_CONFIG_HOME"))
   if personal=="" && path.is_abs(home) { personal=path.join(home,".config") }
   roots=_unique(roots,personal)
   def system=common.env_trim("XDG_CONFIG_DIRS")
   for root in str.split(system=="" ? "/etc/xdg" : system,":") {
      roots=_unique(roots,_absolute(root))
   }
   def desktop=common.env_trim("XDG_CURRENT_DESKTOP")
   for root in roots {
      def theme=_theme_setting(root,desktop)
      if theme!="" { return theme }
   }
   ""
}

fn _wild(str pattern) bool {
   str.str_contains(pattern,"*") || str.str_contains(pattern,"?") || str.str_contains(pattern,"[")
}

fn _better(any candidate,any old) bool {
   !is_list(old) || candidate[1]>old[1] ||
   (candidate[1]==old[1] && candidate[2].len>old[2].len) ||
   (candidate[1]==old[1] && candidate[2].len==old[2].len && candidate[3] && !old[3])
}

fn _record(dict index,str key,list item) {
   def old=index.get(key,nil)
   if _better(item,old) { index[key]=item }
}

fn _read_mime(list roots) dict {
   mut exact=dict(64), suffix=dict(1024), other=[]
   mut aliases=dict(128), generic=dict(128), icons=dict(32), blocked=dict(16)
   for root in roots {
      def dir=path.join(root,"mime")
      mut removed=[]
      mut modern=fs.is_file(path.join(dir,"globs2"))
      def lines=_lines(path.join(dir,modern ? "globs2" : "globs"))
      for line in lines {
         if str.startswith(line,"#") { continue }
         def parts=str.split(line,":")
         if parts.len<(modern ? 3 : 2) { continue }
         def mime=to_str(parts[modern ? 1 : 0])
         def pattern=to_str(parts[modern ? 2 : 1])
         if !_mime_valid(mime) || pattern=="" || blocked.contains(mime) { continue }
         if pattern=="__NOGLOBS__" { removed=removed.append(mime) continue }
         def weight=modern ? str.atoi(parts[0]) : 50
         if weight<=0 || weight>100 || pattern.len>512 { continue }
         def cs=modern && parts.len>3 && str.str_contains(to_str(parts[3]),"cs")
         def key=cs ? pattern : str.lower(pattern)
         def item=[mime,weight,key,cs]
         def prefix=cs ? "s:" : "i:"
         if !_wild(key) { _record(exact,prefix+key,item) }
         elif str.startswith(key,"*.") && !_wild(str._substr(key,1,key.len)) {
            _record(suffix,prefix+str._substr(key,1,key.len),item)
         } else { other=other.append(item) }
      }
      for mime in removed { blocked[mime]=true }
      for name in ["aliases","generic-icons","icons"] {
         def target=name=="aliases" ? aliases : name=="icons" ? icons : generic
         for line in _lines(path.join(dir,name)) {
            if str.startswith(line,"#") { continue }
            def parts=name=="aliases" ? str.split_words(line) : str.split(line,":")
            if parts.len!=2 { continue }
            def key=str.strip(parts[0]), value=str.strip(parts[1])
            if !_mime_valid(key) || target.contains(key) { continue }
            if name=="aliases" ? !_mime_valid(value) : !_component(value) { continue }
            target[key]=value
         }
      }
   }
   {"exact":exact,"suffix":suffix,"other":other,"aliases":aliases,"generic":generic,"icons":icons}
}

;; A bracket expression consumes one byte, including ranges and negation.
;; Return the next pattern position on a match, otherwise -1.
fn _bracket(str pattern,int at,int c) int {
   mut i=at+1
   def neg=i<pattern.len && (load8(pattern,i)==33 || load8(pattern,i)==94)
   if neg { i+=1 }
   mut hit=false
   mut first=true
   while i<pattern.len {
      def lo=load8(pattern,i)
      if lo==93 && !first { return hit!=neg ? i+1 : -1 }
      first=false
      if i+2<pattern.len && load8(pattern,i+1)==45 && load8(pattern,i+2)!=93 {
         def hi=load8(pattern,i+2)
         if lo<=c && c<=hi { hit=true }
         i+=3
      } else {
         if lo==c { hit=true }
         i+=1
      }
   }
   c==91 ? at+1 : -1
}

;; Greedy star backtracking is bounded by the filename length, unlike
;; recursive expansion for every combination of stars in a database glob.
fn _glob(str pattern,str name) bool {
   mut int p=0,n=0,star=-1,retry=0
   while n<name.len {
      if p<pattern.len && load8(pattern,p)==42 {
         star=p
         p+=1
         retry=n
         continue
      }
      mut next=-1
      if p<pattern.len {
         def c=load8(pattern,p)
         if c==91 { next=_bracket(pattern,p,load8(name,n)) }
         elif c==63 || c==load8(name,n) { next=p+1 }
      }
      if next>=0 { p=next n+=1 }
      elif star>=0 { retry+=1 n=retry p=star+1 }
      else { return false }
   }
   while p<pattern.len && load8(pattern,p)==42 { p+=1 }
   p==pattern.len
}

fn _canonical(str mime,dict db) str {
   mut value=mime
   def aliases=db.get("aliases",{})
   for i in range(16) {
      def next=to_str(aliases.get(value,""))
      if next=="" || next==value { break }
      value=next
   }
   value
}

fn _index_match(dict index,str raw,str lower,any best) any {
   def insensitive=index.get("i:"+lower,nil)
   if is_list(insensitive) && _better(insensitive,best) { best=insensitive }
   def sensitive=index.get("s:"+raw,nil)
   if is_list(sensitive) && _better(sensitive,best) { best=sensitive }
   best
}

fn _classify(str leaf,dict db) str {
   def lower=str.lower(leaf)
   mut best=_index_match(db["exact"],leaf,lower,nil)
   if is_list(best) { return _canonical(best[0],db) }
   ;; Suffixes are indexed, including compound suffixes such as .tar.gz.
   for i in range(leaf.len) {
      if load8(leaf,i)==46 {
         best=_index_match(db["suffix"],str._substr(leaf,i,leaf.len),str._substr(lower,i,lower.len),best)
      }
   }
   for item in db["other"] {
      if _better(item,best) && _glob(item[2],item[3] ? leaf : lower) { best=item }
   }
   is_list(best) ? _canonical(best[0],db) : ""
}

fn mime_type(str file,bool directory=false,any context=nil) str {
   "Resolve filename globs (no file-content magic); empty means unknown."
   if directory { return "inode/directory" }
   def ctx=is_dict(context) ? context : _context()
   def leaf=path.basename(file)
   mut cache=ctx["filename_types"]
   if cache.contains(leaf) { return cache[leaf] }
   ;; Visible rows are classified again on each frame. Retain a bounded
   ;; working set without keeping the contents of every visited directory.
   if cache.len>=4096 {
      cache=dict(512)
      ctx["filename_types"]=cache
   }
   def mime=_classify(leaf,ctx["mime"])
   cache[leaf]=mime
   mime
}

fn icon_names(str mime,any context=nil) list {
   "Try the registered icon, MIME-specific icon, and generic type icons."
   if mime=="inode/directory" { return ["folder","inode-directory"] }
   if !_mime_valid(mime) { return [] }
   def ctx=is_dict(context) ? context : _context()
   def db=ctx["mime"]
   def canonical=_canonical(mime,db)
   mut names=[]
   names=_unique(names,to_str(db["icons"].get(canonical,"")))
   names=_unique(names,str.str_replace(canonical,"/","-"))
   names=_unique(names,to_str(db["generic"].get(canonical,"")))
   def major=str.split(canonical,"/")[0]
   names=_unique(names,to_str(major)+"-x-generic")
   names
}

fn _positive(any value,int fallback) int {
   def n=str.atoi(value)
   n>0 && n<=8192 ? n : fallback
}

fn _theme(str name,list roots) dict {
   if !_component(name) { return {} }
   mut sections={}
   for root in roots {
      def file=path.join(path.join(root,name),"index.theme")
      if !fs.is_file(file) { continue }
      sections=_ini(file)
      break
   }
   def header=sections.get("Icon Theme",{})
   mut dirs=[]
   def raw=to_str(header.get("Directories",""))+","+to_str(header.get("ScaledDirectories",""))
   for entry in str.split(raw,",") {
      def dir=str.strip(entry)
      if !_relative_dir(dir) { continue }
      def section=sections.get(dir,{})
      def size=_positive(section.get("Size",""),0)
      if size==0 { continue }
      def scale=_positive(section.get("Scale",""),1)
      if scale>8 { continue }
      def kind=to_str(section.get("Type","Threshold"))
      mut lo=size,hi=size
      if kind=="Scalable" {
         lo=_positive(section.get("MinSize",""),size)
         hi=_positive(section.get("MaxSize",""),size)
      } elif kind=="Threshold" {
         def threshold=max(0,min(8192,str.atoi(section.get("Threshold","2"))))
         lo=max(1,size-threshold)
         hi=size+threshold
      }
      if hi<lo { continue }
      dirs=dirs.append([dir,lo*scale,hi*scale])
   }
   ;; Resolve existing directories once. A missing MIME-specific name must
   ;; not repeatedly normalize or stat all theme roots on each new lookup.
   mut locations=[]
   for root in roots {
      def base=path.join(root,name)
      if !fs.is_dir(base) { continue }
      for item in dirs {
         def dir=path.join(base,item[0])
         if fs.is_dir(dir) { locations=locations.append([dir,item[1],item[2]]) }
      }
   }
   {"name":name,"dirs":locations,"inherits":str.split(to_str(header.get("Inherits","")),",")}
}

fn _visit(str name,list roots,dict seen,list themes) list {
   if !_component(name) || seen.contains(name) || seen.len>=64 { return themes }
   seen[name]=true
   def info=_theme(name,roots)
   themes=themes.append(info)
   for parent in info.get("inherits",[]) {
      def key=str.strip(parent)
      ;; hicolor must be the final inherited fallback, even if a theme lists it.
      if key!="hicolor" { themes=_visit(key,roots,seen,themes) }
   }
   themes
}

fn make_context(list data,list roots,str theme) dict {
   "Snapshot the installed databases and icon theme metadata for a session."
   mut themes=[]
   if theme!="" && str.lower(theme)!="off" && str.lower(theme)!="none" {
      def seen={}
      themes=_visit(theme,roots,seen,[])
      themes=_visit("hicolor",roots,seen,themes)
   }
   mut pixmaps=[]
   if theme!="" && str.lower(theme)!="off" && str.lower(theme)!="none" {
      for root in data { pixmaps=_unique(pixmaps,path.join(root,"pixmaps")) }
   }
   {"mime":_read_mime(data),"themes":themes,"roots":roots,"pixmaps":pixmaps,"paths":dict(128),"filename_types":dict(512)}
}

fn _context() dict {
   if is_dict(_current) { return _current }
   #linux {
      def home=common.env_trim("HOME")
      def data=data_roots(home,common.env_trim("XDG_DATA_HOME"),common.env_trim("XDG_DATA_DIRS"))
      mut theme=common.env_trim("NY_UI_ICON_THEME")
      if theme=="" { theme=_configured_theme(home) }
      if theme=="" {
         theme=str.str_contains(str.lower(common.env_trim("XDG_CURRENT_DESKTOP")),"kde") ? "breeze" : "Adwaita"
      }
      _current=make_context(data,icon_roots(home,data),theme)
   } #else {
      _current=make_context([],[],"")
   } #endif
   _current
}

fn _in_dir(str dir,str name) str {
   for ext in [".png",".svg"] {
      def candidate=dir+"/"+name+to_str(ext)
      if __access(candidate,__tag(0))==0 && fs.is_file(candidate) { return candidate }
   }
   ""
}

fn _in_theme(dict theme,str name,int pixels) str {
   mut found=""
   mut int best=1000000000
   for item in theme["dirs"] {
      def lo=int(item[1]),hi=int(item[2])
      def distance=pixels<lo ? lo-pixels : pixels>hi ? pixels-hi : 0
      if distance>=best { continue }
      def candidate=_in_dir(item[0],name)
      if candidate=="" { continue }
      ;; Exact size/range wins; existing root order breaks equal-distance
      ;; ties, including overrides in a user's icon directory.
      if distance==0 { return candidate }
      found=candidate
      best=distance
   }
   found
}

fn lookup(str name,int pixels,any context=nil) str {
   "Resolve a PNG or SVG at a physical pixel size, including inherited themes."
   if !_component(name) || pixels<1 || pixels>1024 { return "" }
   def ctx=is_dict(context) ? context : _context()
   def cache=ctx["paths"]
   def key=name+"@"+to_str(pixels)
   if cache.contains(key) { return cache[key] }
   mut found=""
   for theme in ctx["themes"] {
      found=_in_theme(theme,name,pixels)
      if found!="" { break }
   }
   if found=="" && ctx["themes"].len>0 {
      for root in ctx["roots"] {
         found=_in_dir(root,name)
         if found!="" { break }
      }
   }
   if found=="" {
      for root in ctx["pixmaps"] {
         found=_in_dir(root,name)
         if found!="" { break }
      }
   }
   cache[key]=found
   found
}

fn _decode(str file,int pixels) any {
   if str.endswith(file,".svg") { return svg.load_path(file,pixels,true) }
   def res=os.file_read(file)
   if !is_ok(res) { return nil }
   def str bytes=unwrap(res)
   ;; Reject unreasonable raster sizes before the decoder allocates pixels.
   if bytes.len<24 || bytes.len>16777216 { return nil }
   mut int w=0,h=0
   for i in range(4) {
      w=w*256+(load8(bytes,16+i)&255)
      h=h*256+(load8(bytes,20+i)&255)
   }
   if w<1 || h<1 || w>2048 || h>2048 { return nil }
   def decoded=png.decode(bytes)
   if !is_dict(decoded) { return nil }
   def edge=max(w,h)
   if edge==pixels { return decoded }
   image_ops.resize(decoded,max(1,int(float(w)*pixels/edge+0.5)),max(1,int(float(h)*pixels/edge+0.5)))
}

fn _visible(any image) bool {
   if !is_dict(image) || int(image.get("channels",0))!=4 { return false }
   def data=image.get("data","")
   if !is_str(data) { return false }
   mut i=3
   while i<data.len {
      if load8(data,i)!=0 { return true }
      i+=4
   }
   false
}

fn artwork(str mime,int pixels,any context=nil) any {
   "Return decoded physical-size artwork, or nil so the caller can use bundled art."
   def ctx=is_dict(context) ? context : _context()
   for name in icon_names(mime,ctx) {
      for candidate in [name,name+"-symbolic"] {
         def file=lookup(candidate,pixels,ctx)
         if file=="" { continue }
         def image=_decode(file,pixels)
         if !_visible(image) { continue }
         image["path"]=file
         return image
      }
   }
   nil
}

fn clear_cache() {
   _current=nil
}
