;; A native iteration target for the baked Lab. Rebuild pack.ny for
;; geometry changes, this host for gameplay changes. The path is handed
;; straight to the scene loader, with no second GLB buffer or source walk.
module core.os.render.viewer.play.museum.lab_player(lab_hooks)
use core
use core.os (exit,file_exists)
use core.common as cmn
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.engine.standalone as standalone
use core.os.render.viewer.play.museum.play as play

def str LAB="museum:lab"
mut str _path=""

fn _lab_spec(any spec) any { to_str(spec)==LAB }

fn _lab_startup() any { LAB }

fn _lab_name(any spec) any { "Lab" }

fn _lab_info(any spec) any {
   if to_str(spec)!=LAB { return {} }
   {"playable":true,"practice":true,"lazy":false,"draw_ground":false,
      "entries":["Terrain Entry","Lab Entry"],"backdrop":false,"far":0.0,"frame_shot":true}
}

fn _lab_file(any spec,any ground) any {
   if to_str(spec)!=LAB { return {"error":"This build contains only the Lab"} }
   if !file_exists(_path) { return {"error":"Build the Lab scene first. Missing "+_path} }
   {"name":"Lab","path":_path}
}

fn lab_hooks(str file) dict {
   _path=file
   def dict host=play.world_hooks()
   host["is_scene"]=_lab_spec
   host["title"]=_lab_name
   host["prepare"]=_lab_file
   host["startup"]=_lab_startup
   host["info"]=_lab_info
   host["play"]=true
   host
}

fn _lab_alone() int {
   def str file=cmn.env_trim("NY_LAB_GLB")
   game.register(lab_hooks(file=="" ? "build/museum/lab.glb" : file))
   standalone.run()
}

#main { exit(_lab_alone()) }
