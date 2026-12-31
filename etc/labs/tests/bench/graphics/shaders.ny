;; Compiles the engine's live shaders the way the renderer builds them, without
;; starting it. `ny etc/labs/tests/bench/graphics/shaders.ny [shader folder]`
;; prints OK or the compiler's message for each variant; exit 1 on any error.
use core
use core.str as str
use core.os (args, exit, file_read, run_capture)

def list variants=[
   ["lit.frag.glsl","frag",""],
   ["lit.frag.glsl","frag","#define NY_BLOCK_WORLD 1\n"],
   ["lit.vert.glsl","vert",""],
   ["lit.vert.glsl","vert","#define NY_BLOCK_WORLD 1\n"],
   ["meadow.glsl","vert","#define NY_BLOCK_WORLD 1\n#define NY_VERTEX 1\n"],
   ["sky.frag.glsl","frag",""]
]

fn source(str folder,str name) str {
   ;; The text of a shader with its includes in place.
   def text=file_read(folder+"/"+name)
   if !is_ok(text) { print("missing "+folder+"/"+name) exit(1) }
   mut list lines=[]
   for line in str.split(unwrap(text),"\n") {
      if str.startswith(line,"#include \"") { lines=lines.append(source(folder,str.split(line,"\"")[1])) }
      else { lines=lines.append(line) }
   }
   str.join(lines,"\n")
}

def list given=args()
def str folder=given.len>1 ? to_str(given[given.len-1]) : "etc/assets/shaders"
mut int bad=0
for v in variants {
   def str text=str.str_replace(source(folder,v[0]),"#version 450\n","#version 450\n"+to_str(v[2]))
   def dict r=run_capture("glslc",["-fshader-stage="+to_str(v[1]),"--target-env=vulkan1.2","-","-o","/dev/null"],text,false)
   def bool good=int(r.get("code",1))==0
   if !good { bad+=1 }
   print(to_str(v[0])+" "+str.str_replace(to_str(v[2]),"\n"," ")+(good ? "OK" : to_str(r.get("stdout",""))))
}

exit(bad>0 ? 1 : 0)
