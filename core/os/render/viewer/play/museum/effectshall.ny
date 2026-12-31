;; The Effects hall: a dark room west of the gallery with one effect on each
;; plinth. The list, the places and the captions live in world/plan.ny.
;;
;; Walk up to a piece and it wakes: brighter, larger, reaching for you. Shoot
;; it and it goes off. Beyond that one number a piece, nothing here is
;; simulated. Every spark, leaf and drop is a formula of the clock and its own
;; number, so a pause freezes the hall, coming back costs nothing, and the
;; particle pool stays free for the game. Solids, flames and
;; surfaces are single cards that the shader traces (hallPixel in
;; lit.frag.glsl). Ice, melt, pools and stone are plain shaded triangles in a
;; second buffer that writes depth. Two buffers of fixed size, two draws.
module core.os.render.viewer.play.museum.effectshall(crisp,install,draw,horizon,strike,charge,spark,emit,used,release,CAPACITY,SOLIDS)
use core
use core.math (sin,cos,sqrt,exp)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render as gfx
use core.os.render.viewer.base.shared (OFF_X,OFF_Y,OFF_Z,OFF_U,OFF_V,OFF_C,OFF_NX,OFF_NY,OFF_NZ,OFF_TX,OFF_TW,OFF_U2,OFF_V2)
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.play.museum.exhibition as exhibition

;; Every piece at full detail comes to about 31,600 and 39,700; one aisle shows.
def int CAPACITY=36000
def int SOLIDS=56000
def f64 TAU=6.283185307179586

;; Card kinds, as hallPixel numbers them.
def int LEAF=16,BUBBLE=17,DROP=18,SHEET=23,BASIN=26,HORIZON=29,GRAIN=30,BALL=19,SOLID=20,HOLE=21,SHIELD=22,LAVA=24,VOLUME=25,BEAM=27,PANE=28,RIPPLE=31
mut ptr _hall_mesh=0
mut int _hall_verts=0
mut ptr _hall_body=0
mut int _hall_faces=0

;; Snow and running water close to the eye wait here until the frame is
;; antialiased: the temporal pass has no motion for them and would smear every
;; flake and wave downwards.
def int KEPT=18000
mut ptr _hall_kept=0
mut int _hall_kept_n=0
mut bool _hall_keep=false

;; Room for the points of one bolt and for one cloud's drawing order.
mut ptr _hall_path=0
mut f64 _hall_ex=0.0,_hall_ey=0.0,_hall_ez=0.0,_hall_time=0.0

;; Exhibits in sight, far to near: number and squared distance.
mut ptr _hall_order=0

;; Each piece's awareness: near (0..1), shot (1, then fading), and how far its
;; own clock has run ahead of the hall's.
def int MOOD=6
mut ptr _hall_mood=0
mut f64 _hall_ox=0.0,_hall_oz=0.0
mut f64 _hall_p0=0.0,_hall_p1=0.0,_hall_p2=0.0
mut int _hall_pc=0
mut f64 _hall_last=0.0,_hall_near=0.0,_hall_shot=0.0,_hall_grow=1.0

fn release() {
   if _hall_mesh { free(_hall_mesh) free(_hall_order) free(_hall_mood) free(_hall_body) free(_hall_path) free(_hall_kept) }
   _hall_kept=0 _hall_kept_n=0 _hall_keep=false
   _hall_body=0 _hall_path=0 _hall_faces=0
   _hall_mesh=0 _hall_order=0 _hall_mood=0 _hall_near=0.0 _hall_shot=0.0 _hall_grow=1.0 _hall_verts=0
}

fn _ready() {
   if _hall_mesh { return }
   _hall_mesh=zalloc(CAPACITY*gfx.VERTEX_STRIDE)
   _hall_order=malloc(_slots()*16)
   _hall_mood=zalloc(_slots()*MOOD*8)
   _hall_body=zalloc(SOLIDS*gfx.VERTEX_STRIDE)
   _hall_path=malloc(256*8)
   _hall_kept=zalloc(KEPT*gfx.VERTEX_STRIDE)
   ;; Pre-initialize constant vertex tail fields (tex_id=0, tx=1, ty=0, tz=0, tw=1)
   ;; and fixed normal (0,1,0) on _hall_body so hot loops skip redundant stores.
   mut int i=0
   while i<CAPACITY {
      def ptr p=_hall_mesh+i*64
      store32_f32(p,1.0,OFF_TX) store32_f32(p,1.0,OFF_TW)
      i+=1
   }
   i=0
   while i<SOLIDS {
      def ptr p=_hall_body+i*64
      store32_f32(p,1.0,OFF_NY) store32_f32(p,1.0,OFF_TX) store32_f32(p,1.0,OFF_TW)
      i+=1
   }
}

fn _slots() int { plan.hall().len }

;; ---- The room ----------------------------------------------------------------
fn _paint(dict r,str name,list color,f64 rough,f64 glow=0.0,f64 metal=0.0) {
   def dict m={"name":"Hall / "+name,"pbrMetallicRoughness":{"baseColorFactor":[color[0],color[1],color[2],1.0],"roughnessFactor":rough,"metallicFactor":metal}}
   if glow>0.0 { m["emissiveFactor"]=[float(color[0])*glow,float(color[1])*glow,float(color[2])*glow] }
   r["materials"]["hall_"+name]=m
}

;; Pieces named "Gallery /" merge into one mesh per finish, and still collide.
fn _put(dict r,str form,str finish,f64 x,f64 y,f64 z,f64 w,f64 h,f64 d,bool solid=true,list turn=[]) {
   def dict o={"name":"Gallery / Hall","primitive":form,"material":finish,"translation":[x,y,z],"scale":[w,h,d]}
   if !solid { o["extras"]={"collide":false} }
   if turn.len==4 { o["rotation"]=turn }
   def list items=r["objects"]
   r["objects"]=items.append(o)
}

fn _text(dict r,str words,str finish,f64 x,f64 y,f64 z,f64 height,f64 width,int way) {
   ;; way: 1 faces +z, -1 faces -z, 2 faces +x.
   exhibition.label(r,words,[x,y,z],height,way<0,width)
   def o=r["objects"][r["objects"].len-1]
   o["material"]=finish
   if way==2 { o["rotation"]=[0.0,0.7071067812,0.0,0.7071067812] }
}

fn _shell(dict r) {
   def f64 x0=plan.HALL_X0,x1=plan.HALL_X1,z0=plan.HALL_Z0,z1=plan.HALL_Z1,y0=plan.PAD_TOP,top=4.5
   def f64 cx=(x0+x1)*0.5,cz=(z0+z1)*0.5,w=x1-x0,d=z1-z0
   _put(r,"box","hall_floor",cx,y0+0.014,cz,w-0.54,0.012,d-0.54)
   _put(r,"box","hall_wall",cx,(y0+top)*0.5,z0+0.35,w-0.5,top-y0,0.2)
   _put(r,"box","hall_wall",cx,(y0+top)*0.5,z1-0.35,w-0.5,top-y0,0.2)
   _put(r,"box","hall_wall",x0+0.35,(y0+top)*0.5,cz,0.2,top-y0,d-0.9)
   _put(r,"box","hall_wall",cx,top+0.09,cz,w-0.4,0.18,d-0.4)
   ;; The spine between the two aisles stops short of the west wall.
   _put(r,"box","hall_wall",-53.4,(y0+top)*0.5,cz,29.0,top-y0,0.2)
   ;; The directory on the end of the spine, where the two aisles part.
   _put(r,"box","hall_plinth",-38.75,1.75,cz,0.16,3.3,4.4)
   _put(r,"box","hall_a",-38.75,3.43,cz,0.18,0.05,4.4,false)
   _text(r,"Effects hall","hall_ink",-38.65,2.72,cz,0.36,3.9,2)
   _text(r,"Approach to wake   /   Shoot to trigger","hall_note",-38.65,0.36,cz,0.145,3.9,2)
   _put(r,"box","hall_line",-38.66,2.50,cz,0.02,0.02,3.9,false)
   _put(r,"box","hall_line",-38.66,1.50,cz,0.02,1.60,0.02,false)
   for a in range(4) {
      def f64 z=cz+(a<2 ? 1.0 : -1.0),y=a%2==0 ? 1.86 : 1.08
      _text(r,["Materials","Weather","Light","Force"][a],"hall_ink",-38.65,y,z,0.22,1.80,2)
      _text(r,["Surface tests","Rain and ice","Holograms","Fire and lava"][a],"hall_note",-38.65,y-0.21,z,0.124,1.80,2)
      _put(r,"box",["hall_d","hall_c","hall_a","hall_b"][a],-38.66,y-0.34,z,0.02,0.04,1.80,false)
   }
   ;; East front with one wide door.
   for side in [-1.0,1.0] {
      _put(r,"box","hall_wall",x1-0.35,(y0+top)*0.5,cz+7.85*float(side),0.2,top-y0,7.6)
      _put(r,"box","hall_a",x1-0.23,1.65,cz+3.98*float(side),0.05,3.1,0.06,false)
   }
   _put(r,"box","hall_wall",x1-0.35,3.85,cz,0.2,1.3,8.1)
   _put(r,"box","hall_a",x1-0.23,3.21,cz,0.05,0.05,8.0,false)
   _text(r,"Effects hall","hall_ink",x1-0.23,3.56,cz,0.62,7.0,2)
   for a in range(2) {
      def f64 z=a==0 ? cz-5.4 : cz+5.4
      ;; Two dim lines of light down each aisle, floor and ceiling.
      for side in [-1.0,1.0] {
         _put(r,"box","hall_line",-53.4,4.47,z+2.2*float(side),29.6,0.04,0.07,false)
         ;; On the floor and over the booths the line wears its row's colour.
         def f64 out=float(side)
         def str hue=["hall_a","hall_b","hall_c","hall_d"][_row(z+2.2*out)]
         _put(r,"box",hue,-53.4,y0+0.024,z+2.2*out,29.6,0.01,0.065,false)
         _put(r,"box",hue,-53.4,3.62,z+(a==0 ? (out<0.0 ? -5.52 : 5.26) : (out<0.0 ? -5.26 : 5.52)),28.9,0.03,0.05,false)
      }
      ;; The far wall says what waits round the end of the spine.
      _put(r,"box","hall_plinth",x0+0.49,1.95,z,0.08,1.5,4.6,false)
      _put(r,"box",a==0 ? "hall_c" : "hall_a",x0+0.54,1.24,z,0.04,0.04,4.64,false)
      _text(r,a==0 ? "Weather and water" : "Light and space","hall_ink",x0+0.55,2.26,z,0.30,4.0,2)
      _text(r,a==0 ? "Materials" : "Fire and force","hall_ink",x0+0.55,1.82,z,0.30,4.0,2)
      _text(r,"Round the end of this wall","hall_note",x0+0.55,1.46,z,0.12,4.0,2)
      _put(r,"box","hall_plinth",-38.2,3.45,z,0.08,0.62,6.2,false)
      _put(r,"box",a==0 ? "hall_b" : "hall_c",-38.2,3.12,z,0.10,0.04,6.2,false)
      _text(r,a==0 ? "Fire and force" : "Materials","hall_ink",-38.15,3.35,z+1.55,0.24,2.8,2)
      _text(r,a==0 ? "Light and space" : "Weather and water","hall_ink",-38.15,3.35,z-1.55,0.24,2.8,2)
   }
}

fn _skin(dict r) {
   ;; Outside: pale piers on a dark box, a line of light under the eaves and
   ;; the name along the side that faces the lab.
   def f64 x0=plan.HALL_X0,x1=plan.HALL_X1,z0=plan.HALL_Z0,z1=plan.HALL_Z1,cz=(z0+z1)*0.5,cx=(x0+x1)*0.5,y0=plan.PAD_TOP
   for i in range(13) {
      def f64 x=x0+0.5+float(i)*(x1-x0-1.0)/12.0
      _put(r,"box","hall_skin",x,2.415,z0+0.12,0.34,4.65,0.34)
      _put(r,"box","hall_skin",x,2.415,z1-0.12,0.34,4.65,0.34)
   }
   for i in range(9) {
      def f64 z=z0+0.12+float(i)*(z1-z0-0.24)/8.0
      _put(r,"box","hall_skin",x0+0.12,2.415,z,0.34,4.65,0.34)
      if i<3 || i>5 { _put(r,"box","hall_skin",x1-0.16,2.415,z,0.34,4.65,0.34) }
   }
   _put(r,"box","hall_skin",cx,4.80,z0+0.20,x1-x0+0.2,0.20,0.60)
   _put(r,"box","hall_skin",cx,4.80,z1-0.20,x1-x0+0.2,0.20,0.60)
   _put(r,"box","hall_skin",x0+0.20,4.80,cz,0.60,0.20,z1-z0-0.8)
   _put(r,"box","hall_skin",x1-0.20,4.80,cz,0.60,0.20,z1-z0-0.8)
   _put(r,"box","hall_a",cx,4.64,z0-0.04,x1-x0,0.05,0.06,false)
   _put(r,"box","hall_a",x1+0.04,4.64,cz,0.06,0.05,z1-z0,false)
   _put(r,"box","hall_wall",cx+4.6,2.75,z0+0.02,17.6,2.0,0.20,false)
   _text(r,"Effects","hall_ink",cx+4.6,2.10,z0-0.10,1.30,15.0,-1)
}

fn _row(f64 z) int { "Which of the four rows a depth lies in: light, force, weather, materials." z<26.0 ? 0 : (z<31.5 ? 1 : (z<37.0 ? 2 : 3)) }

fn _booth(dict r,list e,int i) {
   def f64 x=float(e[3]),z=float(e[4]),face=float(e[5]),tall=float(e[6]),y0=plan.PAD_TOP
   def bool sample=i>=21
   def str glow=["hall_a","hall_b","hall_c","hall_d"][_row(z)]
   def f64 w=sample ? 1.15 : 1.75
   ;; Inset toe kick and floating deck. Keep the solid pedestal inside
   ;; the reader rail so turning along the aisle stays clear.
   def f64 depth=sample ? 0.95 : 1.55
   _put(r,"box","hall_plinth",x,y0+tall*0.5,z,w-0.12,tall,depth-0.12)
   _put(r,"box","hall_metal",x,y0+tall-0.021,z,w,0.042,depth,false)
   _put(r,"box","hall_metal",x,y0+0.062,z,w-0.04,0.08,depth-0.04,false)
   _put(r,"box",glow,x,y0+tall-0.05,z,w+0.02,0.025,(sample ? 0.95 : 1.55)+0.02,false)
   ;; Fins frame each effect and keep its light from its neighbour.
   if !sample {
      _put(r,"box","hall_wall",x-2.15,1.75,z-face*0.45,0.09,3.3,1.7)
      ;; The first of a row closes its own near side.
      if x> -42.0 { _put(r,"box","hall_wall",x+2.15,1.75,z-face*0.45,0.09,3.3,1.7) }
   }
   ;; The reader rail.
   def f64 rz=z+face*(sample ? 0.72 : 1.05),rw=sample ? 1.5 : 1.95,way=face
   _put(r,"box","hall_plinth",x,0.44,rz,rw,0.36,0.06)
   _put(r,"box",glow,x,0.635,rz,rw,0.022,0.07,false)
   for side in [-1.0,1.0] { _put(r,"box","hall_plinth",x+float(side)*rw*0.38,0.18,rz,0.05,0.2,0.05,false) }
   def str number=(i<9 ? "0" : "")+to_str(i+1)
   _text(r,number,glow,x-way*(rw*0.5-0.145),0.49,rz+way*0.034,0.094,0.19,int(face))
   _text(r,e[1],"hall_ink",x+way*0.105,0.49,rz+way*0.034,0.12,rw-0.38,int(face))
   _text(r,e[2],"hall_note",x,0.335,rz+way*0.034,0.062,rw-0.14,int(face))
}

fn _props(dict r,list e,int i) {
   def str id=e[0]
   def f64 x=float(e[3]),z=float(e[4]),face=float(e[5]),y=plan.PAD_TOP+float(e[6])
   if id=="hologram" {
      _put(r,"cylinder","hall_metal",x,y+0.05,z,0.62,0.10,0.62)
      _put(r,"cylinder","hall_a",x,y+0.105,z,0.40,0.02,0.40,false)
   } elif id=="shield" {
      _put(r,"cylinder","hall_metal",x,y+0.22,z,0.05,0.44,0.05)
      _put(r,"sphere","hall_core",x,1.62,z,0.34,0.34,0.34,false)
   } elif id=="lasers" {
      for s in [-0.78,0.78] {
         def f64 px=x+float(s)
         _put(r,"box","hall_metal",px,y+0.76,z,0.09,1.48,0.14)
         _put(r,"box","hall_iron",px,y+0.055,z,0.17,0.11,0.29,false)
         for h in [0.16,1.42] { _put(r,"box","hall_b",px,y+float(h),z,0.103,0.025,0.15,false) }
      }
   } elif id=="campfire" {
      ;; Rocks, logs and coals are drawn with the fire that lights them; this
      ;; is the bed of ash they lie on.
      _put(r,"cylinder","hall_soil",x,y+0.012,z,1.30,0.024,1.24)
   } elif id=="lava" {
      ;; The pot and the crucible are turned with the melt; here is the frame
      ;; that carries them: two posts, a beam and the hanger.
      _put(r,"cylinder","hall_iron",x,y+0.20,z,0.90,0.20,0.90)
      for k in [-1.0,1.0] {
         def f64 px=x+float(k)*0.80,pz=z-face*0.52
         _put(r,"box","hall_iron",px,y+0.92,pz,0.09,1.84,0.09)
         _put(r,"box","hall_iron",px,y+0.03,pz,0.24,0.06,0.24)
      }
      _put(r,"box","hall_iron",x,y+1.88,z-face*0.52,1.78,0.11,0.11)
      _put(r,"box","hall_iron",x-0.10,y+1.90,z-face*0.24,0.08,0.07,0.62)
      _put(r,"cylinder","hall_metal",x-0.10,y+1.80,z+face*0.02,0.035,0.18,0.035,false)
   } elif id=="rain" || id=="fountain" || id=="storm" || id=="snow" {
      ;; A round dish; its thin lip is turned with the water.
      _put(r,"cylinder","hall_metal",x,y+0.04,z,1.40,0.08,1.40)
   } elif id=="meadow" {
      _put(r,"box","hall_log",x,y+0.09,z,1.60,0.18,1.10)
      _put(r,"box","hall_soil",x,y+0.185,z,1.50,0.02,1.00,false)
   } elif id=="bubbles" {
      _put(r,"cylinder","hall_metal",x,y+0.04,z,0.66,0.08,0.66)
      _put(r,"cylinder","hall_c",x,y+0.085,z,0.52,0.02,0.52,false)
   } elif id=="interior" || id=="relief" {
      _put(r,"box","hall_metal",x,y+0.62,z-face*0.06,1.16,1.16,0.09)
      _put(r,"box","hall_plinth",x,y+0.03,z-face*0.04,0.6,0.06,0.3)
   } elif i>=21 {
      _put(r,"cylinder","hall_metal",x,y+0.03,z,0.34,0.06,0.34)
   }
}

