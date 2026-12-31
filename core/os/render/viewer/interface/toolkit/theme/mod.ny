;; The installed version-1 JSON assets are the source of catalog palettes.
;; Load one validated snapshot at startup; callers receive independent copies.
module core.os.render.viewer.interface.toolkit.theme(default_name,names,index,palette,light_canvas,axis_color,syntax_palette,preferred,remember,catalog,resolve,document,decode)
use core
use core.common as common
use core.os (file_read,file_write)
use core.os.fs as fs
use core.os.path as path
use core.str as str
use core.math.parse.data.json as json

def _parts=["bg_canvas","window","header","surface","popup","surface_hover","surface_active","press","text","text_dim","text_faint","accent","ok","warn","danger","border"]
def _syntax=["cyan","keyword","type","string","number","func","operator","preproc","property","param","diag_info","match"]

fn _valid_color(any value) bool {
   if !is_list(value) || value.len!=4 { return false }
   for channel in value {
      if !is_int(channel) && !is_float(channel) { return false }
      def c=float(channel)
      if !(c>=0.0 && c<=1.0) { return false }
   }
   true
}

fn _valid_states(any states) bool {
   if !is_dict(states) { return false }
   for component in states.keys() {
      if component!="button" { return false }
      def buttons=states.get(component,nil)
      if !is_dict(buttons) { return false }
      for state in buttons.keys() {
         if !["active","hovered","pressed","disabled"].contains(state) { return false }
         def style=buttons.get(state,nil)
         if !is_dict(style) { return false }
         for key in style.keys() {
            if !["background","border","text"].contains(key) || !_valid_color(style.get(key,nil)) { return false }
         }
      }
   }
   true
}

fn _valid_syntax(any colors) bool {
   if !is_dict(colors) { return false }
   for key in colors.keys() {
      if !_syntax.contains(key) || !_valid_color(colors.get(key,nil)) { return false }
   }
   true
}

fn _valid_name(any value) bool {
   is_str(value) && value.len>0 && value.len<=128 && str.strip(value)==value
}

fn _normalized(any raw) dict {
   if !is_dict(raw) || raw.get("format","")!="nytrix-ui-theme" || raw.get("version",0)!=1 { return {} }
   def name=raw.get("name","")
   if !_valid_name(name) { return {} }
   def colors=raw.get("parts",nil)
   if !is_dict(colors) { return {} }
   for role in _parts {
      if role=="bg_canvas" && !colors.contains(role) { continue }
      if !_valid_color(colors.get(role,nil)) { return {} }
   }
   for role in colors.keys() { if !_parts.contains(role) { return {} } }
   def states=raw.get("states",{})
   if !_valid_states(states) { return {} }
   def syntax=raw.get("syntax",{})
   if !_valid_syntax(syntax) { return {} }
   ;; Older version-1 files lack the explicit canvas. Match their original
   ;; loading behavior and keep metadata independent of custom-file state.
   def out=clone(colors)
   if !out.contains("bg_canvas") { out["bg_canvas"]=clone(out.get("window")) }
   {"format":"nytrix-ui-theme","version":1,"name":name,"parts":out,"states":states,"syntax":syntax}
}

fn decode(str source) dict {
   "Validates and resolves a custom version-1 JSON theme; invalid input returns an empty dict."
   def parsed=json.json_try_decode_bounded(source,12)
   if !parsed.get("ok",false) { return {} }
   _normalized(parsed.get("value",nil))
}

fn _copy(any value) any {
   ;; core.clone is shallow; never lend mutable nested colors or metadata
   ;; from the catalog to the GUI or to custom-theme editors.
   if is_list(value) {
      mut out=list(value.len)
      for entry in value { out=out.append(_copy(entry)) }
      return out
   }
   if is_dict(value) {
      def out=dict(value.len)
      for key in value.keys() { out[key]=_copy(value.get(key)) }
      return out
   }
   value
}

fn _key(str name) str { str.lower(str.strip(name)) }

