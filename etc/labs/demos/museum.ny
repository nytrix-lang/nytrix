;; Stream the same in-memory scene used by Engine to a pipe or a viewer.
use core
use core.os.sys (sys_write)
use core.os.args as args
use core.os.render.viewer.museum.session as museum

def result=museum.generate(args.args().get(1,"museum:park"))
assert(!result.contains("error"),result.get("error","Museum generation failed"))
def any blob=result["blob"]
def ptr data=blob
mut int offset=0
while offset<blob.len {
   def int n=unwrap(sys_write(1,data+offset,blob.len-offset))
   assert(n>0,"Museum output stream closed")
   offset+=n
}