fn _particle_bays(dict r) {
   for bank in range(2) {
      def bool forms=bank==1
      def f64 x=forms ? plan.FORMS_X : plan.JET_X+plan.JET_STEP,z=forms ? plan.FORMS_Z : plan.JET_Z
      def f64 top=forms ? 0.96 : 0.44
      def int face=forms ? -1 : 1
      def list names=forms ? ["Comet","Pulse","Helix"] : ["Vapour","Sparks","Vortex"]
      _put(r,"box","hall_plinth",x,(top+0.12)*0.5,z,4.14,top-0.12,1.18)
      _put(r,"box","hall_metal",x,top-0.02,z,4.18,0.06,1.22,false)
      for i in range(3) {
         def f64 px=x+float(i-1)*plan.JET_STEP
         def str tint=["hall_a","hall_b","hall_d"][i]
         _put(r,"cylinder","hall_iron",px,top+0.064,z,0.78,0.12,0.78,false)
         _put(r,"cylinder",tint,px,top+0.13,z,0.68,0.024,0.68,false)
         _put(r,"cylinder","hall_core",px,top+0.147,z,0.48,0.018,0.48,false)
         _text(r,names[i],"hall_ink",px,top-0.225,z+float(face)*0.60,0.128,1.18,face)
      }
      def list views=r["cameras"]
      r["cameras"]=views.append({"name":forms ? "Effects / Forms" : "Effects / Jets","eye":[x,1.68,z+float(face)*3.5],"target":[x,1.35,z],"fov":53.0})
   }
   def f64 x=plan.CYCLE_X,z=plan.CYCLE_Z
   _put(r,"box","hall_plinth",x,0.645,z,1.36,1.05,1.12)
   _put(r,"box","hall_b",x,1.18,z,1.38,0.032,1.14,false)
   _put(r,"box","hall_iron",x,1.22,z,1.4,0.06,1.16,false)
   _text(r,"Impact cycle","hall_ink",x,0.77,z-0.57,0.14,1.20,-1)
   _text(r,"Steel   Wood   Stone   Fire","hall_note",x,0.51,z-0.57,0.07,1.20,-1)
}

fn install(dict r) {
   "Author the room, the plinths, the captions and the few solid props."
   _paint(r,"floor",[0.050,0.054,0.064],0.40)
   _paint(r,"wall",[0.080,0.086,0.110],0.92)
   _paint(r,"plinth",[0.075,0.082,0.098],0.55)
   _paint(r,"metal",[0.42,0.44,0.48],0.30,0.0,0.9)
   _paint(r,"iron",[0.055,0.050,0.050],0.55,0.0,0.6)
   _paint(r,"stone",[0.30,0.26,0.23],0.88,0.10)
   _paint(r,"log",[0.26,0.13,0.065],0.80,0.08)
   _paint(r,"soil",[0.030,0.022,0.014],0.95)
   _paint(r,"core",[1.0,0.55,0.18],0.35,0.45)
   _paint(r,"heat",[1.0,0.26,0.04],0.6,0.9)
   _paint(r,"ink",[0.92,0.95,1.0],0.5,0.85)
   _paint(r,"note",[0.56,0.62,0.70],0.5,0.70)
   _paint(r,"skin",[0.44,0.42,0.39],0.80)
   _paint(r,"line",[0.42,0.52,0.66],0.5,0.55)
   _paint(r,"a",[0.12,0.78,1.0],0.5,1.0)
   _paint(r,"b",[1.0,0.42,0.10],0.5,1.0)
   _paint(r,"c",[0.20,0.90,0.60],0.5,1.0)
   _paint(r,"d",[0.72,0.46,1.0],0.5,1.0)
   _shell(r)
   _skin(r)
   _particle_bays(r)
   def list all=plan.hall()
   for i in range(all.len) { _booth(r,all[i],i) _props(r,all[i],i) }
   def list views=r["cameras"]
   r["cameras"]=views.append({"name":"Lab / Effects hall","eye":[-37.0,1.9,29.2],"target":[-50.0,1.5,26.0],"fov":62.0})
}

;; ---- Cards -------------------------------------------------------------------
fn _tone(f64 r,f64 g,f64 b,f64 a=1.0) int {
   def f64 cr=r<=0.0 ? 0.0 : (r>=1.0 ? 1.0 : r)
   def f64 cg=g<=0.0 ? 0.0 : (g>=1.0 ? 1.0 : g)
   def f64 cb=b<=0.0 ? 0.0 : (b>=1.0 ? 1.0 : b)
   def f64 ca=a<=0.0 ? 0.0 : (a>=1.0 ? 1.0 : a)
   int(cr*255.0)|(int(cg*255.0)<<8)|(int(cb*255.0)<<16)|(int(ca*255.0)<<24)
}

;; A number between 0 and 1 for each pair, the same every time.
fn _luck(int a,int b) f64 {
   def f64 q=sin(float(a)*12.9898+float(b)*78.233)*43758.5453
   def f64 s=q<0.0 ? -q : q
   s-float(int(s))
}

fn _part(f64 v) f64 { v-float(int(v)) }

fn _point(f64 x,f64 y,f64 z,f64 u,f64 v,int color,f64 nx=0.0,f64 ny=1.0,f64 nz=0.0,f64 far=0.0) {
   if _hall_verts>=CAPACITY { return }
   def ptr at=_hall_mesh+_hall_verts*64
   store32_f32(at,x,OFF_X) store32_f32(at,y,OFF_Y) store32_f32(at,z,OFF_Z)
   store32_f32(at,u,OFF_U) store32_f32(at,v,OFF_V) store32(at,color,OFF_C)
   store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ)
   store32_f32(at,_hall_time,OFF_U2) store32_f32(at,far,OFF_V2)
   _hall_verts+=1
}

