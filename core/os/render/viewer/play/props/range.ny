;; Keywords: medkit first aid target silhouette stand oil drum barrel prop
;; Range furniture: the first-aid case, the silhouette target and the oil
;; drum. Each stands on the origin; lengths are mm.
module core.os.render.viewer.play.props.range(names,create)
use core
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.play.props.draft as draft

fn names() list { ["Medkit","Target","Barrel"] }

;; First-aid case -----------------------------------------------------------
;; Half extents of the case, the hand hole and the badge.
def f64 CASE_X=179.8
def f64 CASE_Y=226.6
def f64 CASE_Z=32.6
def f64 HAND_X=57.8
def f64 HAND_Y=167.7
def f64 HAND_TOP=208.4
def f64 GRIP_Z=10.8
def f64 CASE_CUT_X=14.2
def f64 CASE_CUT_Y=19.5

;; One broad side: two wings and a middle panel with the white cross.
fn _case_side(dict k,list fr,f64 hand,f64 badge) {
   def f64 a=hand-HAND_X,b=hand+HAND_X
   draft.face(k,0,draft.place(fr,[[-CASE_X,CASE_CUT_Y],[CASE_CUT_X-CASE_X,0.0],[a,0.0],[a,HAND_Y],[a,CASE_Y],[CASE_CUT_X-CASE_X,CASE_Y],[-CASE_X,CASE_Y-CASE_CUT_Y]]))
   draft.face(k,0,draft.place(fr,[[b,0.0],[CASE_X-CASE_CUT_X,0.0],[CASE_X,CASE_CUT_Y],[CASE_X,CASE_Y-CASE_CUT_Y],[CASE_X-CASE_CUT_X,CASE_Y],[b,CASE_Y],[b,HAND_Y]]))
   def f64 size=33.6,arm=30.0,bar=8.65,y=99.6
   draft.ring(k,0,draft.place(fr,draft.rect(a,0.0,b,HAND_Y)),draft.place(fr,draft.rect(badge-size,y-size,badge+size,y+size)))
   def list step=[-size,-arm,-bar,bar,arm,size]
   for i in range(5) {
      for j in range(5) {
         def bool white=(i==2 && j>0 && j<4) || (j==2 && i>0 && i<4)
         draft.face(k,white ? 2 : 1,draft.place(fr,draft.rect(badge+float(step[i]),y+float(step[j]),badge+float(step[i+1]),y+float(step[j+1]))))
      }
   }
}

