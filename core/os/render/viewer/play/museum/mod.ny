;; Museum scene generation and loading, shared by Engine and offline tools.
;; Run this module to stream a GLB to stdout; importing it performs no I/O:
;;   ny core/os/render/viewer/play/museum/mod.ny museum:park > Museum.glb
module core.os.render.viewer.play.museum(generate,prepare,load,cache_key,main)
use core
use core.os (exit)
use core.os.sys (sys_write)
use core.os.args as args
use core.os.render.viewer.play.museum.session as session

fn generate(str spec,bool live_ground=false) dict { session.generate(spec,live_ground) }

fn prepare(str spec,bool live_ground=false) dict { session.prepare(spec,live_ground) }

fn load(str spec) dict { session.load(spec) }

fn cache_key(str spec,bool live_ground) str { session.cache_key(spec,live_ground) }

fn main() int {
   def result=generate(args.args().get(1,"museum:park"))
   assert(!result.contains("error"),result.get("error","Museum generation failed"))
   def any blob=result["blob"]
   def ptr data=blob
   mut int offset=0
   while offset<blob.len {
      def int n=unwrap(sys_write(1,data+offset,blob.len-offset))
      assert(n>0,"Museum output stream closed")
      offset+=n
   }
   0
}

#main { exit(main()) }
