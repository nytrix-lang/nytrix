;; Exercises the build service, exporter and importer on a throwaway project.
;;
;;   ny etc/labs/tests/code/probes/tools/studio_build.ny NY NY-FULL
use core
use core.str as str
use core.os (getcwd,file_write,run_capture)
use core.os.fs as fs
use core.os.io as io
use core.os.path as ospath
use core.math.hash (sha256_hex)
use core.math.parse.data.json (json_decode)
use core.math.parse.data.zlib (decompress_deflate)
use core.comp.tools.project.files as files
use core.os.render.viewer.play.props as props
use core.os.render.viewer.graphics.assets.catalog as catalog
use core.math.parse.3d.gltf.builder as builder
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.model as loader

def list words=files.arguments()

if words.len!=2 { files.fail("usage: studio_build.ny NY NY-FULL") }
def str root=getcwd()

fn _full(str p) str { ospath.is_abs(p) ? p : root+"/"+p }
def str ny=_full(to_str(words[0])),full=_full(to_str(words[1])),tools=root+"/core/comp/tools/project/"

;; The space is deliberate.
mut str work=files.scratch(root+"/build")+"/studio build"
files.make_dirs(work)

fn _ensure(bool good,str what) { if !good { files.fail(what,1) } print("ok  "+what) }

fn _put(str name,str text) { if !is_ok(file_write(work+"/"+name,text)) { files.fail("cannot write "+name,1) } }

fn _tool(str name,list args) dict {
   ;; Runs from inside the project, as a person would.
   run_capture("/bin/sh",["-c","cd \"$1\" && shift && exec \"$@\"","sh",work,ny,"--warn=none",tools+name]+args,nil,false)
}

fn _said(str program) str { str.strip(to_str(run_capture(program,[],nil,false)["stdout"])) }
def str CONFIG="{\"settings\":{\"inputs\":[\"settings.ny\"]},\"app\":{\"source\":\"app.ny\",\"deps\":[\"settings\"],\"lto\":true},\"other\":{\"source\":\"other.ny\"}}"
_put("greeting.ny","module greeting(message)\nfn message() str { \"frame1\" }\n")
_put("app.ny","use core\nuse greeting (message)\nprint(message())\n")
_put("settings.ny",";; settings 1\n")
_put("other.ny","use core\nprint(\"other\")\n")
_put("project.json",CONFIG)
def list service=[work+"/project.json","--compiler",full,"--out",work+"/build"]
mut any server=io.spawn(ny,[ny,"--warn=none",tools+"serve.ny"]+service)

if is_int(server) { files.fail("cannot start the service",1) }
fn _ask(str line) dict {
   _=io.sendline(server,line)
   def str reply=io.recv_line(server)
   print("    "+line+" -> "+str.strip(reply))
   def r=json_decode(reply)
   is_dict(r) ? r : {}
}

fn _expect(str what,str line,str app,str other) {
   def dict t=_ask(line).get("targets",{})
   _ensure(to_str(t.get("app",""))==app && to_str(t.get("other",""))==other,what)
}