fn _medkit(dict ctx) {
   ctx["doc"]["materials"]=[draft.paint("Case",135,39,39),draft.paint("Badge",66,107,59),draft.paint("Cross",255,255,255),draft.paint("Recess",88,26,26),draft.paint("Grip",110,32,32)]
   def k=kit.create(5,900,2700)
   def list front=draft.frame([-4.5,0.0,CASE_Z],[1.0,0.0,0.0],[0.0,1.0,0.0]),back=draft.frame([-4.5,0.0,-CASE_Z],[-1.0,0.0,0.0],[0.0,1.0,0.0])
   _case_side(k,front,0.8,-3.9)
   _case_side(k,back,-0.8,4.1)
   def f64 a=0.8-HAND_X,b=0.8+HAND_X,x=CASE_X-CASE_CUT_X,top=CASE_Y-CASE_CUT_Y
   ;; Around the edge, then the hand hole.
   def list edge=[[b,CASE_Y],[x,CASE_Y],[CASE_X,top],[CASE_X,CASE_CUT_Y],[x,0.0],[-x,0.0],[-CASE_X,CASE_CUT_Y],[-CASE_X,top],[-x,CASE_Y],[a,CASE_Y],[a,HAND_Y],[b,HAND_Y],[b,CASE_Y]]
   for i in range(edge.len-1) {
      def list p=draft.place(front,[edge[i],edge[i+1]]),q=draft.place(front,[edge[i],edge[i+1]],-2.0*CASE_Z)
      draft.face(k,i<9 ? 0 : 3,[p[0],p[1],q[1],q[0]])
   }
   ;; The grip bar bridges the hole.
   def grip=draft.frame([a-4.5,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   def list bar=draft.rect(HAND_TOP,-GRIP_Z,CASE_Y,GRIP_Z),near=draft.place(grip,bar),far=draft.place(grip,bar,2.0*HAND_X)
   for s in range(4) { draft.face(k,[4,0,4,3][s],[near[s],near[(s+1)%4],far[(s+1)%4],far[s]]) }
   _=kit.still(k,ctx,"Medkit")
}

;; Silhouette target --------------------------------------------------------
def f64 BOARD_Z=11.0

;; Width of the printed outline and scoring lines.
def f64 LINE=3.7

fn _shift(list rows,f64 in_x,f64 in_y,f64 middle) list {
   mut list out=[]
   for r in rows {
      def f64 x=float(r[0]),y=float(r[1])
      out=out.append([x>0.0 ? x-in_x : x+in_x,y>middle ? y-in_y : y+in_y])
   }
   out
}

;; Bull's-eye: red and white bands from the middle out, corners shared.
fn _rings(dict k,list fr,f64 y,list radii,int steps) {
   draft.face(k,4,draft.place(fr,draft.poly(steps,float(radii[0]),0.0,0.0,y)))
   for i in range(1,radii.len) {
      def list a=draft.place(fr,draft.poly(steps,float(radii[i-1]),0.0,0.0,y)),b=draft.place(fr,draft.poly(steps,float(radii[i]),0.0,0.0,y))
      for s in range(steps) {
         def int t=(s+1)%steps
         draft.face(k,i%2==1 ? 2 : 3,[a[s],b[s],b[t],a[t]])
      }
   }
}

fn _border(dict k,list fr,list outer,list inner,list open) {
   for s in range(outer.len) {
      if open.contains(s) { continue }
      def int t=(s+1)%outer.len
      draft.face(k,5,draft.place(fr,[outer[s],outer[t],inner[t],inner[s]]))
   }
}

fn _print(dict k,list fr) {
   ;; Head: a printed edge, open at the neck, around a small bull's-eye.
   def list head=[[70.0,1580.0],[115.0,1620.0],[115.0,1840.0],[70.0,1900.0],[-70.0,1900.0],[-115.0,1840.0],[-115.0,1620.0],[-70.0,1580.0]]
   def list face_in=[[70.0-LINE,1581.0],[115.0-LINE,1621.6],[115.0-LINE,1838.7],[68.2,1900.0-LINE],[-68.2,1900.0-LINE],[LINE-115.0,1838.7],[LINE-115.0,1621.6],[LINE-70.0,1581.0]]
   _border(k,fr,head,face_in,[7])
   draft.ring(k,1,draft.place(fr,face_in),draft.place(fr,draft.poly(40,72.0,0.0,0.0,1730.0)))
   _rings(k,fr,1730.0,[9.6,21.6,36.0,54.0,72.0],40)
   ;; Neck.
   for s in [-1.0,1.0] {
      def list edge=s>0.0 ? [[70.0-LINE,1516.3],[70.0,1520.0],[70.0,1580.0],[70.0-LINE,1581.0]] : [[-70.0,1520.0],[LINE-70.0,1516.3],[LINE-70.0,1581.0],[-70.0,1580.0]]
      draft.face(k,5,draft.place(fr,edge))
   }
   draft.face(k,1,draft.place(fr,[[LINE-70.0,1516.3],[70.0-LINE,1516.3],[70.0-LINE,1581.0],[LINE-70.0,1581.0]]))
   ;; Body: edge, the score box with the large bull's-eye, and the foot line.
   def list body=[[236.0,550.0],[236.0,1440.0],[160.0,1520.0],[70.0,1520.0],[-70.0,1520.0],[-160.0,1520.0],[-236.0,1440.0],[-236.0,550.0]]
   def list paper=[[236.0-LINE,550.0+LINE],[236.0-LINE,1438.5],[158.4,1520.0-LINE],[70.0-LINE,1520.0-LINE],[LINE-70.0,1520.0-LINE],[-158.4,1520.0-LINE],[LINE-236.0,1438.5],[LINE-236.0,550.0+LINE]]
   _border(k,fr,body,paper,[3])
   def f64 w=236.0-LINE,foot=699.5,half=0.5*LINE,cut=750.0,line_x=216.0
   def list upper=[[w,cut],paper[1],paper[2],paper[3],paper[4],paper[5],paper[6],[-w,cut]]
   def list box=draft.rect(-130.3,799.6,130.3,1399.8),score=draft.rect(LINE-130.3,799.6+LINE,130.3-LINE,1399.8-LINE)
   draft.ring(k,1,draft.place(fr,upper),draft.place(fr,box))
   for s in range(4) {
      def int t=(s+1)%4
      draft.face(k,6,draft.place(fr,[box[s],box[t],score[t],score[s]]))
   }
   draft.ring(k,1,draft.place(fr,score),draft.place(fr,draft.poly(56,125.0,0.0,0.0,1120.0)))
   _rings(k,fr,1120.0,[21.0,46.0,72.0,97.5,125.0],56)
   def list strip=draft.rect(-line_x,foot-half,line_x,foot+half)
   draft.ring(k,1,draft.place(fr,draft.rect(-w,550.0+LINE,w,cut)),draft.place(fr,strip))
   draft.face(k,6,draft.place(fr,strip))
}

fn _target(dict ctx) {
   ctx["doc"]["materials"]=[draft.paint("Stand",69,72,74,0.0,0.7),draft.paint("Paper",232,234,236,0.0,0.8),draft.paint("Ring white",235,235,237,0.0,0.8),
      draft.paint("Ring red",197,27,29,0.0,0.8),draft.paint("Bull",156,28,30,0.0,0.8),draft.paint("Edge",168,153,158,0.0,0.8),draft.paint("Score line",205,207,211,0.0,0.8)]
   for part in [["Base",[-310,0,-210],[310,60,210]],["Clamp",[-50,565,12.5],[50,675,47.5]],["Foot",[-70,60,-70],[70,90,70]],["Hinge",[-80,550,0],[80,600,60]],["Post",[-22.5,80,7.5],[22.5,580,52.5]]] {
      def k=kit.create(1,30,60)
      draft.box(k,0,part[1],part[2])
      _=kit.still(k,ctx,part[0])
   }
   def k=kit.create(7,2400,4800)
   _print(k,draft.frame([0.0,0.0,BOARD_Z],[1.0,0.0,0.0],[0.0,1.0,0.0]))
   _print(k,draft.frame([0.0,0.0,-BOARD_Z],[-1.0,0.0,0.0],[0.0,1.0,0.0]))
   def list rim=draft.both([[236,550],[236,1440],[160,1520],[70,1520],[70,1580],[115,1620],[115,1840],[70,1900]])
   def fr=draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0])
   draft.loft(k,5,[draft.place(fr,rim,-BOARD_Z),draft.place(fr,rim,BOARD_Z)],false,false)
   _=kit.still(k,ctx,"Board")
}