;; A flat card from its centre and two half axes. `reach` widens the numbers
;; the shader sees with it, so a solid's outline keeps room in perspective.
fn _quad(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,int kind,int variant,int color,f64 nx,f64 ny,f64 nz,f64 far=0.0,f64 reach=1.0) {
   if _hall_verts+6>CAPACITY { return }
   def f64 u=float(kind)*8.0,v=float(variant)*8.0
   def f64 u0=u-reach,u1=u+reach,v0=v-reach,v1=v+reach,ht=_hall_time
   def f64 p0x=x-ax-bx,p0y=y-ay-by,p0z=z-az-bz
   def f64 p1x=x+ax-bx,p1y=y+ay-by,p1z=z+az-bz
   def f64 p2x=x+ax+bx,p2y=y+ay+by,p2z=z+az+bz
   def f64 p3x=x-ax+bx,p3y=y-ay+by,p3z=z-az+bz
   mut ptr at=_hall_mesh+_hall_verts*64
   store32_f32(at,p0x,OFF_X) store32_f32(at,p0y,OFF_Y) store32_f32(at,p0z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,p1x,OFF_X) store32_f32(at,p1y,OFF_Y) store32_f32(at,p1z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,p2x,OFF_X) store32_f32(at,p2y,OFF_Y) store32_f32(at,p2z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,p0x,OFF_X) store32_f32(at,p0y,OFF_Y) store32_f32(at,p0z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,p2x,OFF_X) store32_f32(at,p2y,OFF_Y) store32_f32(at,p2z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,p3x,OFF_X) store32_f32(at,p3y,OFF_Y) store32_f32(at,p3z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,nx,OFF_NX) store32_f32(at,ny,OFF_NY) store32_f32(at,nz,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   _hall_verts+=6
}

;; Card square to the eye, radius r. Its normal is the way to the eye, which
;; the shader needs to put a traced solid in the room. `pull` slides the card
;; toward the eye without changing the picture, so that the near side of a wide
;; piece is not cut off where the card would dip into the plinth.
fn _facing(f64 x,f64 y,f64 z,f64 r,int kind,int variant,int color,f64 reach=1.0,f64 pull=0.0) {
   mut f64 dx=_hall_ex-x,dy=_hall_ey-y,dz=_hall_ez-z
   def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
   if d<0.05 { return }
   def f64 invd=1.0/d
   dx*=invd dy*=invd dz*=invd
   def f64 flat=sqrt(dx*dx+dz*dz),near=pull<d*0.5 ? pull : d*0.5,q=r*reach*_hall_grow*(d-near)*invd
   def f64 ax=(flat>0.001 ? dz/flat : 1.0)*q,az=(flat>0.001 ? -dx/flat : 0.0)*q
   _quad(x+dx*near,y+dy*near,z+dz*near,ax,0.0,az,dy*az,dz*ax-dx*az,-dy*ax,kind,variant,color,dx,dy,dz,d/(r*_hall_grow),reach)
}

;; Soft light and lit puff: kinds 3 and 1 of the shared effects shader, which
;; count variants in fours.
fn _glow(f64 x,f64 y,f64 z,f64 r,int color,int kind=3,int seed=0) {
   mut f64 dx=_hall_ex-x,dy=_hall_ey-y,dz=_hall_ez-z
   def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
   if d<0.05 || _hall_verts+6>CAPACITY { return }
   def f64 invd=1.0/d
   dx*=invd dy*=invd dz*=invd
   def f64 flat=sqrt(dx*dx+dz*dz),ax=(flat>0.001 ? dz/flat : 1.0)*r,az=(flat>0.001 ? -dx/flat : 0.0)*r
   def f64 bx=dy*az,by=dz*ax-dx*az,bz=-dy*ax,u=float(kind)*8.0,v=float(seed)*4.0
   def f64 u0=u-1.0,u1=u+1.0,v0=v-1.0,v1=v+1.0,ht=_hall_time
   def f64 p0x=x-ax-bx,p0y=y-by,p0z=z-az-bz
   def f64 p1x=x+ax-bx,p1y=y-by,p1z=z+az-bz
   def f64 p2x=x+ax+bx,p2y=y+by,p2z=z+az+bz
   def f64 p3x=x-ax+bx,p3y=y+by,p3z=z-az+bz
   mut ptr at=_hall_mesh+_hall_verts*64
   store32_f32(at,p0x,OFF_X) store32_f32(at,p0y,OFF_Y) store32_f32(at,p0z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   at+=64
   store32_f32(at,p1x,OFF_X) store32_f32(at,p1y,OFF_Y) store32_f32(at,p1z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   at+=64
   store32_f32(at,p2x,OFF_X) store32_f32(at,p2y,OFF_Y) store32_f32(at,p2z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   at+=64
   store32_f32(at,p0x,OFF_X) store32_f32(at,p0y,OFF_Y) store32_f32(at,p0z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v0,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   at+=64
   store32_f32(at,p2x,OFF_X) store32_f32(at,p2y,OFF_Y) store32_f32(at,p2z,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   at+=64
   store32_f32(at,p3x,OFF_X) store32_f32(at,p3y,OFF_Y) store32_f32(at,p3z,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,v1,OFF_V) store32(at,color,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,0.0,OFF_V2)
   _hall_verts+=6
}

fn _puff(f64 x,f64 y,f64 z,f64 r,int color,int seed) { _glow(x,y,z,r,color,1,seed) }

;; Upright card that turns about its own height only.
fn _upright(f64 x,f64 y,f64 z,f64 w,f64 h,int kind,int variant,int color) {
   def f64 dx=_hall_ex-x,dz=_hall_ez-z,invd=1.0/(sqrt(dx*dx+dz*dz)+0.0001)
   _quad(x,y,z,dz*invd*w,0.0,-dx*invd*w,0.0,h,0.0,kind,variant,color,dx*invd,0.0,dz*invd)
}

;; Lit line between two points. Each end has its own colour, so a trail fades.
fn _line(f64 x0,f64 y0,f64 z0,f64 x1,f64 y1,f64 z1,f64 width,int tail,int head,f64 along=0.0) {
   if _hall_verts+6>CAPACITY { return }
   def f64 dx=x1-x0,dy=y1-y0,dz=z1-z0,ex=_hall_ex-x1,ey=_hall_ey-y1,ez=_hall_ez-z1
   def f64 nx=dy*ez-dz*ey,ny=dz*ex-dx*ez,nz=dx*ey-dy*ex,n=sqrt(nx*nx+ny*ny+nz*nz)
   if n<0.0000001 { return }
   def f64 s=0.5*width/n,ox=nx*s,oy=ny*s,oz=nz*s,u0=float(BEAM)*8.0-1.0,u1=float(BEAM)*8.0+1.0,far=along+sqrt(dx*dx+dy*dy+dz*dz),ht=_hall_time
   mut ptr at=_hall_mesh+_hall_verts*64
   store32_f32(at,x0-ox,OFF_X) store32_f32(at,y0-oy,OFF_Y) store32_f32(at,z0-oz,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,tail,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,along,OFF_V2)
   at+=64
   store32_f32(at,x1-ox,OFF_X) store32_f32(at,y1-oy,OFF_Y) store32_f32(at,z1-oz,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,head,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,x1+ox,OFF_X) store32_f32(at,y1+oy,OFF_Y) store32_f32(at,z1+oz,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,head,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,x0-ox,OFF_X) store32_f32(at,y0-oy,OFF_Y) store32_f32(at,z0-oz,OFF_Z) store32_f32(at,u0,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,tail,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,along,OFF_V2)
   at+=64
   store32_f32(at,x1+ox,OFF_X) store32_f32(at,y1+oy,OFF_Y) store32_f32(at,z1+oz,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,head,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,far,OFF_V2)
   at+=64
   store32_f32(at,x0+ox,OFF_X) store32_f32(at,y0+oy,OFF_Y) store32_f32(at,z0+oz,OFF_Z) store32_f32(at,u1,OFF_U) store32_f32(at,0.0,OFF_V) store32(at,tail,OFF_C) store32_f32(at,0.0,OFF_NX) store32_f32(at,1.0,OFF_NY) store32_f32(at,0.0,OFF_NZ) store32_f32(at,ht,OFF_U2) store32_f32(at,along,OFF_V2)
   _hall_verts+=6
}

;; ---- Shaded triangles ---------------------------------------------------------
def int STONE=0,WOOD=1,IRON=2,COAL=3,MELT=4,SNOWY=5

;; What the next solid faces are made of (hallGrain in the shader), or -1.
mut int _hall_skin=-1

fn _corner(f64 x,f64 y,f64 z,int color) {
   if _hall_faces>=SOLIDS { return }
   def ptr at=_hall_body+_hall_faces*64
   def f64 u=_hall_skin<0 ? 0.0 : 8.0*float(GRAIN),v=_hall_skin<0 ? 0.0 : 8.0*float(_hall_skin)
   store32_f32(at,x,OFF_X) store32_f32(at,y,OFF_Y) store32_f32(at,z,OFF_Z)
   store32_f32(at,u,OFF_U) store32_f32(at,v,OFF_V) store32(at,color,OFF_C)
   store32_f32(at,_hall_time,OFF_U2)
   _hall_faces+=1
}

fn _tri(f64 ax,f64 ay,f64 az,int ca,f64 bx,f64 by,f64 bz,int cb,f64 cx,f64 cy,f64 cz,int cc) {
   if _hall_faces+3>SOLIDS { return }
   def f64 u=_hall_skin<0 ? 0.0 : 8.0*float(GRAIN),v=_hall_skin<0 ? 0.0 : 8.0*float(_hall_skin),ht=_hall_time
   mut ptr at=_hall_body+_hall_faces*64
   store32_f32(at,ax,OFF_X) store32_f32(at,ay,OFF_Y) store32_f32(at,az,OFF_Z) store32_f32(at,u,OFF_U) store32_f32(at,v,OFF_V) store32(at,ca,OFF_C) store32_f32(at,ht,OFF_U2)
   at+=64
   store32_f32(at,bx,OFF_X) store32_f32(at,by,OFF_Y) store32_f32(at,bz,OFF_Z) store32_f32(at,u,OFF_U) store32_f32(at,v,OFF_V) store32(at,cb,OFF_C) store32_f32(at,ht,OFF_U2)
   at+=64
   store32_f32(at,cx,OFF_X) store32_f32(at,cy,OFF_Y) store32_f32(at,cz,OFF_Z) store32_f32(at,u,OFF_U) store32_f32(at,v,OFF_V) store32(at,cc,OFF_C) store32_f32(at,ht,OFF_U2)
   _hall_faces+=3
}

;; How much light a surface takes: a lamp above and in front, a dim room.
fn _light(f64 nx,f64 ny,f64 nz) f64 {
   def f64 side=_hall_ez>_hall_oz ? 1.0 : -1.0
   def f64 k=-0.42*nx*side+0.74*ny+0.52*nz*side
   0.34+0.10*ny+(k>0.0 ? 0.72*k : 0.0)
}

;; A turned solid between two rings: radius and height below, then above.
fn _turned(f64 x,f64 z,f64 r0,f64 y0,f64 r1,f64 y1,int n,f64 r,f64 g,f64 b,f64 shade0=1.0,f64 shade1=1.0) {
   ;; The wall's own slope: outward and up.
   def f64 dr=r1-r0,dy=y1-y0,l=sqrt(dr*dr+dy*dy)+0.000001,out=dy/l,up=-dr/l
   for i in range(n) {
      def f64 a=TAU*float(i)/float(n),e=TAU*float(i+1)/float(n),ca=cos(a),sa=sin(a),ce=cos(e),se=sin(e)
      ;; Walls that face away are hidden by those that do not.
      def f64 mx=ca+ce,mz=sa+se,rm=(r0+r1)*0.25
      if mx*out*0.5*(_hall_ex-x-mx*rm)+up*(_hall_ey-(y0+y1)*0.5)+mz*out*0.5*(_hall_ez-z-mz*rm)<0.0 { continue }
      def f64 la=_light(ca*out,up,sa*out),le=_light(ce*out,up,se*out)
      def int a0=_tone(r*la*shade0,g*la*shade0,b*la*shade0),e0=_tone(r*le*shade0,g*le*shade0,b*le*shade0)
      def int a1=_tone(r*la*shade1,g*la*shade1,b*la*shade1),e1=_tone(r*le*shade1,g*le*shade1,b*le*shade1)
      _tri(x+r0*ca,y0,z+r0*sa,a0,x+r0*ce,y0,z+r0*se,e0,x+r1*ce,y1,z+r1*se,e1)
      _tri(x+r0*ca,y0,z+r0*sa,a0,x+r1*ce,y1,z+r1*se,e1,x+r1*ca,y1,z+r1*sa,a1)
   }
}

;; A turned solid with smooth sides. Each ring is [radius, height, glow,
;; scallop]; two rings at one place make a hard edge. The foot is at x,y,z and
;; the axis leans by ux,uy in the plane of the picture. `melt` picks what the
;; glow is: light from hot metal, or light out of water.
fn _lathe(f64 x,f64 y,f64 z,f64 ux,f64 uy,list rings,int n,f64 r,f64 g,f64 b,bool melt,f64 shine=0.0,f64 size=1.0) {
   def int last=rings.len-1
   for j in range(last) {
      def int before=j>0 ? j-1 : 0,after=j+2<=last ? j+2 : last
      def p0=rings[j],p1=rings[j+1],f0=rings[before],f1=rings[after]
      def f64 r0=float(p0[0])*size,h0=float(p0[1])*size,r1=float(p1[0])*size,h1=float(p1[1])*size
      def f64 dr=r1-r0,dh=h1-h0
      if dr*dr+dh*dh<0.0000001 { continue }
      ;; Slope at each ring: the mean of its two walls, or its own at an edge.
      def f64 br=r0-float(f0[0])*size,bh=h0-float(f0[1])*size,ar=float(f1[0])*size-r1,ah=float(f1[1])*size-h1
      def bool e0=br*br+bh*bh<0.0000001,e1=ar*ar+ah*ah<0.0000001
      def f64 l=sqrt(dr*dr+dh*dh),lb=sqrt(br*br+bh*bh)+0.0000001,la=sqrt(ar*ar+ah*ah)+0.0000001
      def f64 o0=dh/l+(e0 ? 0.0 : bh/lb),u0=-dr/l-(e0 ? 0.0 : br/lb),o1=dh/l+(e1 ? 0.0 : ah/la),u1=-dr/l-(e1 ? 0.0 : ar/la)
      def f64 k0=1.0/(sqrt(o0*o0+u0*u0)+0.0001),k1=1.0/(sqrt(o1*o1+u1*u1)+0.0001),w0=float(p0[2]),w1=float(p1[2]),s0=float(p0[3]),s1=float(p1[3])
      mut int ca0=0,ca1=0
      mut f64 ax=0.0,ay=0.0,az=0.0,bx=0.0,by=0.0,bz=0.0
      for i in range(n+1) {
         def f64 a=TAU*float(i)/float(n),c=cos(a),d=sin(a),wave=cos(a*12.0),q0=r0*(1.0+s0*wave),q1=r1*(1.0+s1*wave)
         def f64 cx=x+ux*h0+uy*q0*c,cy=y+uy*h0-ux*q0*c,cz=z+q0*d,dx=x+ux*h1+uy*q1*c,dy=y+uy*h1-ux*q1*c,dz=z+q1*d
         ;; A scallop turns the wall a little toward its hollows.
         def f64 t0=12.0*s0*sin(a*12.0),t1=12.0*s1*sin(a*12.0)
         def f64 c0=c*o0*k0-d*t0*0.5,d0=d*o0*k0+c*t0*0.5,c1=c*o1*k1-d*t1*0.5,d1=d*o1*k1+c*t1*0.5,v0=u0*k0,v1=u1*k1
         def int cc0=_stone(uy*c0+ux*v0,uy*v0-ux*c0,d0,r,g,b,w0,melt,shine),cc1=_stone(uy*c1+ux*v1,uy*v1-ux*c1,d1,r,g,b,w1,melt,shine)
         if i>0 {
            def f64 e=a-0.5*TAU/float(n),nc=cos(e)*dh/l,nd=sin(e)*dh/l,nv=-dr/l
            if (uy*nc+ux*nv)*(_hall_ex-(ax+dx)*0.5)+(uy*nv-ux*nc)*(_hall_ey-(ay+dy)*0.5)+nd*(_hall_ez-(az+dz)*0.5)>0.0 {
               _tri(ax,ay,az,ca0,cx,cy,cz,cc0,dx,dy,dz,cc1) _tri(ax,ay,az,ca0,dx,dy,dz,cc1,bx,by,bz,ca1)
            }
         }
         ax=cx ay=cy az=cz bx=dx by=dy bz=dz ca0=cc0 ca1=cc1
      }
   }
}

fn _stone(f64 nx,f64 ny,f64 nz,f64 r,f64 g,f64 b,f64 warm,bool melt,f64 shine) int {
   def f64 k=_light(nx,ny,nz)
   mut f64 hi=0.0
   if shine>0.0 {
      ;; The lamp's gleam, for an eye in front.
      def f64 side=_hall_ez>_hall_oz ? 1.0 : -1.0,h=high(0.0,-0.24*nx*side+0.50*ny+0.83*nz*side),h2=h*h,h8=h2*h2*h2*h2
      hi=shine*h8*h8*h2
   }
   if melt { return _tone(r*k+hi+0.98*warm,g*k+hi+0.34*warm*warm+0.10*warm,b*k+hi*1.1+0.05*warm) }
   _tone(r*k+hi+0.10*warm,g*k+hi+0.44*warm,b*k+hi+0.54*warm)
}

;; A river stone: a worn ball, lit by the lamp and by a fire at fx,fz. `glow`
;; is how strong that fire is now.
fn _rock(f64 x,f64 y,f64 z,f64 r,int seed,f64 fx,f64 fz,f64 glow) {
   _hall_skin=STONE
   def int n=14,m=7
   def f64 k=float(seed),long=1.0+0.30*_luck(seed,1),turn=TAU*_luck(seed,2),tint=0.80+0.40*_luck(seed,3)
   for j in range(m) {
      mut int c0=0,c1=0
      mut f64 ax=0.0,ay=0.0,az=0.0,bx=0.0,by=0.0,bz=0.0
      for i in range(n+1) {
         def f64 a=TAU*float(i)/float(n)
         for e in range(2) {
            def f64 h=-0.55+2.12*float(j+e)/float(m),ch=high(0.0,cos(h)),sh=sin(h)
            ;; Broad worn flats, found as slow waves over the ball.
            def f64 d=1.0+0.11*sin(a*2.0+k)+0.08*sin(a*3.0+h*2.0+k*2.1)+0.05*sin(h*4.0+a+k*0.7)
            def f64 da=0.22*cos(a*2.0+k)+0.24*cos(a*3.0+h*2.0+k*2.1)+0.05*cos(h*4.0+a+k*0.7),dh=0.16*cos(a*3.0+h*2.0+k*2.1)+0.20*cos(h*4.0+a+k*0.7)
            def f64 ca=cos(a+turn),sa=sin(a+turn)
            def f64 px=r*d*ch*ca,py=r*d*sh*0.72,pz=r*d*ch*sa*long
            mut f64 nx=ch*ca+da*sa+dh*sh*ca,ny=sh*1.35-dh*ch,nz=ch*sa-da*ca+dh*sh*sa
            def f64 l=sqrt(nx*nx+ny*ny+nz*nz)+0.0001
            nx/=l ny/=l nz/=l
            def f64 wx=fx-x-px,wz=fz-z-pz,w=sqrt(wx*wx+wz*wz+0.05),fire=high(0.0,(nx*wx+ny*0.25+nz*wz)/w+0.06)*glow
            ;; Dark where it meets the ash, and a fine mottle over all.
            def f64 lit=_light(nx,ny,nz)*(0.42+0.58*low(1.0,high(0.0,(sh+0.50)*1.3)))*tint*(0.88+0.24*_luck(seed+i%n,j+e+40))
            def int c=_tone(0.215*lit+1.05*fire,0.205*lit+0.40*fire,0.200*lit+0.10*fire)
            if e==0 {
               _hall_p0=x+px _hall_p1=y+py _hall_p2=z+pz _hall_pc=c
            } else {
               if i>0 {
                  _tri(ax,ay,az,c0,_hall_p0,_hall_p1,_hall_p2,_hall_pc,x+px,y+py,z+pz,c)
                  _tri(ax,ay,az,c0,x+px,y+py,z+pz,c,bx,by,bz,c1)
               }
               ax=_hall_p0 ay=_hall_p1 az=_hall_p2 c0=_hall_pc bx=x+px by=y+py bz=z+pz c1=c
            }
         }
      }
   }
   _hall_skin=-1
}

;; A split log from its foot to its head: ridged bark, charred and alight
;; toward the fire, with a pale sawn end.
fn _log(f64 x0,f64 y0,f64 z0,f64 x1,f64 y1,f64 z1,f64 r,int seed,f64 glow,f64 t) {
   _hall_skin=WOOD
   mut f64 ux=x1-x0,uy=y1-y0,uz=z1-z0
   def f64 l=sqrt(ux*ux+uy*uy+uz*uz)
   ux/=l uy/=l uz/=l
   ;; Two directions across it.
   def f64 h=sqrt(ux*ux+uz*uz)+0.0001,ax=uz/h,az=-ux/h,bx=uy*az,by=uz*ax-ux*az,bz=-uy*ax
   def int n=14,m=7
   for j in range(m) {
      def f64 q0=float(j)/float(m),q1=float(j+1)/float(m)
      for i in range(n) {
         def f64 a=TAU*float(i)/float(n),b=TAU*float(i+1)/float(n),mid=(a+b)*0.5,cm=cos(mid),sm=sin(mid)
         def f64 nx=ax*cm+bx*sm,ny=by*sm,nz=az*cm+bz*sm
         if nx*(_hall_ex-x0)+ny*(_hall_ey-y0)+nz*(_hall_ez-z0)<=0.0 { continue }
         def f64 ra=r*(0.88+0.20*_luck(seed,i%n)),rb=r*(0.88+0.20*_luck(seed,(i+1)%n))
         def int c0=_bark(nx,ny,nz,q0,seed,i,j,glow,t),c1=_bark(nx,ny,nz,q1,seed,i,j+1,glow,t)
         def f64 pax=(ax*cos(a)+bx*sin(a))*ra,pay=by*sin(a)*ra,paz=(az*cos(a)+bz*sin(a))*ra,pbx=(ax*cos(b)+bx*sin(b))*rb,pby=by*sin(b)*rb,pbz=(az*cos(b)+bz*sin(b))*rb
         def f64 sx=x0+ux*l*q0,sy=y0+uy*l*q0,sz=z0+uz*l*q0,ex=x0+ux*l*q1,ey=y0+uy*l*q1,ez=z0+uz*l*q1
         _tri(sx+pax,sy+pay,sz+paz,c0,sx+pbx,sy+pby,sz+pbz,c0,ex+pbx,ey+pby,ez+pbz,c1)
         _tri(sx+pax,sy+pay,sz+paz,c0,ex+pbx,ey+pby,ez+pbz,c1,ex+pax,ey+pay,ez+paz,c1)
         if j==0 {
            ;; Sawn foot: heartwood, a ring, then bark.
            def f64 k=_light(-ux,-uy,-uz)+0.15
            def int heart=_tone(0.62*k,0.40*k,0.21*k),ring=_tone(0.50*k,0.30*k,0.14*k)
            _tri(x0,y0,z0,heart,x0+pax*0.86,y0+pay*0.86,z0+paz*0.86,ring,x0+pbx*0.86,y0+pby*0.86,z0+pbz*0.86,ring)
            def int rim=_tone(0.16*k,0.09*k,0.05*k)
            _tri(x0+pax*0.86,y0+pay*0.86,z0+paz*0.86,rim,x0+pax,y0+pay,z0+paz,rim,x0+pbx,y0+pby,z0+pbz,rim)
            _tri(x0+pax*0.86,y0+pay*0.86,z0+paz*0.86,rim,x0+pbx,y0+pby,z0+pbz,rim,x0+pbx*0.86,y0+pby*0.86,z0+pbz*0.86,rim)
         }
      }
   }
   _hall_skin=-1
}

fn _bark(f64 nx,f64 ny,f64 nz,f64 q,int seed,int i,int j,f64 glow,f64 t) int {
   def f64 k=_light(nx,ny,nz)*(0.70+0.45*_luck(seed+i,3)),char=low(1.0,high(0.0,(q-0.18)*2.4)),keep=1.0-0.86*char
   ;; Embers breathe along the ridges that have burnt through.
   def f64 vein=_luck(seed*3+i,j+20),hot=vein>0.52 && q>0.30 ? (vein-0.52)*2.0*char*(0.55+0.45*sin(t*2.1+float(i*3+j)))*glow*1.6 : 0.0
   ;; And the wood near the fire takes its light.
   def f64 near=0.16*glow*(0.3+q)*high(0.0,0.4+ny)
   _tone(0.34*k*keep+near+0.95*hot,0.19*k*keep+near*0.42+0.30*hot,0.10*k*keep+near*0.12+0.05*hot)
}

;; A soft band between two points, clear at both edges: water in a line.
fn _strand(f64 x0,f64 y0,f64 z0,f64 x1,f64 y1,f64 z1,f64 w0,f64 w1,int c0,int c1) {
   if _hall_verts+12>CAPACITY { return }
   def f64 dx=x1-x0,dy=y1-y0,dz=z1-z0,ex=_hall_ex-x1,ey=_hall_ey-y1,ez=_hall_ez-z1
   def f64 nx=dy*ez-dz*ey,ny=dz*ex-dx*ez,nz=dx*ey-dy*ex,n=sqrt(nx*nx+ny*ny+nz*nz)
   if n<0.0000001 { return }
   def int k0=c0&0xffffff,k1=c1&0xffffff
   for s in range(2) {
      def f64 q=(s==0 ? 1.0 : -1.0)/n,ox=nx*q,oy=ny*q,oz=nz*q
      _point(x0,y0,z0,0.0,0.0,c0) _point(x1,y1,z1,0.0,0.0,c1) _point(x1+ox*w1,y1+oy*w1,z1+oz*w1,0.0,0.0,k1)
      _point(x0,y0,z0,0.0,0.0,c0) _point(x1+ox*w1,y1+oy*w1,z1+oz*w1,0.0,0.0,k1) _point(x0+ox*w0,y0+oy*w0,z0+oz*w0,0.0,0.0,k0)
   }
}

;; Water in a round basin, worked out per pixel. `land` is where a fall comes
;; down, as a share of the radius; below 0 the water is only stirred by rain.
fn _pool(f64 x,f64 y,f64 z,f64 radius,f64 r,f64 g,f64 b,f64 land,f64 t) {
   def int variant=(_hall_ez<z ? 1 : 0)+(land<0.0 ? 2 : 0)
   _quad(x,y,z,radius,0.0,0.0,0.0,0.0,radius,BASIN,variant,_tone(r,g,b,high(0.02,land)),0.0,1.0,0.0,radius)
}

;; The dish's lip: up the outside, over, and down to the water.
fn _lip(f64 x,f64 y,f64 z,int detail) {
   def int n=detail==0 ? 48 : 24
   _turned(x,z,0.735,y-0.092,0.745,y+0.020,n,0.30,0.34,0.41,0.7,1.0) _turned(x,z,0.745,y+0.020,0.735,y+0.034,n,0.46,0.52,0.60)
   _turned(x,z,0.735,y+0.034,0.710,y+0.034,n,0.46,0.52,0.60) _turned(x,z,0.710,y+0.034,0.695,y-0.004,n,0.26,0.30,0.37)
}

;; Heaps of soft puffs, drawn far to near. `flash` lights those round fx.
fn _cloud(f64 x,f64 y,f64 z,f64 w,f64 h,f64 r,f64 g,f64 b,f64 t,f64 flash,f64 fx,int detail) {
   def int n=detail==0 ? 58 : (detail==1 ? 34 : 18)
   for i in range(n) {
      ;; Even points on a ball, pressed flat below.
      def f64 v=1.0-2.0*(float(i)+0.5)/float(n),a=float(i)*2.39996+0.05*sin(t*0.3+float(i)),q=sqrt(1.0-v*v)*(0.72+0.28*_luck(i,91))
      def f64 px=x+w*q*cos(a),py=y+h*(v>0.0 ? v*(0.75+0.45*_luck(i,92)) : v*0.34)+0.012*sin(t*0.6+float(i)*1.7),pz=z+w*0.72*q*sin(a)
      def f64 dx=_hall_ex-px,dy=_hall_ey-py,dz=_hall_ez-pz,d=dx*dx+dy*dy+dz*dz
      mut int k=i
      while k>0 && read_f(_hall_path,(k-1)*2+1)<d {
         write_f(_hall_path,k*2,read_f(_hall_path,(k-1)*2)) write_f(_hall_path,k*2+1,read_f(_hall_path,(k-1)*2+1))
         k-=1
      }
      write_f(_hall_path,k*2,float(i)) write_f(_hall_path,k*2+1,d)
   }
   for s in range(n) {
      def int i=int(read_f(_hall_path,s*2))
      def f64 v=1.0-2.0*(float(i)+0.5)/float(n),a=float(i)*2.39996+0.05*sin(t*0.3+float(i)),q=sqrt(1.0-v*v)*(0.72+0.28*_luck(i,91))
      def f64 px=x+w*q*cos(a),py=y+h*(v>0.0 ? v*(0.75+0.45*_luck(i,92)) : v*0.34)+0.012*sin(t*0.6+float(i)*1.7),pz=z+w*0.72*q*sin(a)
      ;; The belly is in shade, the crown takes the light.
      def f64 lit=0.58+0.42*low(1.0,high(0.0,(v+0.55)*0.8)),near=high(0.0,1.0-3.2*((px-fx)*(px-fx)+(pz-z)*(pz-z)))*flash
      _puff(px,py,pz,w*(0.34+0.16*_luck(i,93)+0.024*sin(t*0.81+float(i)*1.2))*(detail==2 ? 1.25 : 1.0),_tone(r*lit+0.75*near,g*lit+0.80*near,b*lit+1.0*near,0.96),i%23)
   }
}

;; A crown thrown up by one landing drop, `s` from 0 to 1.
fn _crown(f64 x,f64 y,f64 z,f64 a,f64 s,f64 size) {
   for k in range(6) {
      def f64 b=a+TAU*float(k)/6.0,o=size*(0.12+0.62*s),h=size*2.4*s*(1.0-s)*(0.75+0.5*_luck(k,int(a*50.0)+7)),c=cos(b),d=sin(b)
      ;; The wall still ties each bead to the water while it rises.
      if s<0.62 { _strand(x+o*0.72*c,y,z+o*0.72*d,x+o*c,y+h,z+o*d,size*0.10,size*0.045,_tone(0.66,0.86,1.0,0.55*(1.0-s)),_tone(0.90,0.97,1.0,0.85)) }
      _drop(x+o*c,y+h+0.006,z+o*d,0.05*c,0.2-0.4*s,0.05*d,size*0.075,size*0.17,1.0-s*0.4)
   }
}

fn _solid(int shape,f64 x,f64 y,f64 z,f64 r,int side,int color) { _facing(x,y,z,r,SOLID,shape*2+side,color,1.16) }

;; ---- Light and space ---------------------------------------------------------
fn _hologram(f64 x,f64 z,f64 y,int side,f64 t) {
   ;; The cone of light out of the projector, open at the top.
   def f64 beat=0.85+0.15*sin(t*23.0)*sin(t*7.0)
   def int foot=_tone(0.20,0.80,1.0,0.30*beat),top=_tone(0.20,0.80,1.0,0.0)
   for i in range(20) {
      def f64 a=TAU*float(i)/20.0,b=TAU*float(i+1)/20.0
      def f64 ax=cos(a),az=sin(a),bx=cos(b),bz=sin(b)
      _point(x+0.19*ax,y+0.12,z+0.19*az,0.0,0.0,foot) _point(x+0.19*bx,y+0.12,z+0.19*bz,0.0,0.0,foot) _point(x+0.62*bx,y+0.95,z+0.62*bz,0.0,0.0,top)
      _point(x+0.19*ax,y+0.12,z+0.19*az,0.0,0.0,foot) _point(x+0.62*bx,y+0.95,z+0.62*bz,0.0,0.0,top) _point(x+0.62*ax,y+0.95,z+0.62*az,0.0,0.0,top)
   }
   _solid(0,x,1.68+0.03*sin(t*1.1),z,0.72,side,_tone(0.16,0.72,1.0))
   _glow(x,y+0.14,z,0.42,_tone(0.25,0.85,1.0,0.55*beat))
}

fn _dissolve(f64 x,f64 z,int side,f64 t,int detail) {
   _solid(1,x,1.62,z,0.76,side,_tone(0.74,0.30,0.16))
   ;; Embers rise while the edge is burning, none when the urn is whole.
   def f64 cut=0.5-0.62*cos(t*0.62),busy=low(1.0,high(0.0,cut*4.0))*low(1.0,high(0.0,(1.08-cut)*4.0))
   for i in range(30>>detail) {
      def f64 phase=t*(0.35+0.3*_luck(i,1))+_luck(i,2),age=_part(phase)
      def int n=int(phase)
      def f64 a=TAU*_luck(i+n*7,3),h=_luck(i+n*7,4),r=0.26*(1.0-age*0.2)
      def f64 px=x+r*cos(a)+0.10*sin(t*2.0+float(i)),py=1.15+0.85*h+0.75*age,pz=z+r*sin(a)+0.08*cos(t*1.7+float(i))
      def f64 heat=(1.0-age)*busy
      _glow(px,py,pz,0.012+0.022*heat,_tone(1.0,0.35+0.45*heat,0.08+0.25*heat,heat))
   }
}

fn _shield(f64 x,f64 z,int side,f64 face,f64 t) {
   def int slot=int(t/1.7)
   def f64 left=1.7*float(slot+1)-t
   ;; The next hit point, as hallShield computes it.
   def f64 k=float(slot+1)
   def f64 hx=sin(k*2.4),hy=0.55*cos(k*1.7),hz=1.15*face,l=sqrt(hx*hx+hy*hy+hz*hz)
   _glow(x,1.62,z,0.42,_tone(1.0,0.62,0.22,0.55+0.10*sin(t*3.0)))
   _facing(x,1.62,z,0.78,SHIELD,side,_tone(0.16,0.62,1.0),1.12)
   if left<0.20 {
      def f64 a=0.75+left*7.0,b=a+0.35
      _line(x+hx/l*b,1.62+hy/l*b,z+hz/l*b,x+hx/l*a,1.62+hy/l*a,z+hz/l*a,0.05,_tone(1.0,0.35,0.25,0.0),_tone(1.0,0.45,0.30,1.0))
      _glow(x+hx/l*a,1.62+hy/l*a,z+hz/l*a,0.10,_tone(1.0,0.5,0.35,0.9))
   }
}

fn _portal(f64 x,f64 z,int side,f64 face,f64 t,int detail) {
   def f64 r=0.80*(1.0+0.07*_hall_near+0.12*_hall_shot),cy=1.78
   _quad(x,cy,z,r*1.12*face,0.0,0.0,0.0,r*1.12,0.0,PANE,side,_tone(0.72,0.34,1.0),0.0,0.0,face,0.0,1.12)
   ;; Sparks leave the rim along it, then fall.
   for i in range(46>>detail) {
      def f64 phase=t*(0.9+0.5*_luck(i,1))+_luck(i,2),age=_part(phase)
      def int n=int(phase)
      def f64 a=t*2.2+TAU*_luck(i+n*3,3),c=cos(a),s=sin(a),v=0.55+0.5*_luck(i+n*3,4),out=0.90*r
      def f64 px=x+(out+0.22*age)*c-s*v*age,py=cy+(out+0.22*age)*s+c*v*age-0.9*age*age,pz=z+face*(0.03+0.25*age*_luck(i,5))
      def f64 vx=0.22*c-s*v,vy=0.22*s+c*v-1.8*age
      _line(px-vx*0.055,py-vy*0.055,pz,px,py,pz,0.017,_tone(1.0,0.30,0.05,0.0),_tone(1.0,0.72-0.35*age,0.30-0.2*age,(1.0-age)*(1.0-age)))
   }
}

;; A bolt through the room itself. Halving the line again and again, each
;; middle pushed aside less than the last, gives the path a spark takes.
fn _bolt(f64 x0,f64 y0,f64 z0,f64 x1,f64 y1,f64 z1,int levels,int seed,f64 stray,f64 light,f64 wide) {
   def int n=1<<levels
   write_f(_hall_path,0,x0) write_f(_hall_path,1,y0) write_f(_hall_path,2,z0)
   write_f(_hall_path,n*3,x1) write_f(_hall_path,n*3+1,y1) write_f(_hall_path,n*3+2,z1)
   mut int step=n
   mut f64 push=stray
   while step>1 {
      def int half=step/2
      mut int i=half
      while i<n {
         def int a=(i-half)*3,b=(i+half)*3
         write_f(_hall_path,i*3,0.5*(read_f(_hall_path,a)+read_f(_hall_path,b))+push*(_luck(seed+i,step+1)-0.5))
         write_f(_hall_path,i*3+1,0.5*(read_f(_hall_path,a+1)+read_f(_hall_path,b+1))+push*0.35*(_luck(seed+i,step+2)-0.5))
         write_f(_hall_path,i*3+2,0.5*(read_f(_hall_path,a+2)+read_f(_hall_path,b+2))+push*(_luck(seed+i,step+3)-0.5))
         i+=step
      }
      push*=0.56 step=half
   }
   ;; Violet air round it first, then the white channel.
   for pass in range(2) {
      for i in range(n) {
         def f64 q=1.0-0.55*float(i)/float(n),w=wide*q*(pass==0 ? 7.0 : 1.0),p=light*(pass==0 ? 0.30 : 1.0)
         def int c=pass==0 ? _tone(0.44,0.40,1.0,p*q) : _tone(0.95,0.96,1.0,p)
         _strand(read_f(_hall_path,i*3),read_f(_hall_path,i*3+1),read_f(_hall_path,i*3+2),read_f(_hall_path,i*3+3),read_f(_hall_path,i*3+4),read_f(_hall_path,i*3+5),w,w,c,c)
      }
   }
}

;; One storm: a dark cloud, rain in the wind and bolts that find the dish.
fn _storm(f64 x,f64 z,f64 y,f64 t,int detail) {
   def f64 roof=2.46,floor_y=y+0.092,beat=t*(0.85+0.5*_hall_near)
   def int slot=int(beat)
   def f64 age=beat-float(slot),fx=x+0.62*(_luck(slot,3)-0.5),fz=z+0.40*(_luck(slot,4)-0.5)
   ;; A strike flickers two or three times and is gone in a third of a second.
   mut f64 flash=0.0
   if age<0.34 && _luck(slot,1)>0.18 { flash=(1.0-age/0.34)*(_luck(slot,int(age*42.0)+9)>0.34 ? 1.0 : 0.35) }
   ;; Between strikes something still stirs inside.
   def int stir=int(t*6.0)
   def f64 glow=high(flash,_luck(stir/5,17)>0.5 ? 0.42*_luck(stir,18) : 0.0),lift=high(_hall_shot*_luck(int(t*26.0),19),glow)
   _lip(x,floor_y,z,detail)
   _pool(x,floor_y,z,0.70,0.022+0.10*flash,0.040+0.12*flash,0.075+0.24*flash,-1.0,t)
   _shower(x,z,floor_y,roof-0.12,0.60,120>>detail,t,1.15,-0.16,0.95,detail)
   if flash>0.0 || _hall_shot>0.55 {
      def f64 p=high(flash,_hall_shot),hx=x+0.60*(_luck(slot,5)-0.5),hz=z+0.60*(_luck(slot,6)-0.5)
      _bolt(fx,roof-0.10,fz,hx,floor_y,hz,5,slot*37,0.46,low(1.0,p*1.6),0.013)
      ;; Two limbs that die in the air.
      for k in range(2) {
         def f64 h=0.30+0.28*float(k),mx=fx+(hx-fx)*h,mz=fz+(hz-fz)*h,my=roof-0.10+(floor_y-roof+0.10)*h,way=k==0 ? 1.0 : -1.0
         _bolt(mx,my,mz,mx+way*(0.22+0.20*_luck(slot,k+7)),my-0.30-0.18*_luck(slot,k+9),mz+0.3*(_luck(slot,k+11)-0.5),4,slot*37+k*400+300,0.24,low(1.0,p*1.1),0.0065)
      }
      _glow(hx,floor_y+0.03,hz,0.34,_tone(0.62,0.66,1.0,0.80*p))
      _glow(x,1.55,z,1.15,_tone(0.40,0.40,1.0,0.26*p))
   }
   if _hall_near>0.25 && detail==0 {
      ;; Up close, thin arcs crawl along the cloud's belly.
      def int s=int(t*5.0)
      def f64 a=TAU*_luck(s,21),p=0.6*_hall_near*(1.0-t*5.0+float(s))
      _bolt(x+0.45*cos(a),roof-0.14,z+0.30*sin(a),x+0.55*cos(a+1.1),roof-0.24,z+0.36*sin(a+1.1),4,s*13+5,0.16,p,0.0035)
   }
   _cloud(x,roof+0.02,z,0.66,0.34,0.44,0.50,0.64,t,1.35*lift,fx,detail)
}

;; ---- Fire and force ----------------------------------------------------------
fn _lasers(f64 x,f64 z,f64 y,f64 face,f64 t) {
   for i in range(6) {
      def f64 k=float(i),a=y+0.18+0.23*k,b=y+0.75+0.62*sin(t*0.55+k*0.9),dz=0.045*(k-2.5)
      def int c=i%2==0 ? _tone(1.0,0.12,0.16,0.95) : _tone(0.10,1.0,0.42,0.95)
      _line(x-0.73,a,z+dz,x+0.73,b,z-dz,0.050,c,c,k)
      for e in range(2) { _glow(e==0 ? x-0.73 : x+0.73,e==0 ? a : b,e==0 ? z+dz : z-dz,0.075,c) }
   }
   ;; A fan from below that sweeps through the threads.
   for i in range(5) {
      def f64 a=(float(i)-2.0)*0.20+0.30*sin(t*0.9),c=cos(a),s=sin(a)
      _line(x,y+0.03,z+face*0.12,x+1.45*s,y+0.03+1.45*c,z+face*0.12,0.040,_tone(0.25,0.55,1.0,0.95),_tone(0.25,0.55,1.0,0.0),t)
   }
   _glow(x,y+0.05,z+face*0.12,0.16,_tone(0.35,0.62,1.0,0.9))
   for i in range(5) {
      def f64 q=float(i)*1.3
      _puff(x+0.55*sin(t*0.17+q*2.0),y+0.35+0.22*float(i),z+0.15*cos(t*0.2+q),0.42,_tone(0.55,0.62,0.80,0.055),i+3)
   }
}

fn _orbits(f64 x,f64 z,f64 t,int detail) {
   def f64 cy=1.62
   def int n=detail==0 ? 30 : (detail==1 ? 18 : 10)
   _glow(x,cy,z,0.46+0.04*sin(t*2.6),_tone(0.62,0.32,1.0,0.80))
   _glow(x,cy,z,0.17,_tone(1.0,0.92,1.0,1.0))
   for k in range(3) {
      def f64 lean=0.35+1.0472*float(k),cl=cos(lean),sl=sin(lean),speed=2.1+0.35*float(k),size=0.62+0.07*float(k)
      def f64 r=k==0 ? 0.35 : (k==1 ? 1.0 : 0.95),g=k==0 ? 0.85 : (k==1 ? 0.45 : 0.80),b=k==0 ? 1.0 : (k==1 ? 0.80 : 0.30)
      mut f64 px=0.0,py=0.0,pz=0.0
      for i in range(n+1) {
         def f64 q=float(i)/float(n),a=t*speed+float(k)*2.1-(1.0-q)*2.6
         def f64 u=size*cos(a),w=size*sin(a),wave=0.04*sin(a*5.0)
         def f64 qx=x+u*cl-w*0.42*sl,qy=cy+u*sl+w*0.42*cl+wave,qz=z+w*0.88
         if i>0 { _line(px,py,pz,qx,qy,qz,0.022+0.095*q,_tone(r,g,b,q*q*0.9-0.05),_tone(r,g,b,q*q*0.95)) }
         px=qx py=qy pz=qz
      }
      _glow(px,py,pz,0.17,_tone(r,g,b,1.0))
      ;; Dust that drops out of the trail.
      for i in range(22>>detail) {
         def f64 phase=t*0.7+_luck(i,k+60),age=_part(phase),a=(t-age/0.7)*speed+float(k)*2.1,u=size*cos(a),w=size*sin(a)
         def f64 tw=0.5+0.5*sin(t*19.0+float(i)*4.0)
         _glow(x+u*cl-w*0.42*sl+0.05*sin(float(i)*3.0),cy+u*sl+w*0.42*cl-0.32*age*age,z+w*0.88,0.026*(1.0-age*0.5),_tone(r,g,b,(1.0-age)*(0.4+0.6*tw)))
      }
   }
}

fn _fireworks(f64 x,f64 z,f64 y,f64 t,int detail) {
   for k in range(3) {
      def f64 phase=t/2.7+float(k)/3.0
      def int n=int(phase)
      def f64 age=(phase-float(n))*2.7
      def int seed=n*13+k*101
      def f64 ox=(_luck(seed,1)-0.5)*0.9,oy=1.85+0.55*_luck(seed,2),oz=(_luck(seed,3)-0.5)*0.4
      def f64 hue=_luck(seed,4)*TAU,cr=0.56+0.46*cos(hue),cg=0.52+0.46*cos(hue-2.1),cb=0.56+0.46*cos(hue-4.2)
      if age<0.75 {
         def f64 q=age/0.75,up=1.0-(1.0-q)*(1.0-q),py=y+0.06+(oy-y-0.06)*up,wob=0.02*sin(age*40.0)
         _line(x+ox*q*0.92+wob,py-0.30*(1.0-q)-0.04,z+oz*q*0.92,x+ox*q,py,z+oz*q,0.030,_tone(1.0,0.55,0.15,0.0),_tone(1.0,0.86,0.55,1.0))
         _glow(x+ox*q,py,z+oz*q,0.06,_tone(1.0,0.85,0.55,0.9))
         continue
      }
      def f64 q=(age-0.75)/1.95,fade=(1.0-q)*(1.0-q),reach=0.86*(1.0-exp(-q*4.2))
      if q<0.10 { _glow(x+ox,oy,z+oz,0.42,_tone(1.0,0.96,0.88,0.9*(1.0-q/0.10))) }
      _glow(x+ox,oy,z+oz,1.0,_tone(cr,cg,cb,0.20*fade))
      ;; All stars start in one point: let the flash cover them there.
      if q<0.045 { continue }
      def int count=96>>detail
      for i in range(count) {
         ;; Even points on a ball: every star flies its own way.
         def f64 h=1.0-2.0*(float(i)+0.5)/float(count),a=float(i)*2.39996+float(seed),w=sqrt(1.0-h*h),pace=0.80+0.25*_luck(seed+i,6)
         def f64 dx=w*cos(a)*pace,dy=h*pace,dz=w*sin(a)*pace,fall=0.55*q*q
         def f64 r1=reach,r0=reach*(1.0-0.42*(1.0-q))
         def f64 tw=q>0.45 ? 0.35+0.65*_luck(seed+i,int(t*18.0)) : 1.0
         _line(x+ox+dx*r0,oy+dy*r0-fall*0.8,z+oz+dz*r0,x+ox+dx*r1,oy+dy*r1-fall,z+oz+dz*r1,0.042,_tone(cr,cg,cb,0.0),_tone(cr,cg,cb,low(1.0,1.5*fade)*tw))
         if i%2==0 { _glow(x+ox+dx*r1,oy+dy*r1-fall,z+oz+dz*r1,0.050,_tone(0.4+0.6*cr,0.4+0.6*cg,0.4+0.6*cb,low(1.0,1.6*fade)*tw)) }
      }
   }
}

;; A lump of coal, dark on top and lit from below by its neighbours.
fn _coal(f64 x,f64 y,f64 z,f64 r,f64 heat) {
   _hall_skin=COAL
   def int low_c=_heat(heat+0.28),mid=_heat(heat*0.75),top=_tone(0.10+0.30*heat,0.055+0.05*heat,0.050)
   for i in range(6) {
      def f64 a=TAU*float(i)/6.0+x*40.0,b=a+TAU/6.0,ra=r*(0.85+0.3*_luck(i,int(x*900.0))),rb=r*(0.85+0.3*_luck((i+1)%6,int(x*900.0)))
      _tri(x+ra*cos(a),y,z+ra*sin(a),low_c,x+rb*cos(b),y,z+rb*sin(b),low_c,x+rb*0.8*cos(b),y+r*0.62,z+rb*0.8*sin(b),mid)
      _tri(x+ra*cos(a),y,z+ra*sin(a),low_c,x+rb*0.8*cos(b),y+r*0.62,z+rb*0.8*sin(b),mid,x+ra*0.8*cos(a),y+r*0.62,z+ra*0.8*sin(a),mid)
      _tri(x+ra*0.8*cos(a),y+r*0.62,z+ra*0.8*sin(a),mid,x+rb*0.8*cos(b),y+r*0.62,z+rb*0.8*sin(b),mid,x,y+r*0.95,z,top)
   }
   _hall_skin=-1
}

fn _campfire(f64 x,f64 z,f64 y,f64 t,int detail) {
   def f64 beat=0.85+0.10*sin(t*9.0)+0.05*sin(t*23.0),r=0.98*(1.0+0.05*_hall_near+0.28*_hall_shot)
   for i in range(6>>detail) {
      def f64 q=_part(t*0.13+float(i)/6.0)
      _puff(x+0.14*sin(t*0.5+float(i)*2.0)*q+(0.20+0.15*sin(t*0.73))*q*q,y+1.15+1.25*q,z+0.10*cos(t*0.4+float(i)),0.12+0.34*q,_tone(0.24,0.22,0.24,0.30*(1.0-q)*low(1.0,q*4.0)),i*5+1)
   }
   def f64 toward=_hall_ez>z ? 1.0 : -1.0,lit=beat*(1.0+0.6*_hall_shot)
   _glow(x,y+0.42,z,1.15,_tone(1.0,0.40,0.09,0.30*beat))
   ;; Light it throws on the plinth round it.
   _quad(x,y+0.026,z,0.95,0.0,0.0,0.0,0.0,0.82,3,0,_tone(1.0,0.36,0.07,0.55*beat),0.0,1.0,0.0)
   for i in range(11) {
      def f64 a=TAU*(float(i)+0.25*_luck(i,21))/11.0,q=0.585+0.03*_luck(i,22)
      _rock(x+q*cos(a),y+0.055,z+q*0.94*sin(a),0.105+0.040*_luck(i,23),i*31+5,x,z,0.62*lit)
   }
   for i in range(44>>detail) {
      def f64 a=float(i)*2.39996,q=0.40*sqrt((float(i)+0.5)/44.0)
      _coal(x+q*cos(a),y+0.02,z+q*sin(a),0.042+0.026*_luck(i,87),0.22+0.16*lit+0.21*sin(t*1.7+float(i)*2.0)*sin(t*0.6+float(i)))
   }
   ;; Six split logs lean on each other over the coals.
   for i in range(6) {
      def f64 a=TAU*float(i)/6.0+0.35,o=0.43+0.05*_luck(i,24),c=cos(a),d=sin(a),e=0.055
      _log(x+o*c,y+0.075,z+o*d,x-e*c+0.02*d,y+0.40+0.07*_luck(i,25),z-e*d-0.02*c,0.050+0.012*_luck(i,26),i*17+3,lit,t)
   }
   ;; The flame itself has depth: the shader walks through it. The card
   ;; stands in front of the logs, whose light it shares.
   _facing(x,y+0.86*r,z,r,VOLUME,0,_tone(1.0,1.0,1.0),1.05,0.40)
   ;; White heat low in the middle.
   _glow(x,y+0.16,z+toward*0.14,0.30,_tone(1.0,0.66,0.22,0.42*beat))
   for i in range(30>>detail) {
      def f64 phase=t*(0.36+0.26*_luck(i,1))+_luck(i,2),age=_part(phase)
      def int n=int(phase)
      def f64 a=TAU*_luck(i+n*5,3),q=0.06+0.24*_luck(i+n*5,4)*(0.3+age),heat=1.0-age
      ;; Sparks curl on the rising air; each is a short streak.
      def f64 px=x+q*cos(a+age*3.0)+0.10*age*sin(t*2.4+float(i)),py=y+0.30+1.9*age*(1.55-0.55*age),pz=z+q*sin(a+age*3.0)+0.14*age*age*cos(t*0.73)
      _line(px-0.010*sin(a),py-0.045*heat,pz-0.008*cos(a),px,py,pz,0.016+0.016*heat,_tone(1.0,0.30,0.05,0.0),_tone(1.0,0.45+0.40*heat,0.12+0.3*heat,heat*low(1.0,age*9.0)))
   }
}

;; Profiles, as [radius, height, glow, scallop].
mut list _hall_pot=[],_hall_ladle=[],_hall_base=[],_hall_bowl=[]

fn _pot() list {
   if _hall_pot.len==0 {
      _hall_pot=[[0.40,0.075,0.34,0.0],[0.52,0.095,0.24,0.0],[0.62,0.155,0.12,0.0],[0.685,0.235,0.05,0.0],[0.712,0.320,0.02,0.0],[0.714,0.375,0.02,0.0],
         [0.714,0.375,0.02,0.0],[0.732,0.380,0.02,0.0],[0.732,0.380,0.02,0.0],[0.732,0.450,0.02,0.0],[0.732,0.450,0.02,0.0],[0.706,0.456,0.02,0.0],[0.706,0.456,0.02,0.0],
         [0.690,0.500,0.03,0.0],[0.705,0.528,0.04,0.0],[0.742,0.545,0.05,0.0],[0.756,0.572,0.06,0.0],[0.742,0.600,0.09,0.0],[0.700,0.612,0.18,0.0],[0.655,0.600,0.36,0.0],[0.622,0.565,0.62,0.0],[0.604,0.495,1.0,0.0]]
   }
   _hall_pot
}

fn _ladle() list {
   if _hall_ladle.len==0 {
      _hall_ladle=[[0.001,0.0,0.10,0.0],[0.12,0.006,0.10,0.0],[0.175,0.030,0.08,0.0],[0.210,0.090,0.04,0.0],[0.228,0.180,0.03,0.0],[0.233,0.265,0.03,0.0],
         [0.233,0.265,0.03,0.0],[0.246,0.268,0.03,0.0],[0.246,0.268,0.03,0.0],[0.246,0.332,0.03,0.0],[0.246,0.332,0.03,0.0],[0.236,0.336,0.04,0.0],[0.236,0.336,0.04,0.0],
         [0.240,0.375,0.08,0.0],[0.260,0.392,0.12,0.0],[0.266,0.412,0.18,0.0],[0.252,0.430,0.34,0.0],[0.222,0.430,0.70,0.0],[0.202,0.405,0.95,0.0],[0.190,0.34,1.0,0.0]]
   }
   _hall_ladle
}

;; A round-headed rivet on a wall that faces nx,ny,nz.
fn _stud(f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,f64 r) {
   _hall_skin=IRON
   def f64 h=sqrt(nx*nx+nz*nz)+0.0001,ax=nz/h,az=-nx/h,bx=ny*az,by=nz*ax-nx*az,bz=-ny*ax
   def int top=_stone(nx,ny+0.35,nz,0.20,0.20,0.23,0.03,true,0.5)
   for i in range(7) {
      def f64 a=TAU*float(i)/7.0,b=TAU*float(i+1)/7.0,c=cos(a),s=sin(a),d=cos(b),e=sin(b)
      def int c0=_stone(ax*c+bx*s,by*s,az*c+bz*s,0.15,0.15,0.17,0.03,true,0.0),c1=_stone(ax*d+bx*e,by*e,az*d+bz*e,0.15,0.15,0.17,0.03,true,0.0)
      _tri(x+r*(ax*c+bx*s),y+r*by*s,z+r*(az*c+bz*s),c0,x+r*(ax*d+bx*e),y+r*by*e,z+r*(az*d+bz*e),c1,x+nx*r*0.6,y+ny*r*0.6,z+nz*r*0.6,top)
   }
   _hall_skin=-1
}

;; An iron ring that hangs in the plane across x.
fn _ring(f64 x,f64 y,f64 z,f64 big,f64 thick,f64 way,int detail) {
   _hall_skin=IRON
   def int n=detail==0 ? 20 : 12,m=detail==0 ? 8 : 5
   for i in range(n) {
      def f64 a=TAU*float(i)/float(n),b=TAU*float(i+1)/float(n),ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
      for j in range(m) {
         def f64 e=TAU*float(j)/float(m),f=TAU*float(j+1)/float(m),ce=cos(e),se=sin(e),cf=cos(f),sf=sin(f)
         ;; Leans out a little under its own weight.
         def f64 ra=big+thick*ce,rb=big+thick*cf,la=way*0.25*(1.0-ca)*big*0.5,lb=way*0.25*(1.0-cb)*big*0.5
         def int c0=_stone(se,ca*ce,sa*ce,0.17,0.17,0.20,0.04,true,0.6),c1=_stone(sf,cb*cf,sb*cf,0.17,0.17,0.20,0.04,true,0.6)
         _tri(x+la+thick*se,y+ra*ca,z+ra*sa,c0,x+lb+thick*se,y+ra*cb,z+ra*sb,c0,x+lb+thick*sf,y+rb*cb,z+rb*sb,c1)
         _tri(x+la+thick*se,y+ra*ca,z+ra*sa,c0,x+lb+thick*sf,y+rb*cb,z+rb*sb,c1,x+la+thick*sf,y+rb*ca,z+rb*sa,c1)
      }
   }
   _hall_skin=-1
}

fn _heat(f64 k,f64 a=1.0) int {
   ;; Dull red, orange, yellow, near white.
   def f64 q=low(1.0,high(0.0,k))
   _tone(0.34+1.9*q,0.035+1.05*q*q+0.16*q,0.012+0.62*q*q*q*q,a)
}

;; A bubble in the melt: dark skin at the foot, bright where it thins.
fn _blister(f64 x,f64 y,f64 z,f64 r,f64 ripe) {
   _hall_skin=MELT
   for j in range(4) {
      def f64 e0=0.3927*float(j),e1=0.3927*float(j+1),y0=sin(e0),y1=sin(e1),r0=cos(e0),r1=cos(e1)
      def int c0=_heat(0.12+0.50*y0+0.28*ripe),c1=_heat(0.12+0.50*y1+0.28*ripe)
      for i in range(12) {
         def f64 a=TAU*float(i)/12.0,b=TAU*float(i+1)/12.0
         _tri(x+r*r0*cos(a),y+r*0.38*y0,z+r*r0*sin(a),c0,x+r*r0*cos(b),y+r*0.38*y0,z+r*r0*sin(b),c0,x+r*r1*cos(b),y+r*0.38*y1,z+r*r1*sin(b),c1)
         if j<3 { _tri(x+r*r0*cos(a),y+r*0.38*y0,z+r*r0*sin(a),c0,x+r*r1*cos(b),y+r*0.38*y1,z+r*r1*sin(b),c1,x+r*r1*cos(a),y+r*0.38*y1,z+r*r1*sin(a),c1) }
      }
   }
   _hall_skin=-1
}

;; The melt slides over the lip and falls in one round rope: thick and slow
;; at the lip, thinner as it gains speed, wide again where it lands.
fn _pour(f64 x,f64 y,f64 z,f64 floor_y,f64 t,int detail) {
   _hall_skin=MELT
   def int n=detail==0 ? 30 : 14,m=detail==0 ? 14 : 8
   mut f64 px=0.0,py=0.0,pr=0.0,pu=0.0
   for i in range(n+1) {
      ;; One curve from start to end: it leaves the lip sideways, bends over
      ;; and falls faster and faster.
      def f64 q=float(i)/float(n),s=q*q
      def f64 cx=x+0.150*(1.0-(1.0-q)*(1.0-q)*(1.0-q)),cy=y-(y-floor_y)*(0.10*q+0.90*s)
      ;; Area times speed stays constant along the accelerating stream.
      def f64 pulse=1.0+0.065*sin(t*4.2-q*6.0)+0.035*sin(t*7.4-q*10.57)
      mut f64 r=0.066*pulse/sqrt(1.0+3.4*q)
      if q<0.10 { r*=0.55+4.5*q }
      if q>0.95 { r+=0.050*(q-0.95)/0.05 }
      def f64 u=q*6.0-t*4.2
      if i>0 {
         for k in range(m) {
            def f64 a=TAU*float(k)/float(m),b=TAU*float(k+1)/float(m),ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
            ;; Slow dark skins ride down with it; the side to the eye is hottest.
            def int c00=_skin_heat(ca,sa,pu,a),c01=_skin_heat(cb,sb,pu,b),c10=_skin_heat(ca,sa,u,a),c11=_skin_heat(cb,sb,u,b)
            _tri(px+pr*ca,py,z+pr*sa,c00,px+pr*cb,py,z+pr*sb,c01,cx+r*cb,cy,z+r*sb,c11)
            _tri(px+pr*ca,py,z+pr*sa,c00,cx+r*cb,cy,z+r*sb,c11,cx+r*ca,cy,z+r*sa,c10)
         }
      }
      px=cx py=cy pr=r pu=u
   }
   _hall_skin=-1
}

fn _skin_heat(f64 c,f64 s,f64 u,f64 a) int {
   def f64 way=_hall_ez>_hall_oz ? s : -s,skin=sin(u*1.7+2.0*sin(a+u*0.35))*sin(a*2.0+u*0.6)
   _heat(0.52+0.30*way+0.16*skin)
}

fn _lava(f64 x,f64 z,f64 y,f64 face,f64 t,int detail) {
   def f64 top=y+0.500,zp=z+face*0.02,xp=x-0.10+0.205*0.766+0.20*0.643+0.15,pour=0.50
   def int rings=detail==0 ? 56 : 28
   ;; Three clawed feet, then the pot: belly, riveted band, rolled lip and
   ;; the inner wall that the melt lights.
   for k in range(3) {
      def f64 a=TAU*float(k)/3.0+(face>0.0 ? 0.52 : -0.52),c=cos(a),d=sin(a)
      _rock(x+0.55*c,y+0.075,z+0.55*d,0.115,k*7+90,x,z,0.10)
      _rock(x+0.60*c,y+0.19,z+0.60*d,0.090,k*7+97,x,z,0.06)
   }
   _hall_skin=IRON
   _lathe(x,y,z,0.0,1.0,_pot(),rings,0.120,0.118,0.135,true,0.55)
   _hall_skin=-1
   if detail<2 {
      for k in range(20) {
         def f64 a=TAU*float(k)/20.0,c=cos(a),d=sin(a)
         if c*(_hall_ex-x)+d*(_hall_ez-z)>0.0 { _stud(x+0.732*c,y+0.415,z+0.732*d,c,0.0,d,0.020) }
      }
   }
   ;; Two ring handles hang from the band.
   for k in [-1.0,1.0] { _ring(x+float(k)*0.755,y+0.335,z,0.080,0.017,float(k),detail) }
   ;; The crucible above it, tipped, with its own bright inside.
   def f64 ux=0.766,uy=0.643,bx=x-0.10-0.21*ux,by=y+1.60-0.21*uy
   _hall_skin=IRON
   _lathe(bx,by,zp,ux,uy,_ladle(),rings/2+8,0.125,0.120,0.135,true,0.60)
   _hall_skin=-1
   for k in range(10) {
      def f64 a=TAU*float(k)/10.0,c=cos(a),d=sin(a)
      _stud(bx+ux*0.30+uy*0.244*c,by+uy*0.30-ux*0.244*c,zp+0.244*d,uy*c,-ux*c,d,0.013)
   }
   _quad(x,top,z,0.605,0.0,0.0,0.0,0.0,0.605,LAVA,face>0.0 ? 0 : 3,_tone(1.0,1.0,1.0),0.0,1.0,0.0)
   _glow(x,top+0.20,z,0.95,_tone(1.0,0.34,0.06,0.20+0.03*sin(t*2.3)))
   ;; Thin skins radiate from the stream and cool to orange. Keep them
   ;; inside the crucible, even at their widest point.
   if detail<2 {
      for j in range(2) {
         def f64 q=_part(1.27*t+0.5*float(j)),rad=0.06+0.18*q
         for k in range(16) {
            def f64 a=TAU*float(k)/16.0,b=a+TAU/16.0
            def int c=_tone(1.0,0.82-0.53*q,0.19,0.65*(1.0-q))
            _line(xp+rad*cos(a),top+0.005,zp+rad*sin(a),xp+rad*cos(b),top+0.005,zp+rad*sin(b),0.012*(1.0-q),c,c)
         }
      }
   }
   ;; Domes swell out of the melt, thin, and burst into drops.
   for i in range(4) {
      def f64 phase=t*(0.30+0.06*float(i))+float(i)*0.37,age=_part(phase)
      def int n=int(phase)
      def f64 a=TAU*_luck(n,i+5),r=0.40*sqrt(_luck(n,i+15)),px=x-0.06+r*cos(a),pz=z+face*0.08+r*sin(a)
      if age<0.70 {
         def f64 q=age/0.70,size=(0.045+0.055*_luck(n,i+25))*(0.25+0.75*sqrt(q))
         _blister(px,top,pz,size,q)
      } elif detail<2 {
         def f64 q=(age-0.70)/0.30
         _glow(px,top+0.03,pz,0.16,_tone(1.0,0.75,0.30,0.9*(1.0-q)))
         for k in range(7) {
            def f64 b=TAU*(float(k)+_luck(n,k))/7.0,s=0.16+0.16*_luck(n+k,2),up=0.75+0.6*_luck(n,k+30),e=q*0.9
            def f64 dy=up*e-1.6*e*e,vy=up-3.2*e
            if dy>0.0 { _line(px+s*(e-0.07)*cos(b),top+dy-vy*0.07,pz+s*(e-0.07)*sin(b),px+s*e*cos(b),top+dy,pz+s*e*sin(b),0.042*(1.0-0.5*q),_tone(1.0,0.30,0.03,0.0),_tone(1.0,0.72-0.35*q,0.22,1.0)) }
         }
      }
   }
   ;; The melt that still fills the tipped crucible, and the lip it runs over.
   _quad(bx+ux*0.385,by+uy*0.385,zp,0.129,-0.153,0.0,0.0,0.0,0.20,LAVA,4,_tone(1.0,1.0,1.0),0.766,0.643,0.0)
   _pour(bx+ux*0.415+uy*0.200,by+uy*0.415-ux*0.200+0.012,zp,top,t,detail)
   _glow(xp,top+2.0*pour,zp,0.26,_tone(1.0,0.50,0.10,0.45))
   _glow(xp,top+pour,zp,0.62,_tone(1.0,0.40,0.07,0.22))
   _glow(xp,top+0.05,zp,0.30,_tone(1.0,0.72,0.28,0.75+0.08*sin(t*13.0)))
   for i in range(30>>detail) {
      def f64 phase=t*(1.0+0.5*_luck(i,1))+_luck(i,2),q=_part(phase)
      def int n=int(phase)
      def f64 a=TAU*_luck(i+n*5,3),v=0.18+0.42*_luck(i+n*5,4),up=1.4+1.5*_luck(i+n*5,5),age=q*0.66
      def f64 px=xp+v*age*cos(a),pz=zp+v*age*sin(a),py=top+up*age-4.9*age*age,vy=up-9.8*age,b=low(0.028,age)
      if py>top { _line(px-v*cos(a)*b,py-vy*b,pz-v*sin(a)*b,px,py,pz,0.024,_tone(1.0,0.30,0.03,0.0),_tone(1.0,0.88-0.45*q,0.42-0.32*q,1.0-q*q)) }
   }
   for i in range(4>>detail) {
      def f64 q=_part(t*0.11+float(i)*0.25)
      _puff(x+0.25*sin(float(i)*2.4),top+0.25+1.3*q,z+0.2*cos(float(i)*1.9),0.16+0.32*q,_tone(0.34,0.18,0.13,0.15*(1.0-q)*low(1.0,q*4.0)),i*3+2)
   }
}

fn _leaf(f64 x,f64 y,f64 z,f64 turn,f64 tip,f64 size,int color) {
   def f64 ct=cos(turn),st=sin(turn),cp=cos(tip),sp=sin(tip)
   ;; Long axis (ct*cp, sp, st*cp), across it (-st, 0, ct).
   _quad(x,y,z,-st*size,0.0,ct*size,ct*cp*size,sp*size,st*cp*size,LEAF,0,color,-ct*sp,cp,-st*sp)
}

fn _tornado(f64 x,f64 z,f64 y,f64 t,int detail) {
   ;; Lightning somewhere inside it, now and then.
   def int storm=int(t*8.0)
   def f64 flare=_luck(storm/11,81)>0.35 && storm%11<4 ? _luck(storm,82) : 0.0,r=1.22*(1.0+0.05*_hall_near+0.14*_hall_shot)
   _facing(x,y+0.94*r,z,r,VOLUME,1,_tone(0.0,0.0,flare),1.05,0.45)
   for i in range(26>>detail) {
      def f64 q=_part(t*0.12+_luck(i,1)),h=q*2.0,s=q*(1.25-0.5*q)*r
      ;; It rides just outside the funnel's own wall.
      def f64 w=(0.045+0.50*q*q+0.13*q)*r*(1.05+0.35*_luck(i,2))+0.05,a=0.0-t*4.2+q*7.5+TAU*_luck(i,3)
      def f64 px=x+s*0.15*sin(q*3.1-t*1.2)+w*cos(a),pz=z+s*0.12*cos(q*2.6-t)+w*sin(a)
      _leaf(px,y+0.06+h,pz,a*1.3,t*4.0+float(i),(0.022+0.020*_luck(i,4))*low(1.0,(1.0-q)*6.0),i%3==0 ? _tone(0.86,0.44,0.12) : _tone(0.46,0.38,0.30))
   }
}

;; ---- Weather and water -------------------------------------------------------
;; Six-sided crystals: foot x and z, lean x and z, height, radius, turn.
mut list _hall_ice=[]

fn _ice() list {
   if _hall_ice.len==0 {
      _hall_ice=[[0.0,-0.04,0.03,-0.03,1.34,0.185,0.2],[0.23,0.03,0.30,0.05,0.88,0.130,0.7],[-0.24,0.02,-0.31,0.08,0.98,0.140,0.1],
         [0.07,0.22,0.13,0.32,0.60,0.115,0.5],[-0.13,0.21,-0.20,0.27,0.48,0.095,0.9],[0.08,-0.25,0.16,-0.30,0.72,0.120,0.3],[-0.16,-0.21,-0.24,-0.24,0.62,0.105,0.6],
         [0.41,0.12,0.44,0.16,0.36,0.075,0.4],[-0.42,0.10,-0.42,0.14,0.40,0.080,0.8],[0.32,-0.19,0.40,-0.24,0.40,0.080,0.0],[-0.02,0.40,-0.02,0.42,0.28,0.065,0.35]]
   }
   _hall_ice
}

fn _facet(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 mx,f64 my,f64 mz,f64 foot,f64 tall) {
   mut f64 nx=(by-ay)*(cz-az)-(bz-az)*(cy-ay),ny=(bz-az)*(cx-ax)-(bx-ax)*(cz-az),nz=(bx-ax)*(cy-ay)-(by-ay)*(cx-ax)
   def f64 l=sqrt(nx*nx+ny*ny+nz*nz)+0.0000001
   nx/=l ny/=l nz/=l
   if nx*(ax-mx)+ny*(ay-my)+nz*(az-mz)<0.0 { nx=-nx ny=-ny nz=-nz }
   if nx*(_hall_ex-ax)+ny*(_hall_ey-ay)+nz*(_hall_ez-az)<=0.0 { return }
   ;; Each plane keeps one tone; only the height moves it, deep to pale.
   def f64 k=_light(nx,ny,nz)
   _tri(ax,ay,az,_ice_tone(k,(ay-foot)/tall),bx,by,bz,_ice_tone(k,(by-foot)/tall),cx,cy,cz,_ice_tone(k,(cy-foot)/tall))
}

fn _ice_tone(f64 k,f64 h) int {
   def f64 q=low(1.0,high(0.0,h)),l=k*(0.62+0.46*q)
   _tone(l*(0.20+0.52*q*k),l*(0.62+0.32*q),l*1.06+0.04)
}

fn _frost(f64 x,f64 z,f64 y,int side,f64 t,int detail) {
   def f64 grow=1.0+0.03*_hall_near+0.12*_hall_shot
   _glow(x,y+0.55,z,1.0,_tone(0.20,0.62,1.0,0.20+0.05*sin(t*0.9)))
   for c in _ice() {
      def f64 fx=x+float(c[0]),fz=z+float(c[1]),h=float(c[4])*grow,r=float(c[5])*grow,lx=float(c[2]),lz=float(c[3])
      ;; The body widens to its shoulder; the point sits off the middle.
      def f64 sh=h*0.76,sx=fx+lx*sh,sz=fz+lz*sh,tx=fx+lx*h+r*0.16,tz=fz+lz*h-r*0.10,mx=fx+lx*h*0.5,mz=fz+lz*h*0.5,my=y+h*0.5
      for i in range(6) {
         def f64 a=TAU*(float(i)+float(c[6]))/6.0,b=a+TAU/6.0,ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b),r0=r*0.74,d=h*0.05*float(i%3)
         def f64 dn=h*0.05*float((i+1)%3)
         _facet(fx+r0*ca,y,fz+r0*sa,fx+r0*cb,y,fz+r0*sb,sx+r*cb,y+sh-dn,sz+r*sb,mx,my,mz,y,h)
         _facet(fx+r0*ca,y,fz+r0*sa,sx+r*cb,y+sh-dn,sz+r*sb,sx+r*ca,y+sh-d,sz+r*sa,mx,my,mz,y,h)
         _facet(sx+r*ca,y+sh-d,sz+r*sa,sx+r*cb,y+sh-dn,sz+r*sb,tx,y+h,tz,mx,my,mz,y,h)
         if detail==0 && ca*(_hall_ex-sx)+sa*(_hall_ez-sz)>0.0 {
            ;; Light caught on the ground edges.
            _strand(fx+r0*ca,y,fz+r0*sa,sx+r*ca,y+sh-d,sz+r*sa,0.003,0.004,_tone(0.75,0.93,1.0,0.0),_tone(0.88,0.98,1.0,0.75))
            _strand(sx+r*ca,y+sh-d,sz+r*sa,tx,y+h,tz,0.004,0.003,_tone(0.88,0.98,1.0,0.75),_tone(1.0,1.0,1.0,0.9))
         }
      }
   }
   ;; A slow glint on three of the points.
   for i in range(3) {
      def c=_ice()[i]
      def f64 q=_part(t*0.19+0.33*float(i)),s=q<0.22 ? sin(q/0.22*3.14159) : 0.0,h=float(c[4])*grow
      if s<=0.0 { continue }
      def f64 px=x+float(c[0])+float(c[2])*h,py=y+h,pz=z+float(c[1])+float(c[3])*h,l=0.13*s
      def int clear=_tone(0.85,0.97,1.0,0.0),bright=_tone(1.0,1.0,1.0,s)
      _strand(px,py-l,pz,px,py,pz,0.001,0.007,clear,bright) _strand(px,py,pz,px,py+l,pz,0.007,0.001,bright,clear)
      _strand(px-l*0.7,py,pz,px,py,pz,0.001,0.006,clear,bright) _strand(px,py,pz,px+l*0.7,py,pz,0.006,0.001,bright,clear)
   }
}

fn _hold_back(int first,f64 x,f64 z) {
   ;; Move the cards written since `first` to the buffer drawn last.
   def int n=_hall_verts-first
   def f64 off=(_hall_ex-x)*(_hall_ex-x)+(_hall_ez-z)*(_hall_ez-z)
   if !_hall_keep || n<=0 || _hall_kept_n+n>KEPT || off>49.0 { return }
   memcpy(_hall_kept+_hall_kept_n*gfx.VERTEX_STRIDE,_hall_mesh+first*gfx.VERTEX_STRIDE,n*gfx.VERTEX_STRIDE)
   _hall_kept_n+=n _hall_verts=first
}

fn _snow(f64 x,f64 z,f64 y,f64 t,int detail) {
   def f64 roof=2.36,ground=y+0.085
   _lip(x,ground+0.007,z,detail)
   ;; What has fallen lies in one smooth drift in the dish.
   def int n=detail==0 ? 32 : 18
   _hall_skin=SNOWY
   for k in range(16) {
      def f64 a=0.0981748*float(k),b=0.0981748*float(k+1)
      _turned(x,z,0.69*cos(a),ground+0.17*sin(a),0.69*cos(b),ground+0.17*sin(b),n,0.80,0.88,1.0,0.80+0.013*float(k),0.80+0.013*float(k+1))
   }
   _hall_skin=-1
   def int first=_hall_verts
   ;; Dust never gets smaller than a few pixels, or it would turn square.
   def f64 reach=0.0036*sqrt((_hall_ex-x)*(_hall_ex-x)+(_hall_ey-1.3)*(_hall_ey-1.3)+(_hall_ez-z)*(_hall_ez-z))
   for i in range(170>>detail) {
      ;; Flakes rock from side to side as they fall and settle on the drift:
      ;; a fifth show their six arms, the rest are fine dust between them.
      def f64 q=_part(t*(0.085+0.05*_luck(i,1))+_luck(i,2)),a=TAU*_luck(i,3),r=0.60*sqrt(_luck(i,5))
      ;; Flakes follow the same gust, slowing near the drift.
      def f64 drift=0.105*sin(1.5*t-q*4.0)*q*(1.0-q)*4.0
      def f64 px=x+r*cos(a)+drift+0.07*sin(t*(0.7+0.5*_luck(i,6))+float(i))*q,pz=z+r*0.86*sin(a)+0.06*cos(t*(0.6+0.5*_luck(i,7))+float(i)*2.0)*q
      def f64 e=(px-x)*(px-x)+(pz-z)*(pz-z),bed=ground+0.17*sqrt(high(0.0,1.0-e/0.476)),py=roof-0.10+(bed-roof+0.10)*q*(1.16-0.16*q)
      def f64 size=i%5==0 ? 0.052+0.034*_luck(i,8) : high(0.010+0.007*_luck(i,8),reach)
      _facing(px,py,pz,size,LEAF,1,_tone(_luck(i,11),_luck(i,9),_luck(i,10),low(1.0,q*9.0)*low(1.0,(1.0-q)*40.0)))
   }
   _hold_back(first,x,z)
   _cloud(x,roof+0.04,z,0.58,0.30,0.80,0.86,0.96,t,0.0,x,detail)
}

;; One drop with its tail, at a point and flying along a direction.
fn _drop(f64 x,f64 y,f64 z,f64 vx,f64 vy,f64 vz,f64 wide,f64 long,f64 a) {
   def f64 v=sqrt(vx*vx+vy*vy+vz*vz)+0.0001,l=long*0.5/v,bx=vx*l,by=vy*l,bz=vz*l
   def f64 ex=_hall_ex-x,ey=_hall_ey-y,ez=_hall_ez-z,ax=by*ez-bz*ey,ay=bz*ex-bx*ez,az=bx*ey-by*ex,n=sqrt(ax*ax+ay*ay+az*az)
   if n<0.0000001 {
      ;; A bead flying straight at the camera still has a silhouette.
      _glow(x,y,z,wide*1.7,_tone(0.69,0.89,1.0,a))
      return
   }
   ;; Never thinner than a pixel or two, or it would turn into a square.
   def f64 s=high(wide,0.0030*sqrt(ex*ex+ey*ey+ez*ez))/n
   _quad(x-bx,y-by,z-bz,ax*s,ay*s,az*s,bx,by,bz,DROP,0,_tone(0.40,0.66,0.84,a),0.0,1.0,0.0)
}

fn _ripple(f64 x,f64 y,f64 z,f64 r,f64 age) {
   _quad(x,y,z,r,0.0,0.0,0.0,0.0,r,RIPPLE,0,_tone(age,0.0,0.0),0.0,1.0,0.0)
}

;; Falling water, its rings and its crowns over a disc of radius `wide`.
fn _shower(f64 x,f64 z,f64 floor_y,f64 roof,f64 wide,int count,f64 t,f64 pace,f64 wind,f64 light,int detail) {
   def int first=_hall_verts
   def f64 drop=roof-floor_y
   for pass in range(2) {
      for i in range(count) {
         def f64 phase=t*pace*(0.80+0.12*_luck(i,1))+_luck(i,2),q=_part(phase)
         def int n=int(phase)
         def f64 a=TAU*_luck(i+n*3,3),r=wide*sqrt(_luck(i+n*3,4)),px=x+r*cos(a),pz=z+r*sin(a)
         if q<0.40 {
            if pass==1 {
               ;; Falls faster as it goes, and stretches with its speed.
               def f64 e=q/0.40,fall=drop*(0.35*e+0.65*e*e),lean=wind*(1.0-e)
               def f64 l=(0.045+0.13*e)*(0.75+0.5*_luck(i,57))
               _strand(px-lean-wind*l*0.6,roof-fall+l,pz,px-lean,roof-fall,pz,0.0020,0.0075,_tone(0.62,0.84,1.0,0.0),_tone(0.84,0.95,1.0,light*low(1.0,e*6.0)))
            }
            continue
         }
         def f64 e=(q-0.40)/0.60,big=low(wide+0.078-r,0.10+0.10*_luck(i,9))
         if pass==0 { _ripple(px,floor_y+0.004,pz,big,e) }
         elif e<0.30 && detail<2 { _crown(px,floor_y+0.004,pz,a,e/0.30,big*0.62) }
      }
   }
   _hold_back(first,x,z)
}

fn _rain(f64 x,f64 z,f64 y,int side,f64 t,int detail) {
   def f64 floor_y=y+0.092,roof=2.40
   _lip(x,floor_y,z,detail)
   _pool(x,floor_y,z,0.70,0.030,0.115,0.175,-1.0,t)
   _shower(x,z,floor_y,roof-0.10,0.60,110>>detail,t,0.95,0.075*sin(1.23*t),1.0,detail)
   _cloud(x,roof+0.04,z,0.64,0.33,0.74,0.80,0.90,t,_hall_shot*_luck(int(t*20.0),72),x,detail)
}

;; A stone bowl on a stem. A crown of jets fills it and it spills all round.
fn _plinth_stem() list {
   if _hall_base.len==0 {
      _hall_base=[[0.205,0.0,0.50,0.0],[0.205,0.045,0.28,0.0],[0.205,0.045,0.28,0.0],[0.180,0.055,0.24,0.0],[0.165,0.085,0.20,0.0],[0.175,0.105,0.26,0.0],[0.160,0.128,0.22,0.0],[0.110,0.150,0.18,0.0],
         [0.072,0.200,0.12,0.0],[0.058,0.270,0.08,0.0],[0.056,0.330,0.06,0.0],[0.066,0.390,0.05,0.0],[0.094,0.425,0.05,0.0],[0.102,0.450,0.05,0.0],[0.088,0.478,0.05,0.0],[0.060,0.496,0.05,0.0],[0.062,0.530,0.06,0.0],[0.090,0.560,0.06,0.0]]
   }
   _hall_base
}

fn _basin() list {
   if _hall_bowl.len==0 {
      _hall_bowl=[[0.040,-0.010,0.03,0.0],[0.110,0.012,0.04,0.010],[0.210,0.040,0.06,0.022],[0.300,0.088,0.08,0.030],[0.355,0.140,0.10,0.034],[0.386,0.172,0.12,0.036],[0.400,0.190,0.14,0.036],[0.396,0.204,0.16,0.036],[0.378,0.202,0.24,0.034],[0.362,0.172,0.55,0.020]]
   }
   _hall_bowl
}

fn _fountain(f64 x,f64 z,f64 y,int side,f64 t,int detail) {
   def f64 base=y+0.092,rim=y+0.78,n=float(detail==0 ? 48 : 20)
   def int m=int(n)
   _lip(x,base,z,detail)
   _pool(x,base,z,0.70,0.022,0.165,0.225,0.808,t)
   ;; Carved from one pale stone: foot, turned stem, two bowls with twelve
   ;; scallops, a finial. Light comes up from the water.
   def f64 crest=rim+0.40
   _hall_skin=STONE
   _lathe(x,base,z,0.0,1.0,_plinth_stem(),m,0.52,0.50,0.46,false,0.14)
   _lathe(x,rim-0.185,z,0.0,1.0,_basin(),m*2,0.52,0.50,0.46,false,0.14)
   _pool(x,rim-0.010,z,0.365,0.035,0.200,0.265,0.712,t)
   ;; The upper stem reaches into the bowl it carries.
   _lathe(x,rim-0.03,z,0.0,1.0,_plinth_stem(),m,0.52,0.50,0.46,false,0.14,0.64)
   _lathe(x,crest-0.090,z,0.0,1.0,_basin(),m*2,0.52,0.50,0.46,false,0.14,0.46)
   _pool(x,crest-0.004,z,0.165,0.045,0.220,0.285,0.72,t)
   _turned(x,z,0.034,crest-0.01,0.026,crest+0.018,16,0.48,0.46,0.42) _turned(x,z,0.026,crest+0.018,0.017,crest+0.05,16,0.52,0.50,0.46)
   _hall_skin=-1
   def int first=_hall_verts
   _spill(x,z,rim+0.016,base,0.400,0.40,t,0,detail)
   _spill(x,z,crest+0.004,rim-0.01,0.184,0.24,t+5.0,0,detail)
   _jets(x,z,crest+0.05,crest,t,detail)
   _spill(x,z,crest+0.004,rim-0.01,0.184,0.24,t+5.0,1,detail)
   _spill(x,z,rim+0.016,base,0.400,0.40,t,1,detail)
   ;; Beads jump where each ribbon lands, in a small crown.
   for i in range(96>>detail) {
      def f64 phase=t*(1.5+0.5*_luck(i,1))+_luck(i,2),q=_part(phase)
      def int k=int(phase)
      def f64 a=TAU*(float(i%12)+0.34*(_luck(i+k*3,3)-0.5))/12.0,up=0.55+0.95*_luck(i+k*3,4),v=0.08+0.26*_luck(i+k*3,5),age=q*0.36,py=base+up*age-4.905*age*age
      if py<base { continue }
      def f64 r=0.566+v*age*(i%5<3 ? 1.0 : -1.0),ca=cos(a),sa=sin(a),w=0.7*(_luck(i+k*3,7)-0.5)*age
      _drop(x+r*ca-w*sa,py,z+r*sa+w*ca,v*ca,up-9.81*age,v*sa,0.0065+0.005*_luck(i,6),0.017,0.95)
   }
   ;; A rounded boil of white water where each ribbon goes under.
   for i in range(detail==0 ? 48 : 12) {
      def f64 phase=t*(1.9+0.8*_luck(i,21))+_luck(i,22),q=_part(phase)
      def int k=int(phase)*5+i
      def f64 a=TAU*float(i%12)/12.0+0.085*(_luck(k,23)-0.5),r=0.566+0.050*(_luck(k,24)-0.5),s=(0.016+0.016*_luck(k,25))*(0.55+0.75*q)
      _facing(x+r*cos(a),base+0.004+0.030*q*(1.0-0.5*q),z+r*sin(a),s,BUBBLE+1,0,_tone(0.93,0.98,1.0,0.80*(1.0-q)*low(1.0,q*5.0)))
   }
   ;; A little mist over the landing, no more than a breath.
   for i in range(12>>detail) {
      def f64 q=_part(t*0.30+0.37*float(i)),a=TAU*float(i)/12.0
      _puff(x+(0.566+0.05*q)*cos(a),base+0.03+0.10*q,z+(0.566+0.05*q)*sin(a),0.07+0.09*q,_tone(0.80,0.92,1.0,0.12*(1.0-q)*low(1.0,q*6.0)),i*5+2)
   }
   _hold_back(first,x,z)
}

fn _spill(f64 x,f64 z,f64 top,f64 base,f64 lip,f64 v,f64 t,int near,int detail) {
   def int n=detail==0 ? 96 : (detail==1 ? 48 : 24),m=detail==0 ? 9 : 5
   def f64 life=sqrt((top+0.004-base)/4.905)
   def int tint=_tone(0.16,0.40,0.50,1.0)
   for i in range(n) {
      def f64 a=TAU*float(i)/float(n),b=TAU*float(i+1)/float(n),c=cos((a+b)*0.5),d=sin((a+b)*0.5)
      if (c*(_hall_ex-x)+d*(_hall_ez-z)>0.0 ? 1 : 0)!=near { continue }
      def f64 ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
      for j in range(m) {
         def f64 e0=life*float(j)/float(m),e1=life*float(j+1)/float(m),r0=lip+v*e0,r1=lip+v*e1,wa=1.0+0.036*cos(a*12.0),wb=1.0+0.036*cos(b*12.0),y0=top+0.004-4.905*e0*e0,y1=top+0.004-4.905*e1*e1
         if _hall_verts+6>CAPACITY { return }
         def f64 v0=1.0-2.0*float(j)/float(m),v1=1.0-2.0*float(j+1)/float(m),u=8.0*float(SHEET)
         _point(x+r0*wa*ca,y0,z+r0*wa*sa,u,v0,tint,ca,0.0,sa,life) _point(x+r0*wb*cb,y0,z+r0*wb*sb,u,v0,tint,cb,0.0,sb,life) _point(x+r1*wb*cb,y1,z+r1*wb*sb,u,v1,tint,cb,0.0,sb,life)
         _point(x+r0*wa*ca,y0,z+r0*wa*sa,u,v0,tint,ca,0.0,sa,life) _point(x+r1*wb*cb,y1,z+r1*wb*sb,u,v1,tint,cb,0.0,sb,life) _point(x+r1*wa*ca,y1,z+r1*wa*sa,u,v1,tint,ca,0.0,sa,life)
      }
   }
}

fn _jets(f64 x,f64 z,f64 y,f64 pool,f64 t,int detail) {
   def int n=detail==0 ? 12 : 6,m=detail==0 ? 14 : 7
   for i in range(n+1) {
      ;; One tall jet in the middle, the rest in a ring of arcs round it. The
      ;; tall one stops at its crown, where it breaks up into drops.
      def bool mid=i==n
      def f64 a=TAU*float(i)/float(n),lift=(mid ? 2.95 : 2.10)*(1.0+0.02*sin(t*2.1+float(i)*2.0)+0.10*_hall_shot),v=mid ? 0.0 : 0.25
      def f64 full=(lift+sqrt(lift*lift+19.62*(y-pool)))/9.81,life=mid ? lift/9.81*0.93 : full,ca=cos(a),sa=sin(a)
      def f64 wide=mid ? 0.030 : 0.0135,u=8.0*float(SHEET),row=8.0*float(mid ? 3 : 2)
      def int tint=_tone(0.0,0.0,0.0,0.15+0.06*float(i))
      mut f64 px=0.0,py=0.0,pz=0.0,ox=0.0,oy=0.0,oz=0.0,pv=0.0
      for j in range(m+1) {
         def f64 q=float(j)/float(m),e=life*q,qx=x+v*e*ca,qy=y+lift*e-4.905*e*e,qz=z+v*e*sa,qv=row+1.0-2.0*q
         ;; Across the path and across the line of sight.
         def f64 dx=v*ca,dy=lift-9.81*e,dz=v*sa,ex=_hall_ex-qx,ey=_hall_ey-qy,ez=_hall_ez-qz
         def f64 nx=dy*ez-dz*ey,ny=dz*ex-dx*ez,nz=dx*ey-dy*ex,l=sqrt(nx*nx+ny*ny+nz*nz)
         def f64 inv=(nx*ox+ny*oy+nz*oz<0.0 ? -1.0 : 1.0)/high(l,1e-8)
         def f64 sx=l<1e-8 ? (j==0 ? -sa : ox) : nx*inv,sy=l<1e-8 ? oy : ny*inv,sz=l<1e-8 ? (j==0 ? ca : oz) : nz*inv
         if j>0 && _hall_verts+6<=CAPACITY {
            _point(px-ox*wide,py-oy*wide,pz-oz*wide,u-1.0,pv,tint,ox,oy,oz,full) _point(px+ox*wide,py+oy*wide,pz+oz*wide,u+1.0,pv,tint,ox,oy,oz,full) _point(qx+sx*wide,qy+sy*wide,qz+sz*wide,u+1.0,qv,tint,sx,sy,sz,full)
            _point(px-ox*wide,py-oy*wide,pz-oz*wide,u-1.0,pv,tint,ox,oy,oz,full) _point(qx+sx*wide,qy+sy*wide,qz+sz*wide,u+1.0,qv,tint,sx,sy,sz,full) _point(qx-sx*wide,qy-sy*wide,qz-sz*wide,u-1.0,qv,tint,sx,sy,sz,full)
         }
         px=qx py=qy pz=qz ox=sx oy=sy oz=sz pv=qv
      }
      if !mid && detail==0 {
         ;; One contact patch per arc. The height, horizontal velocity
         ;; and flight time also drive the ribbon itself.
         def f64 ex=x+ca*v*full,ez=z+sa*v*full
         _ripple(ex,pool+0.003,ez,0.034,_part(t*2.7+float(i)*0.382))
      }
      def int beads=detail==0 ? (mid ? 26 : 3) : (mid ? 8 : 1)
      for k in range(beads) {
         def f64 phase=t/full*(mid ? 1.25 : 1.0)+_luck(i,k+3),q=0.45+0.55*_part(phase)
         def int turn=int(phase)*7
         if mid {
            ;; Thrown off the crown to all sides, down into the bowl.
            def f64 b=TAU*_luck(k+turn,9),up=0.25+0.35*_luck(k+turn,11),apex=y+lift*lift/19.62-0.003
            def f64 fall=(up+sqrt(up*up+19.62*(apex-pool)))/9.81,e=fall*_part(phase)
            def f64 s=(0.04+0.10*_luck(k+turn,10))/fall,h=apex+up*e-4.905*e*e
            if h>pool { _drop(x+s*e*cos(b),h,z+s*e*sin(b),s*cos(b),up-9.81*e,s*sin(b),0.0055+0.0045*_luck(k,12),0.013,0.95) }
            continue
         }
         def f64 e=life*q,o=0.030*(_luck(i+turn,k)-0.5)
         _drop(x+(v*e+o)*ca-o*sa,y+lift*e-4.905*e*e,z+(v*e+o)*sa+o*ca,v*ca,lift-9.81*e,v*sa,0.006,0.016,0.95)
      }
   }
}

fn _meadow(f64 x,f64 z,f64 y,f64 t,int detail) {
   def f64 root=y+0.19
   for i in range(380>>detail) {
      ;; A blade in two bends, dark at the foot. One breeze crosses them all.
      def f64 bx=x+1.44*(_luck(i,1)-0.5),bz=z+0.94*(_luck(i,2)-0.5),h=0.30+0.44*_luck(i,3),a=TAU*_luck(i,4)
      def f64 gust=0.5+0.5*sin(t*1.5-(bx-x)*3.4+(bz-z)*1.2),bend=(0.05+0.17*gust*gust+0.02*sin(t*5.0+float(i)))*(h+0.3)+0.10*(_luck(i,5)-0.5)+0.25*_hall_shot*sin(t*14.0+float(i))
      def f64 w=0.012+0.009*_luck(i,6),c=cos(a)*w,s=sin(a)*w,g=0.20+0.18*_luck(i,7)+0.07*gust,warm=0.35+0.35*_luck(i,8),dz=0.06*(_luck(i,9)-0.5)
      def int foot=_tone(0.012,0.040,0.022),mid=_tone(g*warm,g,g*0.34),tip=_tone(g*(warm+0.75),g*2.0,g*0.62)
      _tri(bx-c,root,bz-s,foot,bx+c,root,bz+s,foot,bx+bend*0.35+c*0.8,root+h*0.55,bz+dz*0.4+s*0.8,mid)
      _tri(bx-c,root,bz-s,foot,bx+bend*0.35+c*0.8,root+h*0.55,bz+dz*0.4+s*0.8,mid,bx+bend*0.35-c*0.8,root+h*0.55,bz+dz*0.4-s*0.8,mid)
      _tri(bx+bend*0.35-c*0.8,root+h*0.55,bz+dz*0.4-s*0.8,mid,bx+bend*0.35+c*0.8,root+h*0.55,bz+dz*0.4+s*0.8,mid,bx+bend,root+h*(1.0-0.25*gust*gust),bz+dz,tip)
   }
}

fn _autumn(int i) int {
   def int k=i%5
   if k==0 { return _tone(0.90,0.34,0.08) }
   if k==1 { return _tone(0.96,0.62,0.12) }
   if k==2 { return _tone(0.74,0.16,0.08) }
   if k==3 { return _tone(0.84,0.48,0.14) }
   _tone(0.58,0.56,0.16)
}

fn _leaves(f64 x,f64 z,f64 y,f64 t,int detail) {
   ;; A few already lie on the plinth.
   for i in range(16) {
      _leaf(x+1.45*(_luck(i,1)-0.5),y+0.012+0.004*float(i%3),z+1.25*(_luck(i,2)-0.5),TAU*_luck(i,3),0.12*(_luck(i,4)-0.5),0.075+0.025*_luck(i,5),_autumn(i+2))
   }
   for i in range(34>>detail) {
      def f64 q=_part(t*(0.10+0.05*_luck(i,1))+_luck(i,2)),a=t*0.7+TAU*_luck(i,3),swing=0.20*sin(t*2.1+float(i))
      def f64 r=0.24+0.50*_luck(i,4),h=y+0.05+2.55*(1.0-q),soft=low(1.0,q*8.0)*low(1.0,(1.0-q)*12.0)
      _leaf(x+r*cos(a)+swing,h,z+r*sin(a)*0.8,a*1.7,t*(1.4+_luck(i,5))+float(i),0.090*soft,_autumn(i))
   }
}

fn _bubbles(f64 x,f64 z,f64 y,f64 t,int detail) {
   for i in range(26>>detail) {
      def f64 phase=t*(0.11+0.07*_luck(i,1))+_luck(i,2),q=_part(phase)
      def int n=int(phase)
      def f64 size=0.045+0.13*_luck(i+n,3)*_luck(i+n,4),a=TAU*_luck(i+n,5),spread=0.10+0.55*q
      def f64 px=x+spread*cos(a)*0.9+0.05*sin(t*1.9+float(i)),py=y+0.10+2.35*q,pz=z+spread*sin(a)*0.6+0.04*cos(t*1.6+float(i)*2.0)
      if q>0.955 {
         ;; Pop: a ring of droplets where it was.
         def f64 e=(q-0.955)/0.045
         for k in range(7) { _glow(px+size*(1.0+0.6*e)*cos(TAU*float(k)/7.0),py+size*(1.0+0.6*e)*sin(TAU*float(k)/7.0),pz,0.011,_tone(0.85,0.95,1.0,1.0-e)) }
         continue
      }
      _facing(px,py,pz,size*low(1.0,q*14.0),BUBBLE,0,_tone(1.0,1.0,1.0,_luck(i,6)))
   }
}

fn _aura(int i,f64 a) int {
   "The colour an exhibit throws on what stands round it."
   if i<4 { return i==1 ? _tone(1.0,0.40,0.10,a) : (i==2 ? _tone(0.10,0.90,0.55,a) : _tone(0.08,0.55,1.0,a)) }
   if i==4 { return _tone(0.62,0.22,1.0,a) }
   if i==5 { return _tone(1.0,0.38,0.10,a*0.7) }
   if i==6 { return _tone(0.38,0.36,1.0,a) }
   if i==7 { return _tone(0.05,0.85,0.60,a) }
   if i==8 { return _tone(0.85,0.10,0.30,a*0.7) }
   if i==9 { return _tone(0.62,0.26,1.0,a) }
   if i==10 { return _tone(0.90,0.35,0.55,a*0.6) }
   if i==11 || i==12 { return _tone(1.0,0.36,0.06,a*1.15) }
   if i==13 { return _tone(0.34,0.42,0.58,a*0.8) }
   if i==18 { return _tone(0.30,0.72,0.14,a*0.6) }
   if i==19 { return _tone(0.85,0.42,0.10,a*0.6) }
   if i<21 { return _tone(0.20,0.58,0.90,a*0.8) }
   _tone(0.44,0.38,0.80,a*0.55)
}

fn _wash(int i,f64 x,f64 z,f64 face,f64 y,f64 t) {
   ;; Coloured light on the wall behind and on the plinth below. It sets each
   ;; piece off from the dark and makes what glows look like it does.
   mut f64 beat=1.0
   if i==11 || i==12 { beat=0.90+0.07*sin(t*9.0)+0.05*sin(t*23.0) }
   elif i==6 { beat=0.45 }
   elif i==1 { beat=0.35+0.65*high(0.0,sin(t*0.62-1.2)) }
   beat*=(1.0+0.20*_hall_near+0.8*_hall_shot)*(i>=7 && i<14 && i!=12 || i==16 || i==17 ? 0.62 : 0.85)
   def bool sample=i>20
   def f64 back=sample ? 1.62 : (z<26.0 ? 1.82 : 1.52)
   _quad(x,1.75,z-face*back,sample ? 1.15 : 2.05,0.0,0.0,0.0,sample ? 1.25 : 1.75,0.0,3,0,_aura(i,0.34*beat),0.0,0.0,face)
   _quad(x,y+0.004,z,sample ? 0.56 : 0.86,0.0,0.0,0.0,0.0,sample ? 0.46 : 0.76,3,0,_aura(i,0.62*beat),0.0,1.0,0.0)
   ;; And a little on the floor in front of the rail.
   if !sample { _quad(x,plan.PAD_TOP+0.026,z+face*1.9,1.7,0.0,0.0,0.0,0.0,1.0,3,0,_aura(i,0.22*beat),0.0,1.0,0.0) }
}

;; Analytic gravity and two damped contacts. Track horizontal distance
;; through each impact, so sampling at a later time needs no integration.
fn spark(f64 height,f64 vertical,f64 age) list {
   def f64 root=sqrt(vertical*vertical+19.62*height)
   def f64 first=(vertical+root)/9.81
   if age<first { return [age,height+age*(vertical-4.905*age),0.0] }
   def f64 rebound=0.46*root,second=2.0*rebound/9.81,u=age-first
   if u<second { return [first+0.68*u,u*(rebound-4.905*u),u] }
   def f64 kick=0.36*rebound,v=low(2.0*kick/9.81,u-second)
   [first+0.68*second+0.38*v,high(0.0,v*(kick-4.905*v)),u-second]
}

fn _burst(int i,f64 x,f64 y,f64 z,f64 deck) {
   "A piece that was just shot: a flash, a ring and sparks in its own colour."
   def f64 q=1.0-_hall_shot,out=1.0-(1.0-q)*(1.0-q)*(1.0-q)
   if q<0.22 { _glow(x,y,z,1.1,_aura(i,2.2*(1.0-q/0.22))) }
   def f64 dx=_hall_ex-x,dz=_hall_ez-z,l=sqrt(dx*dx+dz*dz)+0.001,rx=dz/l,rz=-dx/l,r=0.35+1.05*out,fade=(1.0-q)*(1.0-q)
   for k in range(32) {
      def f64 a=TAU*float(k)/32.0,b=TAU*float(k+1)/32.0
      _line(x+rx*r*cos(a),y+r*sin(a),z+rz*r*cos(a),x+rx*r*cos(b),y+r*sin(b),z+rz*r*cos(b),0.03+0.07*fade,_aura(i,1.8*fade),_aura(i,1.8*fade))
   }
   def f64 age=1.6*q
   for k in range(40) {
      def f64 h=1.0-2.0*(float(k)+0.5)/40.0,a=float(k)*2.39996,pace=1.2+1.6*_luck(k+i,8)
      def f64 v=h*pace+0.75,w=sqrt(1.0-h*h)*pace*0.63,vx=w*cos(a),vz=w*sin(a)
      ;; A spark that misses the deck continues to the floor.
      def f64 at=(v+sqrt(v*v+19.62*(y-deck)))/9.81
      def f64 dx=x-_hall_ox+vx*at,dz=z-_hall_oz+vz*at
      def bool on=dx*dx<(i<21 ? 0.765625 : 0.330625) && dz*dz<(i<21 ? 0.600625 : 0.225625)
      def f64 floor_y=on ? deck : plan.PAD_TOP+0.025
      def end=spark(y-floor_y,v,age)
      def start=spark(y-floor_y,v,high(0.0,age-0.048))
      def f64 e=float(end[0]),s=float(start[0]),py=floor_y+float(end[1])
      _line(x+vx*s,floor_y+float(start[1]),z+vz*s,x+vx*e,py,z+vz*e,0.024,_aura(i,0.0),_aura(i,2.4*fade))
      if float(end[2])>0.0 && float(end[2])<0.08 {
         _glow(x+vx*e,py,z+vz*e,0.057,_aura(i,fade*(1.0-float(end[2])/0.08)))
      }
   }
}

;; ---- The list ----------------------------------------------------------------
fn _show(int i,f64 x,f64 z,f64 face,f64 tall,int detail) {
   def f64 t=_hall_time,y=plan.PAD_TOP+tall
   def int side=face<0.0 ? 1 : 0
   _hall_ox=x _hall_oz=z
   _wash(i,x,z,face,y,t)
   if i==0 { _hologram(x,z,y,side,t) }
   elif i==1 { _dissolve(x,z,side,t,detail) }
   elif i==2 { _solid(2,x,1.66,z,0.80,side,_tone(0.22,1.0,0.66)) }
   elif i==3 { _shield(x,z,side,face,t) }
   elif i==4 { _portal(x,z,side,face,t,detail) }
   elif i==5 { _glow(x,1.72,z,1.05,_tone(1.0,0.45,0.16,0.16)) _facing(x,1.72,z,0.92,HOLE,side,_tone(1.0,0.50,0.16),1.13) }
   elif i==6 { _storm(x,z,y,t,detail) }
   elif i==7 { _solid(6,x,1.62,z,0.90,side,_tone(0.12,0.95,0.72)) }
   elif i==8 { _lasers(x,z,y,face,t) }
   elif i==9 { _orbits(x,z,t,detail) }
   elif i==10 { _fireworks(x,z,y,t,detail) }
   elif i==11 { _campfire(x,z,y,t,detail) }
   elif i==12 { _lava(x,z,y,face,t,detail) }
   elif i==13 { _tornado(x,z,y,t,detail) }
   elif i==14 { _frost(x,z,y,side,t,detail) }
   elif i==15 { _snow(x,z,y,t,detail) }
   elif i==16 { _rain(x,z,y,side,t,detail) }
   elif i==17 { _fountain(x,z,y,side,t,detail) }
   elif i==18 { _meadow(x,z,y,t,detail) }
   elif i==19 { _leaves(x,z,y,t,detail) }
   elif i==20 { _bubbles(x,z,y,t,detail) }
   elif i<28 { _facing(x,y+0.62,z,0.58,BALL,(i-21)*2+side,_sample(i),1.10) }
   elif i==28 { _solid(4,x,y+0.68,z,0.66,side,_sample(i)) }
   elif i==29 { _solid(3,x,y+0.50,z,0.64,side,_sample(i)) }
   else { _quad(x,y+0.62,z,0.54*face,0.0,0.0,0.0,0.54,0.0,PANE,(i-29)*2+side,_tone(0.20,0.62,0.86),0.0,0.0,face) }
   if _hall_shot>0.0 {
      def int at=i*MOOD
      _burst(i,read_f(_hall_mood,at+3),high(y+0.06,read_f(_hall_mood,at+4)),read_f(_hall_mood,at+5),y)
   }
}

fn _sample(int i) int {
   if i==22 { return _tone(0.62,0.04,0.16) }
   if i==23 { return _tone(0.92,0.70,0.44) }
   if i==24 { return _tone(0.10,0.22,0.86) }
   if i==25 { return _tone(0.16,0.58,0.30) }
   if i==26 { return _tone(0.96,0.50,0.16) }
   if i==28 { return _tone(0.80,0.30,0.16) }
   if i==29 { return _tone(0.36,0.88,0.48) }
   _tone(1.0,1.0,1.0)
}

fn emit(int i,list eye,f64 time) int {
   "Write one exhibit at full detail into the hall's buffer; how many vertices it took."
   _ready()
   _hall_ex=float(eye[0]) _hall_ey=float(eye[1]) _hall_ez=float(eye[2]) _hall_time=time _hall_verts=0 _hall_faces=0
   def e=plan.hall()[i]
   _wake(i,time)
   _show(i,float(e[3]),float(e[4]),float(e[5]),float(e[6]),0)
   _hall_verts+_hall_faces
}

fn used() list { "Vertices in the clear and in the solid buffer after the last emit." [_hall_verts,_hall_faces] }

fn _slot_x(int k) f64 { float(plan.hall()[k][3]) }

fn _slot_z(int k) f64 { float(plan.hall()[k][4]) }

fn _feel(f64 time) {
   ;; Once per tick of the clock, however many views draw the hall.
   def f64 dt=time-_hall_last
   _hall_last=time
   if dt<=0.0 || dt>0.5 { return }
   def f64 ease=1.0-exp(-dt*4.5)
   for k in range(_slots()) {
      def f64 dx=_slot_x(k)-_hall_ex,dz=_slot_z(k)-_hall_ez,d2=dx*dx+dz*dz
      def f64 want=d2<12.5 ? 1.0 : 0.0,near=read_f(_hall_mood,k*MOOD),shot=high(0.0,read_f(_hall_mood,k*MOOD+1)-dt/1.6)
      write_f(_hall_mood,k*MOOD,near+(want-near)*ease)
      write_f(_hall_mood,k*MOOD+1,shot)
      if shot>0.0 { write_f(_hall_mood,k*MOOD+2,read_f(_hall_mood,k*MOOD+2)+dt*2.0*shot) }
   }
}

fn _wake(int i,f64 clock) {
   _hall_near=read_f(_hall_mood,i*MOOD) _hall_shot=read_f(_hall_mood,i*MOOD+1)
   ;; The bubbles keep their own sizes.
   _hall_grow=i==20 ? 1.0 : 1.0+0.06*_hall_near+0.16*_hall_shot
   _hall_time=clock+read_f(_hall_mood,i*MOOD+2)
}

fn charge(int slot) f64 {
   "How strongly a piece is still reacting to a shot, 1 to 0."
   _hall_mood && slot>=0 && slot<_slots() ? read_f(_hall_mood,slot*MOOD+1) : 0.0
}

fn strike(list eye,list hit) int {
   "A shot from eye to hit: the first piece it passes through goes off. Its number, or -1."
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2]),dx=float(hit[0])-ex,dy=float(hit[1])-ey,dz=float(hit[2])-ez
   def f64 span=dx*dx+dy*dy+dz*dz
   if span<0.01 || ex<plan.HALL_X0-1.0 || ex>plan.HALL_X1+22.0 || ez<plan.HALL_Z0-6.0 || ez>plan.HALL_Z1+1.0 { return -1 }
   _ready()
   mut int found= -1
   mut f64 first=2.0
   for k in range(_slots()) {
      def f64 cx=_slot_x(k)-ex,cy=1.62-ey,cz=_slot_z(k)-ez
      def f64 s=low(1.0,high(0.0,(cx*dx+cy*dy+cz*dz)/span)),gx=cx-dx*s,gy=cy-dy*s,gz=cz-dz*s
      if gx*gx+gy*gy+gz*gz<0.72 && s<first { first=s found=k }
   }
   if found>=0 {
      def int at=found*MOOD
      write_f(_hall_mood,at+1,1.0)
      write_f(_hall_mood,at+3,ex+dx*first)
      write_f(_hall_mood,at+4,ey+dy*first)
      write_f(_hall_mood,at+5,ez+dz*first)
   }
   found
}

fn _rank(int code,f64 x,f64 z,f64 face,int n) int {
   "Put one exhibit in the far-to-near order if the eye can see it; how many there are now."
   def f64 dx=x-_hall_ex,dz=z-_hall_ez,d2=dx*dx+dz*dz
   ;; Each has a wall behind it, so it shows on one side only, but the lobby
   ;; looks past the end of the spine and sees both.
   if (_hall_ez-z)*face< -0.4 && _hall_ex< -38.4 || d2>1200.0 || !gfx.world_box_visible(x,1.9,z,1.1,1.9,1.1) { return n }
   mut int k=n
   while k>0 && read_f(_hall_order,(k-1)*2+1)<d2 {
      write_f(_hall_order,k*2,read_f(_hall_order,(k-1)*2)) write_f(_hall_order,k*2+1,read_f(_hall_order,(k-1)*2+1))
      k-=1
   }
   write_f(_hall_order,k*2,float(code)) write_f(_hall_order,k*2+1,d2)
   n+1
}

fn _hall_open(f64 ex,f64 ey,f64 ez) bool {
   ;; Walls close every side but the east front, and that door shows nothing
   ;; to an eye far off or well to one side of it.
   if ex<plan.HALL_X0 || ex>plan.HALL_X1+22.0 || ey>plan.PAD_TOP+6.0 { return false }
   if ex<plan.HALL_X1 { return ez>plan.HALL_Z0 && ez<plan.HALL_Z1 }
   ez>plan.HALL_Z0-6.0 && ez<plan.HALL_Z1+6.0
}

fn horizon(list eye) {
   "Fade the Lab's plain into the sky: one ring of quads round the eye, shaded in lit.frag.glsl (hallHorizon)."
   ;; Only the Vulkan lit shader decodes the day and twilight channels.
   ;; Drawing those raw vertex values elsewhere paints an opaque red ring.
   if !gfx.vk_available() || eye.len<3 { return }
   _ready()
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2]),r=700.0,u=8.0*float(HORIZON),up=r*0.16
   ;; The shader's scene light is the moon at night, so the sun's height
   ;; travels in the colour.
   def f64 sun=float(daylight.sun(daylight.clock_hour/24.0)[1]),day=low(1.0,high(0.0,(sun+0.15)/0.32)),near=low(1.0,high(0.0,((sun<0.0 ? -sun : sun)-0.03)/0.33))
   def int ink=_tone(day*day*(3.0-2.0*day),1.0-near*near*(3.0-2.0*near),0.0)
   _hall_verts=0
   for i in range(32) {
      def f64 a=TAU*float(i)/32.0,b=TAU*float(i+1)/32.0,x0=ex+r*cos(a),z0=ez+r*sin(a),x1=ex+r*cos(b),z1=ez+r*sin(b)
      _point(x0,0.0-0.1,z0,u,0.0,ink) _point(x1,0.0-0.1,z1,u,0.0,ink) _point(x1,ey+up,z1,u,0.0,ink)
      _point(x0,0.0-0.1,z0,u,0.0,ink) _point(x1,ey+up,z1,u,0.0,ink) _point(x0,ey+up,z0,u,0.0,ink)
   }
   gfx.draw_effect_vertices(_hall_mesh,_hall_verts)
   _hall_verts=0
}

fn crisp(int step) bool {
   "Small moving things after the antialiasing: 1 keeps them back, 0 stops that, 2 asks if any wait, 3 draws them."
   if step<2 { _hall_keep=step==1 if _hall_keep { _hall_kept_n=0 } return _hall_keep }
   if _hall_kept_n<3 { return false }
   if step==3 { gfx.draw_effect_vertices(_hall_kept,_hall_kept_n) _hall_kept_n=0 }
   true
}

fn draw(list eye,f64 time,f64 amount=1.0) {
   "Draw the exhibits the eye can see, far to near. Costs a few comparisons when it is elsewhere."
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2])
   if amount<=0.0 || !_hall_open(ex,ey,ez) { return }
   _ready()
   _hall_ex=ex _hall_ey=ey _hall_ez=ez _hall_verts=0 _hall_faces=0
   _feel(time)
   ;; Keep the clock small enough for the shader's 32-bit floats.
   def f64 clock=time-4096.0*float(int(time/4096.0))
   def list all=plan.hall()
   mut int n=0
   for i in range(all.len) { n=_rank(i,float(all[i][3]),float(all[i][4]),float(all[i][5]),n) }
   for k in range(n) {
      def int code=int(read_f(_hall_order,k*2))
      def f64 d2=read_f(_hall_order,k*2+1)
      def int detail=(d2<72.0 ? 0 : (d2<300.0 ? 1 : 2))+(amount<0.6 ? 1 : 0)
      def e=all[code]
      _wake(code,clock)
      _show(code,float(e[3]),float(e[4]),float(e[5]),float(e[6]),detail)
   }
   if _hall_faces>2 { gfx.draw_effect_vertices(_hall_body,_hall_faces-_hall_faces%3,true) }
   if _hall_verts>2 { gfx.draw_effect_vertices(_hall_mesh,_hall_verts-_hall_verts%3) }
   _hall_verts=0 _hall_faces=0
}
