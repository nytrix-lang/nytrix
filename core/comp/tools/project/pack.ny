;; Packs a game into one archive: a native build with its assets, and the
;; WebGL2 host. `./make export-game` is the usual way in.
;;
;;   ny core/comp/tools/project/pack.ny [GAME.ny] [--name NAME] [--target native|web|both]
;;      [--assets DIR]... [--compiler NY-FULL] [--build DIR] [--debug]
;;
;; Paths are relative to the current folder. Writes exports/NAME.zip below the
;; build folder and never replaces an archive.
module core.comp.tools.project.pack(pack)
use core
use core.str as str
use core.checksum (crc32)
use core.os (getcwd,file_write,file_append,IS_WINDOWS)
use core.os.fs as fs
use core.os.path as ospath
use core.math.hash (sha256_hex)
use core.math.parse.data.json (json_try_decode,json_encode)
use core.math.parse.data.zlib (compress_zlib,decompress_deflate)
use core.math.parse.data.archive (zip_entries)
use core.comp.tools.project.files as files

def str MUSEUM="core/os/render/viewer/play/museum/game.ny"
def int MOST_FILE=268435456
def int MOST_TOTAL=536870912
def int MOST_COUNT=16384

fn _folders(list names) list {
   mut list out=[]
   for n in names { out=out.append("etc/assets/"+to_str(n)) }
   out
}

;; Every file below the folders, as sorted project-relative names.
fn _gather(str root,str rel,dict seen,dict sum) {
   for entry in fs.list_dir(root+"/"+rel) {
      def str name=rel+"/"+to_str(entry),why=files.safe(root,name)
      if why!="" { files.fail(why) }
      if fs.is_dir(root+"/"+name) { _gather(root,name,seen,sum) continue }
      def str plain=str.lower(name)
      if seen.contains(plain) { files.fail("overlapping or case-conflicting assets: "+name) }
      def int n=files.size(root+"/"+name)
      sum["bytes"]=int(sum["bytes"])+n
      if n<0 || n>MOST_FILE || int(sum["bytes"])>MOST_TOTAL || seen.len>=MOST_COUNT { files.fail("asset budget exceeded at "+name) }
      seen[plain]=name
   }
}

fn _inventory(str root,list folders) list {
   def dict seen={},sum={"bytes":0}
   for folder in folders {
      def str path=files.project_path(root,to_str(folder))
      if !fs.is_dir(path) { files.fail("asset directory missing: "+to_str(folder)) }
      def str odd=files.odd(path)
      if odd!="" { files.fail("not a regular asset: "+odd) }
      _gather(root,str._substr(path,root.len+1,path.len),seen,sum)
   }
   mut list out=[]
   for k in sorted(seen.keys()) { def str name=seen.get(k,"") out=out.append(name) }
   out
}

;; ZIP, one record per file: header, name, data.
fn _u16(int v) str { chr_byte(v&255)+chr_byte((v>>8)&255) }

fn _u32(int v) str { _u16(v&65535)+_u16((v>>16)&65535) }

fn chr_byte(int v) str {
   def ptr p=malloc(2)
   store8(p,v,0) store8(p,0,1)
   __init_str_raw(p,1)
}

fn _put(str path,str data) { if !is_ok(file_append(path,data)) { files.fail("cannot write "+path) } }

fn _add(str zip,dict state,str name,str data,bool program) {
   def str packed=compress_zlib(data)
   ;; Without the zlib wrapper; stored as it is when packing does not help.
   def bool small=data.len>0 && packed.len-6<data.len
   def str body=small ? str._substr(packed,2,packed.len-4) : data
   mut bool ascii=true
   for i in range(name.len) { if load8(name,i)>127 { ascii=false } }
   def int crc=crc32(data)&0xffffffff
   def str common=_u16(ascii ? 0 : 0x800)+_u16(small ? 8 : 0)+_u16(0)+_u16(33)+_u32(crc)+_u32(body.len)+_u32(data.len)+_u16(name.len)+_u16(0)
   _put(zip,_u32(0x04034b50)+_u16(20)+common+name+body)
   def int mode=program ? 0x81ed : 0x81a4
   state["index"]=state["index"].append(_u32(0x02014b50)+_u16(0x0314)+_u16(20)+common+_u16(0)+_u16(0)+_u16(0)+_u16(0)+_u16(mode)+_u32(int(state["at"]))+name)
   state["parts"]=state["parts"].append({"name":name,"at":int(state["at"])+30+name.len,"n":body.len,"packed":small,"crc":crc,"size":data.len})
   state["at"]=int(state["at"])+30+name.len+body.len
}

fn _close(str zip,dict state) {
   def str index=str.join(state["index"],"")
   def int n=state["index"].len
   _put(zip,index+_u32(0x06054b50)+_u16(0)+_u16(0)+_u16(n)+_u16(n)+_u32(index.len)+_u32(int(state["at"]))+_u16(0))
   ;; Read it back: every entry must unpack to what went in.
   def str all=files.text(zip)
   ;; The lister stops at 512 names.
   if zip_entries(all).get("entries",[]).len!=(n<512 ? n : 512) { files.fail("archive validation failed") }
   for p in state["parts"] {
      def str body=str._substr(all,int(p["at"]),int(p["at"])+int(p["n"]))
      def str back=bool(p["packed"]) ? decompress_deflate(body,int(p["size"])) : body
      if back.len!=int(p["size"]) || (crc32(back)&0xffffffff)!=int(p["crc"]) { files.fail("archive validation failed at "+to_str(p["name"])) }
   }
}

