;; Pose audit sheet for the player.
;;   ny core/os/render/viewer/player/diagnostics/posesheet.ny DUMP.jsonl [--marks MARKS.txt] [--out sheet.png]
;;      [--frames 6] [--tile 150] [--mesh]
;;   ny core/os/render/viewer/player/diagnostics/posesheet.ny --holds [--out holds.png]   (solved weapon holds)
;; DUMP comes from a run with NY_POSE_DUMP=file (NY_POSE_DUMP_FULL=1 for
;; --mesh); MARKS from `mark:NAME` drive tokens. Prints one line per move
;; with flag counts and writes the matrix image.
module core.os.render.viewer.player.diagnostics.posesheet(main)
use core
use core.os (exit)
use core.os.args as args
use core.os.path as path
use core.str as cstr
use core.os.render.viewer.player.diagnostics.posecheck as pc
use core.os.render.viewer.player.diagnostics.holdsheet as holds

fn main() int {
   def argv=args.args()
   mut str dump=""
   mut str mk=""
   mut str out="pose-sheet.png"
   mut int count=6
   mut int tile=150
   mut bool mesh=false
   mut bool hold=false
   mut int i=1
   while i<argv.len {
      def str a=to_str(argv[i])
      if a=="--marks" && i+1<argv.len { mk=to_str(argv[i+1]) i+=2 continue }
      if a=="--out" && i+1<argv.len { out=to_str(argv[i+1]) i+=2 continue }
      if a=="--frames" && i+1<argv.len { count=cstr.atoi(to_str(argv[i+1])) i+=2 continue }
      if a=="--tile" && i+1<argv.len { tile=cstr.atoi(to_str(argv[i+1])) i+=2 continue }
      if a=="--mesh" { mesh=true i+=1 continue }
      if a=="--holds" { hold=true i+=1 continue }
      if cstr.endswith(a,".jsonl") || cstr.endswith(a,".json") { dump=a }
      i+=1
   }
   if hold {
      if !holds.draw(out,tile==150 ? 260 : tile) { print("no sheet written") return 1 }
      print("sheet",out)
      return 0
   }
   if dump.len==0 { print("usage: posesheet.ny DUMP.jsonl [--marks F] [--out F] [--frames N] [--tile PX] [--mesh]") return 2 }
   def d=pc.load(dump)
   def mv=pc.moves(d,pc.marks(mk))
   def flags=pc.audit(d,mv)
   print(pc.report(d,mv,flags))
   mut str rig=""
   if mesh { rig=path.resolve_repo_asset("etc/assets/models/Player.glb") }
   if !pc.draw(d,mv,flags,out,count,rig,tile) { print("no sheet written") return 1 }
   print("sheet",out)
   0
}

#main { exit(main()) }
