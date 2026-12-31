;; Launch the independent Studio process without importing its implementation.
module core.os.render.viewer.apps.editor.daw_link(command, run, launch)
use core
use core.common as common
use core.os (file_exists)
use core.os.path as path
use core.os.process as process
use core.os.thread as thread

fn command(list options=[]) list {
   def binary=common.env_trim("NY_DAW_EXECUTABLE")
   mut list args=[]
   if binary!="" { args=[binary] }
   else {
      def source=path.resolve_repo_asset("core/os/render/viewer/apps/daw/app.ny")
      if !file_exists(source) { return [] }
      def local=path.resolve_repo_asset("build/release/ny")
      args=[file_exists(local) ? local : "ny",source,"--"]
   }
   for option in options { args=args.append(option) }
   args
}

fn _run(list args) int {
   if args.len==0 {
      eprint("DAW launcher not found. Run ny core/os/render/viewer/apps/daw/app.ny or set NY_DAW_EXECUTABLE.")
      return 127
   }
   process.run(to_str(args[0]),args)
}

fn run(list options=[]) int { _run(command(options)) }

fn _child(list args) {
   def code=_run(args)
   if code!=0 { eprint("DAW exited with status "+to_str(code)) }
}

fn launch(str file="") bool {
   ;; No shell and no waiting on the UI thread. The independent app owns its
   ;; project, audio device, renderer and quit confirmation.
   def args=command(file=="" ? [] : [file])
   args.len>0 && thread.thread_launch(_child,own(args))==0
}
