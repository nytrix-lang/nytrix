;; Keywords: hand grenade frag stun flash lever pin ring icosphere
;; Hand grenades, centred on the origin with the fuse up. The fuse, lever and
;; pin are drawn in a frame that is turned a little about the body.
module core.os.render.viewer.play.props.grenades(names,create)
use core
use core.math (sin,cos,sqrt,atan2,abs)
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.play.props.draft as draft

fn names() list { ["FragGranade","FlashGrenade"] }

;; The upright plane of a lever: [out, up], turned `yaw` radians about Y.
fn _plane(f64 yaw,f64 x=0.0,f64 z=0.0) list { draft.frame([x,0.0,z],[cos(yaw),0.0,-sin(yaw)],[0.0,1.0,0.0]) }

;; Fragmentation grenade ----------------------------------------------------
;; A faceted ball: an icosahedron with every edge halved. The crown is cut
;; flat for the neck.
fn _ball(dict k,f64 x,f64 y,f64 radius,f64 crown,f64 yaw) {
   def f64 ring=0.894427,level=0.447214
   mut list tips=[[0.0,1.0,0.0]]
   for low in [false,true] {
      for i in range(5) {
         def f64 t=yaw+1.2566370614*(float(i)+(low ? 0.5 : 0.0))
         tips=tips.append([ring*cos(t),low ? -level : level,ring*sin(t)])
      }
   }
   tips=tips.append([0.0,-1.0,0.0])
   mut list tris=[]
   for i in range(5) {
      def int a=1+i,b=1+(i+1)%5,c=6+i,d=6+(i+1)%5
      tris=tris.append([0,b,a]) tris=tris.append([a,b,c]) tris=tris.append([c,b,d]) tris=tris.append([11,c,d])
   }
   for t in tris {
      def list a=tips[t[0]],b=tips[t[1]],c=tips[t[2]]
      def ab=v.vunit(v.vadd(a,b)),bc=v.vunit(v.vadd(b,c)),ca=v.vunit(v.vadd(c,a))
      for f in [[a,ab,ca],[ab,b,bc],[ca,bc,c],[ab,bc,ca]] {
         mut list pts=[]
         for p in f {
            def f64 h=y+radius*float(p[1])
            pts=pts.append([x+radius*float(p[0]),h>crown ? crown : h,radius*float(p[2])])
         }
         draft.face(k,0,pts)
      }
   }
}

fn _frag(dict ctx) {
   ctx["doc"]["materials"]=[draft.paint("Green",111,125,40),draft.paint("Grey",82,82,82)]
   def fuse=_plane(0.035)
   mut k=kit.create(2,1200,3000)
   _ball(k,-3.57,-9.17,45.83,29.87,-0.3492)
   draft.lathe(k,0,draft.upright(-3.57),23,[[0,28.94],[8.39,28.94],[8.39,37.31],[0,37.31]])
   _=kit.still(k,ctx,"Body_0")
   ;; Fuse block.
   k=kit.create(2,200,400)
   draft.prism(k,1,fuse,[[-12.31,34.77],[25.55,34.77],[13.41,54.57],[-12.31,54.57]],-8.8,8.54)
   _=kit.still(k,ctx,"Body_1")
   ;; Lever: folded over the block and swept down around the ball. The rear
   ;; of its top is slotted.
   k=kit.create(2,400,900)
   def list out=[[-3.2,54.8],[15.6,54.8],[34.55,25.14],[44.28,7.85],[49.07,-9.44],[40.66,-40.89],[36.2,-45.12]]
   def list under=[[-3.2,53.1],[12.93,52.79],[31.99,24.04],[41.65,7.66],[46.37,-8.72],[37.96,-40.17],[33.98,-43.43]]
   ;; `strap` wants the strip to the left of the outer edge.
   draft.strap(k,1,fuse,_back(out),_back(under),-9.72,9.46)
   for z in [[-9.72,-5.26],[5.0,9.46]] { draft.strap(k,1,fuse,[[-3.2,54.8],[-12.36,54.8]],[[-3.2,53.1],[-12.36,53.34]],float(z[0]),float(z[1])) }
   _pin(k,fuse,-13.45,53.0,2.2,-10.5,10.3)
   _=kit.still(k,ctx,"Lug_0")
   ;; Pin and pull ring.
   k=kit.create(2,1800,4200)
   _pin(k,fuse,8.8,50.3,1.13,3.7,14.6)
   def n=v.vunit([0.027,0.653,0.757]),side=v.vunit(v.vcross(n,[0.0,1.0,0.0]))
   draft.hoop(k,1,draft.frame([10.01,37.19,25.22],side,v.vcross(n,side)),15.73,3.93,2.46,9,12,0.27)
   _=kit.still(k,ctx,"Torus_0")
}

fn _pin(dict k,list fr,f64 out,f64 y,f64 radius,f64 from,f64 to) {
   "A round bar straight through a lever plane."
   draft.lathe(k,1,draft.frame(draft.place(fr,[[out,y]])[0],fr[1],fr[2]),10,[[0.0,from],[radius,from],[radius,to],[0.0,to]])
}

fn _back(list pts) list {
   mut list out=[]
   mut int i=pts.len-1
   while i>=0 { out=out.append(pts[i]) i-=1 }
   out
}

