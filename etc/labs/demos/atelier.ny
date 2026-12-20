;; Build a self-contained Studio project. Pass a new .nydaw path to save it.
use core
use core.os.args as args
use core.os.render.viewer.daw.session as session
use core.os.render.viewer.daw.presets as presets
use core.os.sound.daw.timeline as tl

fn voice(dict state,int lane,str name) {
   for item in presets.factory() {
      if item["name"]==name {
         assert(presets.apply(state,lane,item["preset"]),name)
         return
      }
   }
   assert(false,"Missing factory voice "+name)
}

fn compose(dict state) {
   voice(state,1,"Folded reed")
   voice(state,2,"Glass mallet")
   voice(state,3,"Triangle keys")
   voice(state,4,"Fifth horizon")
   voice(state,5,"Slow orbit")
   def dict song=state["doc"]
   def list tracks=song["tracks"]
   song["bars"]=[]
   for bank in [0,1,2,3,0,1,3,0] { song["bars"]=song["bars"].append([bank,106,4,4]) }
   song["markers"]=["Atelier","","","","Reprise","","","Home"]
   song["swing"]=0.08 song["delay_ms"]=425.0 song["feedback"]=0.24
   for lane in range(6) {
      def dict t=tracks[lane]
      t["name"]=["Studio kit","Reed","Glass","Triangle","Horizon","Orbit"][lane]
      t["gain"]=[0.58,0.44,0.38,0.28,0.25,0.20][lane]
      t["send"]=[0.01,0.0,0.23,0.14,0.07,0.16][lane]
   }
   def list harmony=[[50,57,60,65,76],[46,53,57,62,69],[53,60,64,69,79],[48,55,62,67,74]]
   for bank in range(4) {
      def list chord=harmony[bank]
      def int root=int(chord[0])
      mut list beat=[[0,36,1,114],[4,38,1,88],[7,36,1,81],[10,36,1,99],[12,38,1,96]]
      for i in range(8) { beat=beat.append([2*i,42,1,i%2==0 ? 44 : 70]) }
      if bank==3 { beat=beat.append([15,38,1,52]) }
      assert(tl.set_notes(tracks[0],bank,beat))
      assert(tl.set_notes(tracks[1],bank,[[0,root-12,5,104],[7,root-5,2,76],[10,root-12,4,90]]))
      assert(tl.set_notes(tracks[2],bank,[[2,chord[3],2,95],[5,chord[4],2,66],[11,chord[2]+12,3,84]]))
      mut list keys=[]
      for i in range(4) { keys=keys.append([4*i,chord[i],3,82-i*5]) }
      assert(tl.set_notes(tracks[3],bank,keys))
      assert(tl.set_notes(tracks[4],bank,[[0,chord[1],15,73],[0,chord[3],14,59]]))
      assert(tl.set_notes(tracks[5],bank,[[8,chord[4]-12,7,67]]))
   }
   session.edit(state)
}

def list options=args.args()
def str target=options.get(options.get(1,"")=="--" ? 2 : 1,"Atelier.nydaw")
def dict state=session.create()
compose(state)
assert(session.save_as(state,target),state["message"])
session.close(state)
print("Saved "+target)