fn _check_web(str dest,str root,list folders) {
   def dict r=json_try_decode(files.text(dest+"/assets.data.json"))
   if !bool(r["ok"]) { files.fail("web build has no asset index") }
   def str blob=files.text(dest+"/assets.data")
   def dict packed={}
   for row in r["value"].get("assets",[]) { packed[to_str(row["path"])]=row }
   for name in _inventory(root,folders) {
      if !packed.contains(name) { files.fail("asset missing from web build: "+to_str(name)) }
      def dict row=packed.get(name,{})
      def int at=int(row["offset"])
      if sha256_hex(str._substr(blob,at,at+int(row["size"])))!=files.digest(root+"/"+to_str(name)) { files.fail("asset changed during web build: "+to_str(name)) }
   }
}

fn pack(str root,str build,str compiler,str source,str name,str target,list given,bool debug) {
   if !files.plain_name(name) { files.fail("use letters, digits, hyphens or underscores for --name") }
   def str game=files.project_path(root,source)
   if !fs.is_file(game) || files.odd(game)!="" || !str.endswith(game,".ny") { files.fail("expected a .ny entry point: "+source) }
   def list folders=given.len>0 ? given : _folders(["models","fonts","themes","shaders","images"])
   def list assets=_inventory(root,folders)
   def str out=build+"/exports"
   if files.is_link(out) { files.fail("exports folder cannot be a symlink") }
   files.make_dirs(out)
   def str archive=out+"/"+name+".zip"
   if files.taken(archive) { files.fail(archive+" exists. Pick another --name") }
   def str stage=files.scratch(out),zip=stage+"/package.zip",exe=IS_WINDOWS ? "game.exe" : "game"
   def dict from={}
   if target!="web" {
      def dict r=files.run([compiler,"--run=none","-O2","-o",stage+"/"+exe,game],600)
      if !bool(r["ok"]) { print(to_str(r["stdout"])) files.fail("native build failed",1) }
      if !files.runnable(stage+"/"+exe) { files.fail("native build produced no executable",1) }
      from["native/"+exe]=stage+"/"+exe
      for a in assets { from["native/"+to_str(a)]=root+"/"+to_str(a) }
   }
   if target!="native" {
      ;; The browser Lab does not read desktop sky textures or native shaders.
      def list web=given.len==0 && source==MUSEUM ? _folders(["models","themes","fonts"]) : folders
      mut list line=IS_WINDOWS ? ["python",root+"/make"] : [root+"/make"]
      if debug { line=line.append("--debug") }
      line=line+["web",game,"--out",stage+"/web","--preload-all"]
      for w in web { line=line+["--assets",to_str(w)] }
      def dict r=files.run(line,1800)
      if !bool(r["ok"]) || !fs.is_file(stage+"/web/app.wasm") { print(to_str(r["stdout"])) files.fail("web build failed",1) }
      _check_web(stage+"/web",root,web)
      for f in _inventory(stage,["web"]) { from[to_str(f)]=stage+"/"+to_str(f) }
   }
   if !is_ok(file_write(zip,"")) { files.fail("cannot write "+zip) }
   def dict state={"index":[],"parts":[],"at":0}
   mut list sums=[]
   for entry in sorted(from.keys()) {
      def str path=from.get(entry,"")
      def str data=files.text(path)
      _add(zip,state,to_str(entry),data,to_str(entry)=="native/"+exe)
      sums=sums.append("    "+json_encode(to_str(entry))+": \""+sha256_hex(data)+"\"")
   }
   _add(zip,state,"manifest.json","{\n  \"source\": "+json_encode(source)+",\n  \"sha256\": {\n"+str.join(sums,",\n")+"\n  }\n}\n",false)
   _close(zip,state)
   if !files.publish(zip,archive) { files.fail(archive+" exists. Pick another --name") }
   def int n=files.size(archive)
   files.tidy()
   print("Exported "+archive+" ("+to_str(n)+" bytes)")
}

fn _last(list values,str or_else) str { values.len>0 ? to_str(values[values.len-1]) : or_else }

fn _main() {
   def list words=files.arguments()
   mut str entry=""
   mut bool rest=false
   mut int at=0
   while at<words.len {
      def str w=to_str(words[at])
      if rest || !str.startswith(w,"-") {
         if entry!="" { files.fail("unexpected argument "+w) }
         entry=w
      } elif w=="--" { rest=true }
      elif w=="--name" || w=="--target" || w=="--assets" || w=="--compiler" || w=="--build" { at+=1 }
      elif w!="--debug" && !str.startswith(w,"--name=") && !str.startswith(w,"--target=") && !str.startswith(w,"--assets=") &&
      !str.startswith(w,"--compiler=") && !str.startswith(w,"--build=") { files.fail("unexpected argument "+w) }
      at+=1
   }
   def str kind=_last(files.option(words,"--target"),"both"),here=getcwd()
   if kind!="native" && kind!="web" && kind!="both" { files.fail("--target is native, web or both") }
   def str where=_last(files.option(words,"--build"),here+"/build")
   pack(here,ospath.is_abs(where) ? where : here+"/"+where,_last(files.option(words,"--compiler"),here+"/build/release/ny-full"),
      entry=="" ? MUSEUM : entry,_last(files.option(words,"--name"),"museum"),kind,files.option(words,"--assets"),files.flag(words,"--debug"))
}

#main { _main() }
