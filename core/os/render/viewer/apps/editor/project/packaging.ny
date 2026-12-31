;; One job per project panel. Workers never write to the live UI state.
module core.os.render.viewer.apps.editor.project.packaging(draw_export,arguments,draw_analysis,analyzer,run_job)
use core
use core.os (run_capture,file_read,file_exists)
use core.os.thread as thread
use core.str as str
use core.os.render.viewer.base.shared.sessionfile as files
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.tweak as tweak

mut str _entry="core/os/render/viewer/play/museum/game.ny"
mut str _model=""
mut str _binary=""
mut str _symbol=""
mut int _page=0
mut int _offset=0
mut list _jobs=[{},{}]

fn arguments(str source,str name) list {
   ["./make","export-game","--name",name,"--",source]
}

fn analyzer(str file,str symbol,str page) list {
   ["build/release/ny-full","--run=jit","--warn=none","-O1","etc/labs/tools/inspect.ny","--",file,symbol,page]
}

fn run_job(list job) {
   def result=run_capture(job[0],[],nil,false)
   def str output=to_str(result.get("stdout",""))
   def str note=result.get("ok",false) ? (job[2]=="" ? output : "Saved "+job[2]) :
   "Failed ("+to_str(result.get("code",127))+") "+output[max(0,output.len-800):output.len]
   _=files.write_text(job[1],note)
}

fn _begin(int i,list args,str source,str dest) {
   def report="build/studio/jobs/"+to_str(ticks())+".txt"
   def job={}
   if !file_exists("./make") { job["note"]="Open Studio from the Nytrix repository." }
   elif source=="" || !file_exists(source) { job["note"]="Choose an existing file." }
   elif !files.write_text(report,"") { job["note"]="Cannot write the job report." }
   elif thread.thread_launch(run_job,own([args,report,dest]))==0 {
      job["pending"]=report job["note"]="Working…" job["dest"]=dest
   } else { job["note"]="Could not start the worker." }
   _jobs[i]=own(job)
}

fn _busy(int i) bool {
   def job=_jobs[i],report=job.get("pending","")
   if report=="" { return false }
   if ticks()>=job.get("poll",0) {
      job["poll"]=ticks()+500000000
      match file_read(report) {
         ok(note) -> {
            if note!="" {
               job["note"]=own(note)
               job["pending"]=""
               job["lines"]=own(str.split(note,"\n"))
               return false
            }
         }
         err(_) -> {}
      }
   }
   true
}

fn draw_export() str {
   def busy=_busy(0)
   gui.begin_disabled(busy)
   if gui.collapsing_header("project_export","Export Game",false) {
      tweak.note("Build a saved Ny entry point with the bundled game assets for this computer and WebGL2.")
      _entry=own(gui.input_text("export_entry","",_entry,"Project-relative .ny file"))
      if gui.button("export_build","Export Game") && !busy {
         def name="game-"+to_str(ticks())
         _begin(0,arguments(_entry,name),_entry,"build/exports/"+name+".zip")
      }
   }
   if gui.collapsing_header("project_import","Import Model",false) {
      tweak.note("Trusted project files only. FBX, DAE, OBJ, STL and PLY convert natively in Ny. USD requires Blender.")
      _model=own(gui.input_text("import_entry","",_model,"Project-relative model"))
      if gui.button("import_model","Convert to GLB") && !busy {
         def name="model-"+to_str(ticks())
         _begin(0,["build/release/ny","--warn=none","core/comp/tools/project/convert.ny","--name",name,"--",_model],_model,"build/imports/"+name+".glb")
      }
   }
   gui.end_disabled()
   def job=_jobs[0],note=job.get("note",""),dest=job.get("dest","")
   if note!="" { tweak.note(note) }
   if str.endswith(dest,".glb") && note=="Saved "+dest && gui.button("import_open","Open converted model") { return "load "+dest }
   ""
}

fn draw_analysis() {
   def pages=["Code","Symbols","Strings","Types","CFG","Lift","Xrefs","Emulate","Branch","SMT"]
   tweak.note("Inspect a trusted local binary. Choose a function name or leave it blank for the entry point.")
   _binary=own(gui.input_text("wb_path","",_binary,"Binary path"))
   _symbol=own(gui.input_text("wb_symbol","",_symbol,"Function"))
   def pick=tweak.button_row("wb_page",pages,_page,66.0)
   if pick>=0 { _page=pick }
   def busy=_busy(1)
   gui.begin_disabled(busy)
   if gui.button("wb_run","Analyze · "+pages[_page]) && !busy {
      _offset=0
      _begin(1,analyzer(_binary,_symbol,pages[_page]),_binary,"")
   }
   gui.end_disabled()
   def rows=_jobs[1].get("lines",[])
   if rows.len==0 { tweak.note(_jobs[1].get("note","")) return }
   if rows.len>12 {
      def turn=tweak.button_row("wb_scroll",["Previous","Next"],-1,70.0)
      if turn==0 { _offset=max(0,_offset-12) }
      if turn==1 && _offset+12<rows.len { _offset+=12 }
      gui.text_colored(to_str(_offset+1)+" – "+to_str(min(_offset+12,rows.len))+"  /  "+to_str(rows.len),"text_dim")
   }
   for i in range(_offset,min(rows.len,_offset+12)) { tweak.note(rows[i]) }
}
