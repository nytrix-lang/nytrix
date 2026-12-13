;; Callbacks are registered once. No transient event envelopes or list copies.
module core.os.ui.render.framework.layers(create, push, close, dispatch, update, Input, Resize, NewFrameRendered)
use core

def int Input=1
def int Resize=2
def int NewFrameRendered=3

fn create() dict { {"layers":[],"depth":0,"closed":false} }

fn push(dict stack, str name, any on_attach, any on_detach, any on_update, any on_event) bool {
   if stack.get("closed",false) || stack.get("depth")!=0 { return false }
   for layer in stack.get("layers") { if layer[0]==name { return false } }
   if on_attach && !on_attach() { return false }
   stack["layers"]=stack.get("layers").append([name,on_detach,on_update,on_event])
   true
}

fn dispatch(dict stack,int kind,int code,any payload) bool {
   def list items=stack.get("layers")
   mut i=items.len
   def depth=int(stack.get("depth"))
   stack["depth"]=depth+1
   mut handled=false
   while i>0 {
      i-=1
      def handler=items[i][3]
      if handler && handler(kind,code,payload) { handled=true break }
   }
   stack["depth"]=depth
   handled
}

fn update(dict stack,f64 dt) {
   def list items=stack.get("layers")
   def depth=int(stack.get("depth"))
   stack["depth"]=depth+1
   mut i=0
   while i<items.len {
      def tick=items[i][2]
      if tick { tick(dt) }
      i+=1
   }
   stack["depth"]=depth
}

fn close(dict stack) bool {
   if stack.get("closed") || stack.get("depth")!=0 { return false }
   stack["closed"]=true
   def list items=stack.get("layers")
   mut i=items.len
   while i>0 {
      i-=1
      def hook=items[i][1]
      if hook { hook() }
   }
   stack["layers"]=[]
   true
}