fn _refused(str what,str line) { def dict r=_ask(line) _ensure(r.contains("error") && !bool(r.get("ok",true)),what) }
_expect("first build","{}","built","built")
_expect("nothing changed","{}","cached","cached")
_put("settings.ny",";; settings 2\n")
_expect("a declared input changed","{}","built","cached")
_put("greeting.ny","module greeting(message)\nfn message() str { \"imported\" }\n")
_expect("an imported module changed","{}","built","cached")
_ensure(_said(work+"/build/app")=="imported","the new program runs")
_refused("unknown target","{\"targets\":[\"missing\"]}")
_refused("force must be a boolean","{\"force\":\"yes\"}")
_refused("a compiler flag in a request","{\"flags\":[\"-O0\"]}")
_refused("broken JSON","{")
_put("build/app","tampered")
_expect("a tampered program is rebuilt","{\"targets\":[\"app\"]}","built","")
_expect("forced","{\"force\":true}","built","built")
_put("project.json","{\"a\":{\"deps\":[\"a\"]}}")
_refused("a target that needs itself","{}")
_put("project.json","{\"a\":{\"source\":\"../../../core/comp/tools/inspect.ny\"}}")
_refused("a source outside the project","{}")
_put("project.json",CONFIG)
_put("app.ny","fn invalid(\n")
_refused("a syntax error","{}")
_ensure(_said(work+"/build/app")=="imported","the last good program is still there")
_put("app.ny","use core\nprint(\"frame2\")\n")
_expect("fixed again","{\"targets\":[\"app\"]}","built","")
_ensure(_said(work+"/build/app")=="frame2","and runs")
#linux {
   ;; Both entry points depend on one freestanding object via a group.
   ;; Include a diamond to exercise link-input deduplication.
   def str shared="""{"kernel":{"object":true,"source":"shared kernel.ny"},"common":{"deps":["kernel"]},"app":{"source":"first.ny","deps":["common","kernel"]},"other":{"source":"second.ny","deps":["common"]}}"""
   def str call="use core\nextern \"\" { fn scale(i32 x) i32 as \"ny_fn_scale\" }\n"
   _put("first.ny",call+"print(scale(14))\n")
   _put("second.ny",call+"print(scale(7))\n")
   _put("shared kernel.ny","fn scale(i32 x) i32 { return x * 3 }\n")
   _put("project.json",shared)
   def str first="{\"targets\":[\"app\"]}"
   def dict initial=_ask(first).get("targets",{})
   _ensure(initial.get("kernel","")=="built" && initial.get("app","")=="built" && !initial.contains("other"),"selective object and link")
   _ensure(_said(work+"/build/app")=="42","object ABI")
   def dict extra=_ask("{}").get("targets",{})
   _ensure(extra.get("kernel","")=="cached" && extra.get("app","")=="cached" && extra.get("other","")=="built","share object between programs")
   _ensure(_said(work+"/build/other")=="21","second executable uses same object")
   _put("shared kernel.ny","fn scale(i32 x) i32 { return x * 4 }\n")
   _expect("object edit schedules both dependents","{}","built","built")
   _ensure(_said(work+"/build/app")=="56" && _said(work+"/build/other")=="28","updated linked programs")
   _put("build/kernel.o","broken")
   _ensure(_ask("{}").get("targets",{}).get("kernel","")=="built","repair tampered object")
   _put("shared kernel.ny","fn other_symbol(i32 x) i32 { return x }\n")
   _refused("missing link symbol",first)
   _ensure(_said(work+"/build/app")=="56","link failure preserves program")
   _put("shared kernel.ny","fn scale(i32 x) i32 { return x * 4 }\n")
   _ensure(_ask(first).get("ok",false),"recover after failed link")
   _put("project.json","{\"bad\":{\"object\":true}}")
   _refused("object without source","{}")
   _put("project.json",CONFIG)
   _ensure(_ask("{}").get("ok",false),"restore normal targets")
} #endif
_=io.shutdown_send(server)
_ensure(int(unwrap(io.close(server)))==0,"the service ends with its input")
mut dict once=_tool("serve.ny",service+["--once"])
print("    "+str.strip(to_str(once["stdout"])))
_ensure(str.str_contains(to_str(once["stdout"]),"\"app\":\"cached\""),"a new service reuses the last build")
_ensure(int(_tool("serve.ny",[work+"/project.json","--compiler",full,"--out",work,"--once"])["code"])==2,"an occupied output folder is refused")
files.make_dirs(work+"/assets/deep")
def str repeated=str.join(["one two three ","one two three ","one two three ","one two three ","one two three "],"")
_put("assets/test.dat","A"+chr(1)+"B")
_put("assets/deep/long.txt",repeated)

;; Studio project template with a generated model, a glTF dependency
;; whose URI contains escaped Unicode, and an editable Wavefront source.
def asset_root=work+"/assets"
def model_files=["calf.glb","relative-uri.gltf","tile Δ.bin","quad.obj"]
_ensure(builder.write_glb(props.create("Milky"),asset_root+"/calf.glb"),"generated model")
for name in ["relative-uri.gltf","tile Δ.bin"] {
   _put("assets/"+name,files.text(root+"/etc/assets/models/tests/"+name))
}