;; Stun grenade -------------------------------------------------------------
def f64 STUN_X= -4.4
def f64 STUN_Z= -5.02
def f64 TUBE_R=15.42
def f64 CORE_R=7.0
def f64 PORT_R=6.25
def list PORT_Y=[-26.33,-7.81,8.9]

;; A point on the tube wall, `t` radians round from a column of ports.
fn _wall(f64 mid,f64 t,f64 y,f64 r) list { [STUN_X+r*sin(mid+t),y,STUN_Z+r*cos(mid+t)] }

;; The tube: four columns of three ports, each a short bore to the core.
fn _ports(dict k) {
   def f64 low= -35.8,high=21.65
   def list ys=PORT_Y
   for col in range(4) {
      def f64 mid=1.5707963268*float(col)-0.3142
      for row in range(3) {
         def f64 y0=row==0 ? low : 0.5*(float(ys[row-1])+float(ys[row])),y1=row==2 ? high : 0.5*(float(ys[row])+float(ys[row+1])),y=float(ys[row])
         mut list edge=[],edge_n=[],rim=[],rim_n=[],deep=[]
         ;; The cell's border follows the wall, so neighbours share corners.
         for i in range(5) { def f64 t=0.3926990817*(float(i)-2.0) edge=edge.append(_wall(mid,t,y0,TUBE_R)) edge_n=edge_n.append([sin(mid+t),0.0,cos(mid+t)]) }
         for i in range(5) { def f64 t=0.3926990817*(2.0-float(i)) edge=edge.append(_wall(mid,t,y1,TUBE_R)) edge_n=edge_n.append([sin(mid+t),0.0,cos(mid+t)]) }
         for i in range(14) {
            def f64 a=0.4487989505*(float(i)+0.5),x=PORT_R*cos(a),h=y+PORT_R*sin(a)
            def f64 t=atan2(x,sqrt(TUBE_R*TUBE_R-x*x))
            rim=rim.append(_wall(mid,t,h,TUBE_R)) rim_n=rim_n.append([sin(mid+t),0.0,cos(mid+t)])
            ;; Bores of neighbouring columns meet on the diagonals.
            mut f64 d=sqrt(CORE_R*CORE_R-x*x)-0.1
            if d<abs(x) { d=abs(x) }
            deep=deep.append([STUN_X+x*cos(mid)+d*sin(mid),h,STUN_Z-x*sin(mid)+d*cos(mid)])
         }
         draft.ring(k,0,edge,rim,[edge_n,rim_n])
         draft.loft(k,0,[rim,deep],false,false)
      }
   }
}

fn _stun(dict ctx) {
   ctx["doc"]["materials"]=[draft.paint("Dark grey",92,92,92),draft.paint("Black",37,37,37)]
   def body=draft.upright(STUN_X,0.0,STUN_Z)
   mut k=kit.create(2,3000,6000)
   _ports(k)
   ;; Head block and lever.
   def fuse=_plane(-0.3217)
   ;; The front of the block narrows down to the lever.
   mut list loops=[]
   for row in [[35.64,12.5,-6.68,0.07],[50.0,11.25,-10.0,3.15]] {
      def list back=[[-10.88,row[0]]],nose=[[row[1],row[0]]]
      loops=loops.append([draft.place(fuse,back,-10.0)[0],draft.place(fuse,back,3.15)[0],draft.place(fuse,nose,float(row[3]))[0],draft.place(fuse,nose,float(row[2]))[0]])
   }
   draft.loft(k,0,loops)
   draft.strap(k,0,fuse,[[15.66,-21.22],[18.46,-21.22],[21.42,29.71],[13.75,35.64]],[[15.66,-18.0],[16.98,-18.0],[19.93,29.71],[12.25,35.64]],-6.68,0.07)
   _=kit.still(k,ctx,"Grenade_0")
   ;; Caps, neck and the dark core behind the ports.
   k=kit.create(2,1200,3000)
   draft.lathe(k,1,body,15,[[0,-50],[13.44,-50],[17.3,-48.2],[17.3,-38.25],[15.5,-35.78]],0.25)
   draft.lathe(k,1,body,15,[[15.5,21.65],[18.23,24.02],[18.23,31.02],[14.8,32.53],[9.23,32.53],[9.23,36.62],[0,36.62]],0.25)
   draft.lathe(k,1,body,15,[[CORE_R,-36.15],[CORE_R,22.0]],0.25)
   _=kit.still(k,ctx,"Grenade_1")
   ;; Pull ring and pin.
   k=kit.create(2,900,2100)
   def n=v.vunit([-0.232,0.677,0.698]),e=[0.886,-0.148,0.439]
   def a=v.vunit(v.vsub(e,v.vscale(n,v.vdot(e,n))))
   draft.hoop(k,0,draft.frame([0.44,36.19,13.07],a,v.vcross(n,a)),10.72,2.6,2.68,7,7,-0.272)
   draft.rod(k,0,[6.87,42.13,-2.26],[3.87,42.13,6.76],0.84,15)
   _=kit.still(k,ctx,"Pin_0")
}

fn create(str name) dict {
   def ctx=draft.begin(name,[])
   if name=="FlashGrenade" { _stun(ctx) } else { _frag(ctx) }
   ctx
}