fn _slug(str name) bool {
   if name.len==0 || name.len>128 { return false }
   for i in range(name.len) {
      def c=load8(name,i)
      if !((c>=97 && c<=122) || (c>=48 && c<=57) || c==45) { return false }
   }
   load8(name,0)!=45 && load8(name,name.len-1)!=45
}

fn _metadata(dict source,str id,str kind="") dict {
   def label=source.get("label",id)
   def aliases=source.get("aliases",[])
   if !_valid_name(label) || !is_list(aliases) || aliases.len>32 { return {} }
   for alias in aliases { if !_valid_name(alias) { return {} } }
   {"id":id,"name":id,"label":label,"aliases":clone(aliases),"kind":kind}
}

fn _bind(dict aliases,dict metadata) bool {
   def id=to_str(metadata.get("id",""))
   def primary=_key(id)
   if aliases.contains(primary) { return false }
   aliases[primary]=id
   for value in metadata.get("aliases",[]) {
      def key=_key(to_str(value))
      if aliases.contains(key) && aliases.get(key)!=id { return false }
      aliases[key]=id
   }
   true
}

fn _parent(dict raw,str id) dict {
   if !_slug(id) || raw.get("name","")!=id { return {} }
   def doc=_normalized(raw)
   if doc.len==0 || doc.get("syntax",{}).len!=_syntax.len { return {} }
   def meta=_metadata(raw,id)
   if meta.len==0 { return {} }
   def variants=raw.get("variants",{})
   if !is_dict(variants) || variants.len>16 { return {} }
   mut children=[]
   mut choices=[doc]
   ;; Explicit named variants are actual stored palettes, not a generic
   ;; color transform. Sort keys deterministically for the nested picker.
   def keys=variants.keys()
   sort(keys)
   for raw_kind in keys {
      def kind=to_str(raw_kind)
      if !_slug(kind) { return {} }
      def child=variants.get(raw_kind,nil)
      if !is_dict(child) { return {} }
      def child_id=id+"-"+kind
      if child.get("name","")!=child_id { return {} }
      def merged=clone(child)
      merged["format"]="nytrix-ui-theme"
      merged["version"]=1
      def resolved=_normalized(merged)
      if resolved.len==0 || resolved.get("syntax",{}).len!=_syntax.len { return {} }
      def child_meta=_metadata(child,child_id,kind)
      if child_meta.len==0 { return {} }
      child_meta["parent"]=id
      children=children.append(child_meta)
      choices=choices.append(resolved)
   }
   meta["variants"]=children
   def order=raw.get("order",1000)
   if !is_int(order) || order<0 || order>1000 { return {} }
   {"order":order,"meta":meta,"documents":choices}
}

fn _read_parent(str dir,str file) dict {
   if !str.endswith(file,".json") { return {} }
   def id=str._substr(file,0,file.len-5)
   if !_slug(id) { return {} }
   def source=path.join(dir,file)
   if !fs.is_file(source) { return {} }
   def data=file_read(source)
   if !is_ok(data) { return {} }
   def str text=unwrap(data)
   if text.len==0 || text.len>262144 { return {} }
   def parsed=json.json_try_decode_bounded(text,12)
   if !parsed.get("ok",false) || !is_dict(parsed.get("value",nil)) { return {} }
   _parent(parsed.get("value"),id)
}

fn _load_catalog() dict {
   def dir=path.resolve_repo_asset("etc/assets/themes")
   def files=fs.list_dir(dir)
   sort(files)
   mut pending=[]
   for file in files {
      def parent=_read_parent(dir,to_str(file))
      if parent.len>0 { pending=pending.append(parent) }
   }
   mut metadata=[]
   mut ids=[]
   def documents=dict(32)
   def indices=dict(32)
   mut aliases=dict(64)
   ;; Stable asset-defined order, then filename; no palette names or colors
   ;; are duplicated in a code-side registry.
   while pending.len>0 {
      mut best=-1
      mut order=1001
      for i in range(pending.len) {
         def candidate=pending.get(i,{})
         if int(candidate.get("order",1001))<order { best=i order=int(candidate.get("order")) }
      }
      if best<0 { break }
      def parent=pending.get(best,{})
      mut rest=[]
      for i in range(pending.len) {
         if i!=best { rest=rest.append(pending.get(i)) }
      }
      pending=rest
      def meta=parent.get("meta",{})
      ;; Validate all names before publishing a parent and its variants.
      def trial=clone(aliases)
      if !_bind(trial,meta) { continue }
      mut valid=true
      for child in meta.get("variants",[]) {
         if !_bind(trial,child) { valid=false break }
      }
      if !valid { continue }
      aliases=trial
      metadata=metadata.append(meta)
      for doc in parent.get("documents",[]) {
         def id=to_str(doc.get("name",""))
         indices[id]=ids.len
         ids=ids.append(id)
         documents[id]=doc
      }
   }
   {"parents":metadata,"names":ids,"documents":documents,"aliases":aliases,"indices":indices}
}