_put("assets/quad.obj",files.text(root+"/etc/labs/tests/code/probes/ui/fixtures/native/quad.obj"))

fn check_model(str path) {
   def data=loader.load_model_file(path)
   _ensure(data.get("gltf",{}).get("meshes",[]).len>0,"load "+ospath.basename(path))
   gltf.gltf_free_data(data)
}

fn check_catalog(str folder) {
   def index=catalog.gltf_catalog_make([folder])
   _ensure(catalog.gltf_catalog_ensure(index),"scan Studio assets")
   for name in ["calf","relative-uri","quad"] {
      def path=catalog.gltf_catalog_resolve(index,name)
      _ensure(path!="" && ospath.dirname(path)==folder,"resolve "+name)
      check_model(path)
   }
}

check_catalog(asset_root)
def convert=["--name","converted","--","assets/quad.obj"]
def imported=_tool("convert.ny",convert)
_ensure(imported["ok"],"import OBJ "+to_str(imported["stdout"]))
check_model(work+"/build/imports/converted.glb")
_ensure(int(_tool("convert.ny",convert)["code"])==2,"preserve existing import")
def list pack=["app.ny","--name","sample","--target","native","--assets","assets","--build","out","--compiler",full]
mut dict made=_tool("pack.ny",pack)
print("    "+str.strip(to_str(made["stdout"])))
_ensure(bool(made["ok"]),"export")
def str zip=files.text(work+"/out/exports/sample.zip")

;; Walk the index at the end of the archive.
fn _u(int at,int n) int { mut int v=0 for i in range(n) { v+=load8(zip,at+i)<<(8*i) } v }
def dict entries={}
mut int at=_u(zip.len-6,4)
while _u(at,4)==0x02014b50 {
   def int n=_u(at+28,2),local=_u(at+42,4),size=_u(at+20,4),start=local+30+_u(local+26,2)
   def str body=str._substr(zip,start,start+size)
   entries[str._substr(zip,at+46,at+46+n)]={"data":_u(at+10,2)==8 ? decompress_deflate(body,_u(at+24,4)) : body,"mode":_u(at+40,2)}
   at+=46+n
}

_ensure(entries.len==4+model_files.len,"the archive holds the game, all assets and a manifest")
_ensure(to_str(entries.get("native/assets/test.dat",{}).get("data",""))=="A"+chr(1)+"B","a short asset is intact")
_ensure(to_str(entries.get("native/assets/deep/long.txt",{}).get("data",""))==repeated,"a packed asset is intact")
_ensure((int(entries.get("native/game",{}).get("mode",0))&73)==73,"the game may be run")
def dict listed=json_decode(to_str(entries.get("manifest.json",{}).get("data","")))
files.make_dirs(work+"/reopened")
for name in model_files {
   def key="native/assets/"+name
   def body=entries.get(key,{}).get("data","")
   _ensure(body.len>0 && body==files.text(asset_root+"/"+name) && listed.get("sha256",{}).get(key,"")==sha256_hex(body),"export "+name)
   _put("reopened/"+name,body)
}

check_catalog(work+"/reopened")
_ensure(to_str(listed.get("sha256",{}).get("native/game",""))==sha256_hex(entries.get("native/game",{}).get("data","")),"the manifest matches")
_ensure(int(_tool("pack.ny",pack)["code"])==2,"an existing archive is never replaced")
_ensure(int(run_capture("ln",["-s",work+"/app.ny",work+"/assets/link"],nil,false)["code"])==0,"a link among the assets")
for folder in ["assets","../",work,"assets/link","missing"] {
   _ensure(int(_tool("pack.ny",["app.ny","--name","other","--target","native","--assets",folder,"--build","out","--compiler",full])["code"])==2,"assets refused: "+to_str(folder))
}

for model in ["../escape.fbx","assets/link","app.ny","/etc/hosts","missing.usd"] {
   _ensure(int(_tool("convert.ny",["--name","demo","--",model])["code"])==2,"model refused: "+to_str(model))
}

_ensure(!files.taken(work+"/build/imports/demo.glb") && fs.list_dir(work+"/out/exports").len==1,"nothing left behind")
files.tidy()
print("BUILD-EXPORT-OK")