;; Oil drum -----------------------------------------------------------------
fn _barrel(dict ctx) {
   ctx["doc"]["materials"]=[draft.paint("Drum",169,59,58,0.28,0.44),draft.paint("Bung",48,44,45,0.48,0.42),
      draft.paint("Rolled steel",112,116,122,0.74,0.33),draft.paint("Enamel",226,193,129,0.20,0.42)]
   def k=kit.create(4,7200,14100)
   def frame=draft.upright()
   ;; Preserve the collision envelope. Rolled seams, stamped shoulders and
   ;; two thin enamel bands catch light as a loose drum rolls.
   draft.lathe(k,0,frame,32,[[0,11.6],[258.3,11.6],[258.3,4],[273,4],[274,23],
         [274,249],[278,254],[286,262],[290,273],[290,282],[286,293],[278,301],[274,306],
         [274,616],[278,621],[286,629],[290,640],[290,649],[286,660],[278,668],[274,673],
         [274,880],[273,898],[260.1,898],[260.1,891.2],[247,888.5],[240,891.2],[0,891.2]],0.0,2)
   for y in [0.0,887.5] {
      draft.lathe(k,2,draft.upright(0.0,y,0.0),32,[[269,0],[275,0],[278,3],[278,12],[275,15],[269,15],[269,0]],0.0,1)
   }
   for y in [330.0,580.0] { draft.lathe(k,3,draft.upright(0.0,y,0.0),32,[[274.4,0],[274.4,12]],0.0,1) }
   for side in [-1.0,1.0] {
      def f64 r=side<0.0 ? 33.34 : 18.0
      def top=draft.upright(0.0,891.2,203.7*float(side))
      draft.lathe(k,2,top,20,[[r,0],[r,6],[r-2,9],[r-5,9],[r-5,0]],0.0,1)
      draft.lathe(k,1,top,6,[[r-5,0],[r-5,11],[r-7,12.9],[0,12.9]])
   }
   _=kit.still(k,ctx,"Barrel")
}

fn create(str name) dict {
   def ctx=draft.begin(name,[])
   if name=="Medkit" { _medkit(ctx) } elif name=="Target" { _target(ctx) } else { _barrel(ctx) }
   ctx
}