mut dict _registry={}

fn _snapshot() dict {
   if _registry.len==0 { _registry=_load_catalog() }
   _registry
}

fn names() list {
   "Returns canonical theme IDs in catalog order."
   def snapshot=_snapshot()
   clone(snapshot.get("names",[]))
}

fn default_name() str { "dark" }

fn resolve(str name) str {
   "Resolves a canonical theme ID or a legacy alias."
   _snapshot().get("aliases",{}).get(_key(name),"")
}

fn index(str name) int {
   _snapshot().get("indices",{}).get(resolve(name),-1)
}

fn catalog() list {
   "Returns parent theme metadata with nested selectable variant metadata."
   _copy(_snapshot().get("parents",[]))
}

fn document(str name) dict {
   "Returns an independent resolved version-1 theme, including states and syntax."
   _copy(_snapshot().get("documents",{}).get(resolve(name),{}))
}

fn palette(str name) dict {
   "Returns the independent flat semantic color parts for a catalog theme."
   document(name).get("parts",{})
}

fn _rgb(int value) list {
   [float((value>>16)&255)/255.0,float((value>>8)&255)/255.0,float(value&255)/255.0,1.0]
}

fn light_canvas(list canvas) bool {
   "Use all three sRGB channels so an imported canvas need not be neutral."
   float(canvas.get(0,0.0))*0.2126 + float(canvas.get(1,0.0))*0.7152 + float(canvas.get(2,0.0))*0.0722 >= 0.5
}

fn axis_color(int axis,bool light,f64 alpha=1.0) list {
   "Conventional X, Y and Z hues with a light-surface contrast variant."
   def int rgb=light ? (axis==0 ? 0x9a2734 : (axis==1 ? 0x176329 : 0x1b53a8)) :
   (axis==0 ? 0xff615b : (axis==1 ? 0x71dc71 : 0x77a5ff))
   def list color=_rgb(rgb)
   color[3]=alpha
   color
}

fn syntax_palette(list canvas,str name="") dict {
   "Resolve the selected syntax and diagnostic roles; unknown custom themes use a contrast-aware asset fallback."
   def doc=document(name)
   if doc.len>0 { return doc.get("syntax",{}) }
   document(light_canvas(canvas) ? "light" : "dark").get("syntax",{})
}

fn preferred(str fallback="") str {
   def forced=resolve(common.env_trim("NY_UI_THEME"))
   if forced!="" { return forced }
   match file_read(path.config_dir()+"/nytrix/ui-theme.txt") {
      ok(data) -> {
         def name=resolve(str.strip(to_str(data)))
         if name!="" { return name }
      }
      err(_) -> {}
   }
   def name=resolve(fallback)
   name!="" ? name : default_name()
}

fn _ensure_dir(str dir) bool {
   if fs.is_dir(dir) { return true }
   def parent = path.dirname(dir)
   if parent == dir || !_ensure_dir(parent) { return false }
   _ = fs.make_dir(dir)
   fs.is_dir(dir)
}

fn remember(str name) bool {
   def canonical=resolve(name)
   if canonical=="" { return false }
   def dir=path.config_dir()+"/nytrix"
   if !_ensure_dir(dir) { return false }
   match file_write(dir+"/ui-theme.txt",canonical) {
      ok(_) -> true
      err(_) -> false
   }
}
