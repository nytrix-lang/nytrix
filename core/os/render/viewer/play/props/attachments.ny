;; Keywords: suppressor muzzle brake flash hider laser light optic red dot scope attachment
;; Gun attachments. Muzzle devices start at the crown and run to -Z; rail
;; pieces hang below y=0; optics sit on y=0. Turned profiles are
;; [radius, distance from the rear] in mm: down the bore and up the outside.
module core.os.render.viewer.play.props.attachments(names,create)
use core
use core.math (sin,cos)
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.play.props.draft as draft

fn names() list { ["Suppressor","SuppressorShort","Brake","FlashHider","Laser","Light","OpticDot","OpticMini","OpticBox","Scope"] }

;; Finish order shared by the black parts.
def int BLACK=0
def int GREY=1
def int BOLT=2
def int GLASS=3

fn _finishes(int r=121,int g=127,int b=123) list {
   [draft.paint("Black",41,41,41,0.3,0.55),draft.paint("Dark grey",56,56,56,0.3,0.55),draft.paint("Bolt",66,66,66,0.3,0.55),draft.paint("Lens",r,g,b,0.3,0.55)]
}

;; A rounded slot on one flat of a turned part; `mid` runs along the axis.
fn _vent(dict k,list flat,f64 half,list span,f64 a,f64 mid,list size,list low,f64 depth) {
   draft.slot(k,BLACK,BLACK,flat,draft.rect(-half,float(span[0]),half,float(span[1])),
      draft.oct(a,mid,float(size[0]),float(size[1]),float(size[2])),draft.oct(a,mid,float(low[0]),float(low[1]),float(low[2])),depth)
}

fn _brake(dict k) {
   def fr=draft.along()
   draft.lathe(k,BLACK,fr,6,[[0,12.52],[6.18,12.52],[6.18,4.17],[8.59,2.09],[8.59,0],[12.21,0],[13.56,2.09]])
   for side in range(6) {
      def flat=draft.facet(fr,6,side,13.56)
      def list bands=[2.09,14.6,25.04,38.6]
      for i in range(3) { _vent(k,flat,6.78,[bands[i],bands[i+1]],0.0,9.39+10.43*float(i),[2.26,4.17,1.04],[2.26,4.17,1.04],1.04) }
   }
   draft.lathe(k,BLACK,fr,6,[[13.56,38.6],[11.53,39.64],[11.53,40.68],[13.56,41.73],[13.56,45.9],[11.53,46.94],[11.53,47.99],[13.56,49.03],[13.56,58],[8.74,58],[8.74,50.07],[0,50.07]])
}

fn _flash_hider(dict k) {
   def fr=draft.along()
   draft.lathe(k,BLACK,fr,6,[[0,8],[4.63,8],[4.63,2],[5.78,2],[5.78,4],[6.94,4],[9.25,0],[10.4,0],[13,2]])
   for side in range(6) {
      def flat=draft.facet(fr,6,side,13.0)
      if side==0 || side==5 {
         ;; One long open slot on each upper flat, its ends sloped.
         draft.slot(k,BLACK,BLACK,flat,draft.rect(-6.5,2.0,6.5,42.0),draft.rect(-2.17,5.0,2.17,39.0),draft.rect(-2.17,6.0,2.17,38.0),1.0)
      } elif side==2 || side==3 {
         draft.face(k,BLACK,draft.place(flat,draft.rect(-6.5,2.0,6.5,42.0)))
      } else {
         _vent(k,flat,6.5,[2.0,26.0],0.0,15.0,[3.0,9.0,2.0],[2.7,8.1,1.8],1.0)
         _vent(k,flat,6.5,[26.0,42.0],0.0,33.0,[3.0,5.0,2.0],[2.7,4.5,1.8],1.0)
      }
   }
   draft.lathe(k,BLACK,fr,6,[[13,42],[10.4,46],[10.4,51],[9.25,52],[8.09,52],[8.09,60],[6.94,60],[6.94,50],[0,50]])
}

fn _suppressor(dict k) {
   def fr=draft.along()
   draft.lathe(k,BLACK,fr,6,[[0,28.7],[6.1,28.7],[6.1,2.4],[7.62,0],[10.39,0],[12.98,3.6],[12.98,50.3],[14.37,50.3]])
   def list bands=[50.3,70.63,82.6,94.58,114.9]
   for side in range(6) {
      def flat=draft.facet(fr,6,side,14.37)
      ;; Two staggered rows of vents, then one large one.
      for i in range(4) {
         def f64 grow=i==3 ? 0.6 : 0.0
         _vent(k,flat,7.185,[bands[i],bands[i+1]],i%2==0 ? -1.8 : 1.8,64.65+11.97*float(i)+grow,[1.8,4.79+grow,1.2],[1.62,4.31+grow,1.08],1.2)
      }
      _vent(k,flat,7.185,[119.7,143.7],0.0,131.7,[2.39,7.18,1.2],[2.15,6.46,1.08],1.2)
   }
   draft.lathe(k,BLACK,fr,6,[[14.37,114.9],[13.65,114.9],[13.65,119.7],[14.37,119.7]])
   draft.lathe(k,BLACK,fr,6,[[14.37,143.7],[12.93,143.7]])
   draft.lathe(k,GREY,fr,6,[[12.93,143.7],[12.93,147.3]])
   ;; The locking collar: a hexagon with a raised pad on every flat.
   mut list collar=[]
   for side in range(6) {
      def f64 t=1.0471975512*(float(side)+0.5),x=cos(t),y=sin(t)
      for p in [[12.44,-7.18],[12.44,-3.63],[13.64,-2.51],[13.64,2.51],[12.44,3.63]] {
         collar=collar.append([float(p[0])*x-float(p[1])*y,float(p[0])*y+float(p[1])*x])
      }
   }
   def list back=draft.place(fr,collar,147.3),front=draft.place(fr,collar,160.4)
   draft.loft(k,BLACK,[back,front],false,false)
   draft.ring(k,BLACK,front,draft.place(fr,draft.poly(6,11.6),160.4))
   def flip=draft.frame([0.0,0.0,0.0],[0.0,1.0,0.0],[-1.0,0.0,0.0])
   draft.ring(k,BLACK,draft.place(flip,collar,-147.3),draft.place(flip,draft.poly(6,12.93),-147.3))
   draft.lathe(k,BLACK,fr,6,[[11.6,160.4],[11.6,158],[10.22,158]])
   draft.lathe(k,GREY,fr,6,[[10.22,158],[10.22,170],[8.84,170]])
   draft.lathe(k,BLACK,fr,6,[[8.84,170],[8.84,165.2],[0,165.2]])
}

;; The tail's outline at one end of a grip groove, which leans with height.
fn _leaning(list outline,f64 d) list {
   mut list out=[]
   for p in outline { out=out.append([float(p[0]),float(p[1]),-(d+0.121*(9.48-float(p[1])))]) }
   out
}

fn _suppressor_short(dict k) {
   ;; Outlines face -Z, so x runs the other way round.
   def back=draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0]),front=draft.frame([0.0,0.0,0.0],[0.0,1.0,0.0],[1.0,0.0,0.0])
   def list can=draft.both([[5.107,-13.93],[9.286,-8.512],[9.286,8.512],[5.107,13.93]]),neck=draft.both([[4.643,-12.38],[7.738,-8.512],[7.738,8.512],[4.643,12.38]])
   ;; Rear lip and step.
   draft.loft(k,BLACK,[draft.place(back,neck,-1.55),draft.place(back,neck)],false,false)
   def f64 y=1.55
   mut list ream=draft.poly(6,6.19,0.5,0.0,y)
   draft.ring(k,BLACK,draft.place(back,neck),draft.place(back,ream))
   draft.ring(k,BLACK,draft.place(back,can,-1.55),draft.place(back,neck,-1.55))
   def bore=draft.along(0.0,y)
   draft.lathe(k,BLACK,bore,6,[[0,10.8],[5.3,10.8],[5.3,3.1],[6.19,3.1],[6.19,0]])
   ;; The can, with a panel let into each side.
   def list side=draft.place(back,can,-1.55),end=draft.place(back,can,-102.1)
   for s in range(can.len) {
      if s==1 || s==5 { continue }
      def int t=(s+1)%can.len
      draft.face(k,BLACK,[end[s],end[t],side[t],side[s]])
   }
   for s in [1.0,-1.0] {
      def flat=draft.frame([9.286*s,0.0,0.0],[0.0,-s,0.0],[0.0,0.0,-1.0])
      draft.slot(k,BLACK,GREY,flat,draft.rect(-8.512,1.55,8.512,102.1),draft.oct(0.0,81.25,4.64,11.6,1.55),draft.oct(0.0,81.25,4.64,11.6,1.55),0.77)
   }
   draft.ring(k,BLACK,draft.place(front,_swap(can),102.1),draft.place(front,_swap(neck),102.1))
   ;; The tail and its three leaning grip grooves.
   def list groove=draft.both([[4.643,-12.38],[6.964,-9.48],[6.964,9.48],[4.643,12.38]])
   mut list loops=[draft.place(front,_swap(neck),102.1)]
   for i in range(3) {
      def f64 d=106.4+6.2*float(i)
      for row in [[neck,d],[groove,d],[groove,d+3.1],[neck,d+3.1]] { loops=loops.append(_leaning(_mirrored(row[0]),float(row[1]))) }
   }
   loops=loops.append(draft.place(front,_swap(neck),130.0))
   draft.loft(k,GREY,loops,false,false)
   ream=draft.poly(6,6.19,0.0,y,0.0)
   draft.ring(k,GREY,draft.place(front,_swap(neck),130.0),draft.place(front,ream,130.0))
   draft.lathe(k,BLACK,bore,6,[[6.19,130],[6.19,120.7],[0,120.7]])
}

;; An [x,y] outline as [y,x], still counter-clockwise from the front.
fn _swap(list outline) list {
   mut list out=[]
   for p in _mirrored(outline) { out=out.append([p[1],p[0]]) }
   out
}

fn _mirrored(list outline) list {
   mut list out=[]
   mut int i=outline.len-1
   while i>=0 { out=out.append(outline[i]) i-=1 }
   out
}

;; The rail clamp of the laser and the light: two hooks over a flat bed.
fn _clamp(dict k,f64 size,f64 from,f64 to) {
   mut list out=[]
   for p in draft.both([[11.65,-12.71],[13.76,-9.53],[13.76,-2.12],[11.65,0],[8.47,0],[8.47,-2.12]]) { out=out.append([float(p[0])*size,float(p[1])*size]) }
   draft.prism(k,GREY,draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0]),out,-to,-from)
}

fn _laser(dict k) {
   def fr=draft.along(0.0,-20.12)
   draft.lathe(k,GLASS,fr,6,[[0,4.24],[3.82,4.24]])
   mut list rows=[[3.82,4.24],[5.46,2.12],[9.5,2.12],[9.5,0],[11.65,0]]
   for i in range(3) { for p in [[11.65,13.76],[10.48,13.98],[10.48,14.61],[11.65,14.82]] { rows=rows.append([p[0],float(p[1])+3.18*float(i)]) } }
   for p in [[11.65,25.41],[10.48,25.41]] { rows=rows.append(p) }
   draft.lathe(k,BLACK,fr,6,rows)
   for side in range(6) {
      def flat=draft.facet(fr,6,side,10.48)
      if side!=1 && side!=4 { draft.face(k,BLACK,draft.place(flat,draft.rect(-5.24,25.41,5.24,61.41))) continue }
      ;; Both sides carry a switch in a shallow well.
      draft.slot(k,BLACK,BLACK,flat,draft.rect(-5.24,25.41,5.24,61.41),draft.oct(0.0,42.35,4.66,10.59,1.1),draft.oct(0.0,42.35,4.66,10.59,1.1),1.16)
      def list key=draft.oct(0.0,42.35,3.49,9.53,0.48)
      draft.loft(k,GREY,[draft.place(flat,key,-1.16),draft.place(flat,key,1.16)],false)
   }
   draft.lathe(k,BLACK,fr,6,[[10.48,61.41],[11.53,64.59],[11.53,69.88],[8.84,69.88],[8.84,67.76],[6.15,67.76]])
   draft.lathe(k,GREY,fr,6,[[6.15,67.76],[6.15,70.94],[4.81,72],[0,72]])
   _clamp(k,1.0,26.47,58.24)
}

fn _light(dict k) {
   def fr=draft.along(0.0,-17.17)
   draft.lathe(k,BOLT,fr,6,[[0,1.67],[6.05,1.67]])
   mut list rows=[[6.05,1.67],[6.05,0],[7.98,0],[9.9,1.67]]
   ;; Three grip ribs, the body, then a ribbed cone up to the lamp head.
   for d in [5.83,10.0,14.17] { for p in [[9.9,0.0],[10.89,0.0],[10.89,2.5],[9.9,2.5]] { rows=rows.append([p[0],d+float(p[1])]) } }
   for p in [[9.9,22.5],[8.25,22.5],[8.25,49.17],[7.19,49.17],[7.19,51.67],[6.41,58.33],[8.36,58.33],[9.32,59.17],[9.32,70]] { rows=rows.append(p) }
   for i in range(3) {
      def f64 d=73.67+3.665*float(i),r=10.26+0.93*float(i)
      for p in [[r,d],[0.9*r,d],[0.9*r+0.42,d+1.83],[r+0.465,d+1.83]] { rows=rows.append(p) }
   }
   for p in [[13.05,84.67],[13.98,88.33],[13.98,110],[12.06,110],[10.85,107.5],[9.77,106.67]] { rows=rows.append(p) }
   draft.lathe(k,BLACK,fr,6,rows)
   draft.lathe(k,GLASS,fr,6,[[9.77,106.67],[0,106.67]])
   _clamp(k,0.787,23.33,48.33)
}

;; Optics -------------------------------------------------------------------
;; Hexagonal bolt or cap: a short prism with a bevelled face.
fn _hex(dict k,int f,list fr,f64 radius,f64 rise,f64 bevel,f64 turn=0.0) {
   draft.lathe(k,f,fr,6,[[radius,0.0],[radius,rise-bevel],[radius-1.155*bevel,rise],[0.0,rise]],turn)
}

;; Frames that face +X and -X, with the first axis along Z.
fn _right(f64 x,f64 y,f64 z) list { draft.frame([x,y,z],[0.0,0.0,1.0],[0.0,-1.0,0.0]) }

fn _left(f64 x,f64 y,f64 z) list { draft.frame([x,y,z],[0.0,0.0,1.0],[0.0,1.0,0.0]) }
def f64 BOX_X=1.66
def f64 BOX_Y=36.97

fn _optic_box(dict k) {
   def fr=draft.along(BOX_X,BOX_Y)
   def end=draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0])
   ;; Tube: bezel, lens and body, front and rear.
   draft.lathe(k,GLASS,fr,6,[[0,-33.27],[10.8,-33.27]])
   draft.lathe(k,BLACK,fr,6,[[10.8,-33.27],[10.8,-37.5],[12.02,-37.5],[13.23,-36.44],[13.23,-34.33]])
   draft.lathe(k,GREY,fr,6,[[13.23,-34.33],[14.46,-34.33],[14.46,-30.11],[16.9,-30.11]])
   for side in range(6) {
      def flat=draft.facet(fr,6,side,16.9)
      if side!=1 { draft.face(k,GREY,draft.place(flat,draft.rect(-8.45,-30.11,8.45,33.27))) continue }
      ;; A raised pad on the right-hand flat.
      def list pad=draft.oct(0.0,15.32,5.28,11.62,1.06)
      draft.ring(k,GREY,draft.place(flat,draft.rect(-8.45,-30.11,8.45,33.27)),draft.place(flat,pad))
      draft.loft(k,GREY,[draft.place(flat,pad),draft.place(flat,pad,1.06)],false)
   }
   draft.lathe(k,GREY,fr,6,[[16.9,33.27],[13.23,33.27]])
   draft.lathe(k,BLACK,fr,6,[[13.23,33.27],[13.23,36.44],[12.02,37.5],[10.8,37.5],[10.8,33.27]])
   draft.lathe(k,GLASS,fr,6,[[10.8,33.27],[0,33.27]])
   ;; Top turret.
   def top=draft.upright(BOX_X,0.0,-16.37)
   draft.lathe(k,GREY,top,6,[[7.61,48.9],[7.61,54.93],[8.45,54.93],[8.45,59.15],[7.23,60.21],[6.01,60.21],[6.01,59.15]])
   draft.lathe(k,BLACK,top,6,[[6.01,59.15],[0,59.15]])
   ;; Left side: a slotted brightness dial and a small cap with two pins.
   def dial=_left(-12.92,BOX_Y,8.98)
   draft.lathe(k,BLACK,dial,6,[[13.73,0],[13.73,3.38],[12.51,4.43]])
   def f64 c=0.5,s=0.866
   mut list slit=[],hexagon=draft.place(dial,draft.poly(6,12.51),4.43)
   for p in [[8.86,-2.085],[8.86,2.085],[-8.86,2.085],[-8.86,-2.085]] {
      def f64 a=float(p[0]),b=float(p[1])
      slit=slit.append([a*s-b*c,a*c+b*s])
   }
   draft.ring(k,BLACK,hexagon,draft.place(dial,slit,4.43))
   draft.loft(k,BLACK,[draft.place(dial,slit,4.43),draft.place(dial,slit,3.38)],false,false)
   draft.face(k,GREY,draft.place(dial,slit,3.38))
   _hex(k,BLACK,_left(-12.92,BOX_Y,-20.6),9.51,3.38,1.06)
   for pin in [[35.64,-23.47],[38.31,-17.73]] { _hex(k,BLACK,_left(-15.24,float(pin[0]),float(pin[1])),2.11,2.11,0.0,0.58) }
   ;; Riser, spacer and rail clamp.
   draft.prism(k,BLACK,end,draft.both([[9.51,11.62],[9.51,13.73],[7.4,15.85],[7.4,21.13],[9.51,23.24],[9.51,25.35]],BOX_X),-31.16,27.99)
   draft.prism(k,BLACK,end,draft.rect(BOX_X-8.45,10.56,BOX_X+8.45,11.62),-29.05,25.88)
   draft.prism(k,BLACK,end,draft.both([[9.51,2.11],[9.51,0],[11.62,0],[11.62,8.45],[9.51,10.56]],BOX_X),-33.27,30.11)
   for side in [1.0,-1.0] {
      def list lug=[[9.51,0.0],[12.68,0.0],[12.68,8.45],[10.56,10.56],[9.51,10.56]]
      mut list out=[]
      for i in range(lug.len) {
         def p=lug[side>0.0 ? i : lug.len-1-i]
         out=out.append([BOX_X+side*float(p[0]),p[1]])
      }
      draft.prism(k,GREY,end,out,-10.04,6.87)
      for z in [19.54,-22.72] {
         def f64 x=BOX_X+side*10.56
         _hex(k,BOLT,side>0.0 ? _right(x,4.23,z) : _left(x,4.23,z),4.23,3.17,1.06)
      }
   }
}

fn _optic_mini(dict k) {
   def end=draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0]),side=draft.frame([0.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   ;; Rail foot with a long pocket in each side.
   draft.prism(k,BLACK,end,draft.both([[10.31,2.15],[10.31,0],[15.04,0],[15.04,7.52]]),-20.16,19.12,[2,6])
   for s in [1.0,-1.0] {
      def flat=draft.frame([15.04*s,0.0,0.0],[0.0,0.0,-s],[0.0,1.0,0.0])
      def list hole=draft.rect(-0.16*s-15.41,2.15,-0.16*s+15.41,5.37)
      draft.slot(k,BLACK,BLACK,flat,draft.rect(s>0.0 ? -19.12 : -20.16,0.0,s>0.0 ? 20.16 : 19.12,7.52),hole,hole,0.86)
   }
   ;; Body core, then cheeks that leave a channel for the bolts.
   draft.prism(k,BLACK,side,[[7.52,-18.44],[21.7,-18.44],[21.7,5.37],[21.7,26],[17.4,26],[7.52,23.59]],-12.03,12.03)
   def list hood=[[7.52,-18.44],[10.18,-18.44],[10.18,19.12],[17.4,19.12],[17.4,10.53],[21.7,5.37],[21.7,26],[17.4,26],[7.52,23.59]]
   draft.prism(k,BLACK,side,hood,12.03,13.75)
   draft.prism(k,BLACK,side,hood,-13.75,-12.03)
   ;; Battery housing at the nose.
   def list wide=draft.both([[13.75,17.4],[13.75,21.7],[12.03,23.42]])
   draft.loft(k,BLACK,[draft.place(end,wide,-18.44),draft.place(end,wide,-9.84)],false)
   mut list loops=[]
   for row in [[11.17,15.68,-26.0,11.17,21.7,-26.0,10.46,23.42,-24.28],[13.75,13.81,-23.42,13.75,21.7,-23.42,12.03,23.42,-22.71],[13.75,10.18,-18.44,13.75,21.7,-18.44,12.03,23.42,-18.44]] {
      def f64 a=float(row[0]),b=float(row[3]),c=float(row[6])
      loops=loops.append([[a,row[1],row[2]],[b,row[4],row[5]],[c,row[7],row[8]],[-c,row[7],row[8]],[-b,row[4],row[5]],[-a,row[1],row[2]]])
   }
   draft.loft(k,BLACK,loops,false)
   def list nose=loops[0]
   draft.face(k,BLACK,[nose[5],nose[4],nose[1],nose[0]])
   draft.face(k,BLACK,[nose[4],nose[3],nose[2],nose[1]])
   ;; Hood around the window.
   def list arch=draft.both([[13.75,21.7],[13.75,29.43],[10.31,36.31],[3.438,40.61]]),window=draft.both([[12.03,23.42],[12.03,29.03],[8.99,35.11],[2.945,38.89]])
   def list rim=[draft.place(end,arch,5.37),draft.place(end,arch,24.28),draft.place(end,window,24.28),draft.place(end,window,5.37),draft.place(end,arch,5.37)]
   draft.loft(k,BLACK,rim,false,false)
   draft.face(k,GLASS,draft.place(end,window,19.12))
   draft.face(k,GLASS,draft.place(draft.frame([0.0,0.0,0.0],[0.0,1.0,0.0],[1.0,0.0,0.0]),_swap(window),-10.53))
   for z in [14.83,-14.05] { for s in [1.0,-1.0] { _hex(k,BOLT,s>0.0 ? _right(12.0,13.97,z) : _left(-12.0,13.97,z),3.44,2.61,0.86) } }
}

def f64 DOT_X= -0.477
def f64 DOT_Y=22.0

;; A flip-up lens cover's frame: tilted up from the tube, hinge at one end.
fn _cover(f64 y,f64 z,f64 lean) list {
   draft.frame([DOT_X,y,z],[0.0,cos(lean),sin(lean)],[1.0,0.0,0.0])
}

fn _optic_dot(dict k) {
   ;; The tube, twelve-sided, along +Z.
   def fr=draft.frame([DOT_X,DOT_Y,0.0],[0.0,1.0,0.0],[-1.0,0.0,0.0])
   def end=draft.frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0])
   def side=draft.frame([DOT_X,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   draft.lathe(k,0,fr,12,[[10.55,34.69],[10.55,-24.5],[12.79,-24.5],[12.79,-34.1],[13.98,-34.1],[13.98,-33.2],[15.03,-33.2],[15.03,-24.5],[13.98,-24.5],[13.98,-17.64],
         [12.21,-13.4],[12.21,24.18],[12.51,26.52],[11.65,28.35],[11.65,31.43],[12.88,31.43],[12.88,33.7],[11.65,33.7],[11.65,34.69],[10.55,34.69]])
   ;; Clamp band: two ears with a gap closed by bolts.
   def list ear=[[0.0,8.35],[7.6,8.35],[7.6,10.18],[11.82,15.18],[12.73,18.58],[15.53,18.58],[15.53,20.5],[12.3,20.85],[12.3,21.2],[15.53,21.14],[15.53,25.43],[12.73,25.43],[11.82,28.83],[7.41,33.83],[0.0,35.66]]
   def list tube=draft.poly(12,11.75,0.5,DOT_X,DOT_Y)
   draft.sleeve(k,0,end,draft.both(ear,DOT_X),tube,-12.22,4.59)
   for s in [1.0,-1.0] { for z in [-10.1,1.96] { draft.rod(k,0,[DOT_X+14.4*s,20.4,z],[DOT_X+14.4*s,21.3,z],0.85,8) } }
   for s in [1.0,-1.0] {
      for z in [-10.1,1.96] {
         ;; Bolt wells in the top of each ear.
         def well=draft.frame([DOT_X+14.1*s,25.47,z],[0.0,0.0,1.0],[1.0,0.0,0.0])
         draft.ring(k,0,draft.place(well,draft.poly(8,1.0,0.5)),draft.place(well,draft.poly(8,0.72,0.5)))
      }
   }
   ;; Rail foot, pierced by five holes.
   def list foot=draft.both([[6.56,3.32],[7.59,1.65],[6.56,0],[7.92,0],[7.92,3.76],[7.59,3.88],[7.59,5.79],[7.92,5.89],[7.92,6.34]],DOT_X)
   draft.prism(k,0,end,foot,-12.22,24.38,[5,11])
   def list posts=[-12.22,0.88,5.1,9.3,13.5,24.38]
   mut list left=[],right=[]
   for s in [1.0,-1.0] {
      def flat=draft.frame([DOT_X+7.59*s,0.0,0.0],[0.0,0.0,-s],[0.0,1.0,0.0])
      for i in range(5) {
         def f64 z0=float(posts[i]),z1=float(posts[i+1]),mid= -1.22+4.2*float(i)
         def list cell=s>0.0 ? draft.rect(-z1,3.88,-z0,5.79) : draft.rect(z0,3.88,z1,5.79)
         def list hole=draft.place(flat,draft.poly(6,0.95,0.0,-s*mid,4.85))
         draft.ring(k,0,draft.place(flat,cell),hole)
         if s>0.0 {
            def list through=draft.place(flat,draft.poly(6,0.95,0.0,-mid,4.85),-15.18)
            draft.loft(k,0,[hole,through],false,false)
         }
      }
   }
   draft.prism(k,0,end,draft.rect(DOT_X-7.6,6.34,DOT_X+7.6,9.0),-12.22,4.59)
   ;; Main housing with the switch cap on its flat top.
   def list housing=[[-7.33,9.31],[0.0,7.36],[7.32,9.31],[12.68,14.67],[14.65,22.0],[14.2,28.8],[12.68,32.69],[8.9,36.49],[-7.33,36.49],[-11.39,32.48],[-13.41,28.8],[-14.65,22.0],[-12.69,14.67]]
   mut list wall=[]
   for p in housing { wall=wall.append([DOT_X+float(p[0]),p[1]]) }
   draft.sleeve(k,0,end,wall,tube,5.51,24.18)
   draft.lathe(k,0,draft.upright(DOT_X,0.0,14.96),8,[[5.55,36.4],[5.55,39.4],[6.03,39.4],[6.03,40.2],[0,40.2]])
   ;; Battery tube.
   draft.lathe(k,0,draft.frame([12.2,36.49,0.0],[0.0,1.0,0.0],[-1.0,0.0,0.0]),8,[[0,3.98],[2.27,3.98],[3.79,4.22],[3.79,4.93],[3.49,4.93],[3.49,5.51],[3.79,5.51],[3.79,24.18],[3.56,24.18],[3.56,24.66],[3.79,24.66],[3.79,27.67],[1.67,28.32],[0,28.32]])
   ;; Flip covers: a solid cap at one end, a rimmed window at the other.
   draft.lathe(k,0,_flip(_cover(44.59,-15.06,1.1774)),12,[[0,0],[15.03,0],[15.03,1.74],[13.97,1.74],[13.97,0.38],[0,0.38]])
   draft.lathe(k,0,_flip(_cover(44.37,18.87,-1.0232)),12,[[7.13,1.04],[7.75,0],[8.56,0],[8.56,-1.16],[12.91,-1.16],[12.91,0],[11.83,0],[11.86,1.04],[9.97,1.04],[9.27,0.5],[8.24,0.5],[7.69,1.04],[7.13,1.04]])
   ;; Hinges: paired lugs on the tube, a knuckle and an arm to the cover.
   for s in [1.0,-1.0] {
      def f64 a=s>0.0 ? 3.75 : -5.64
      draft.prism(k,0,side,[[35.3,-33.2],[38.24,-34.69],[39.99,-34.42],[40.81,-33.2],[40.81,-30.69],[39.51,-29.43],[38.24,-28.21],[36.29,-26.35],[35.3,-26.35]],a,a+1.89)
      def f64 b=s>0.0 ? 3.25 : -4.86
      draft.prism(k,0,side,[[33.6,31.43],[37.7,31.43],[39.05,32.38],[39.05,33.67],[37.97,34.62],[36.57,33.91],[33.6,33.7]],b,b+1.61)
      def f64 c=s>0.0 ? 1.53 : -2.47
      draft.prism(k,0,side,[[36.8,29.33],[37.79,29.94],[37.96,32.04],[38.68,33.03],[37.96,34.04],[36.8,33.64],[36.8,32.04]],c,c+0.94)
   }
   draft.prism(k,0,side,[[37.2,-33.43],[40.43,-32.93],[40.43,-31.71],[39.6,-28.1],[39.0,-28.4],[38.7,-31.5],[37.2,-31.71]],-2.84,2.84)
   draft.rod(k,0,[DOT_X-3.75,39.35,-32.9],[DOT_X+3.75,39.35,-32.9],0.55,8)
   draft.rod(k,0,[DOT_X-3.25,37.6,33.03],[DOT_X+3.25,37.6,33.03],0.6,8)
   draft.prism(k,0,side,[[36.2,28.6],[37.8,29.6],[37.6,32.4],[36.6,32.4]],-1.6,1.6)
}

;; Turn a cover so that its face points up and away from the tube.
fn _flip(list fr) list {
   float(fr[3][1])>0.0 ? fr : draft.frame(fr[0],fr[2],fr[1])
}

;; Variable scope -----------------------------------------------------------
def f64 BORE=78.0
def f64 TURRET_Z= -61.5
def int BODY=0
def int RING=1
def int LINES=2
def int RED=3
def int PANE=4

;; Turret profile: base, collar, waist and a chamfered cap.
fn _turret(dict k,list fr,list d,f64 wide) {
   def f64 r=wide
   draft.lathe(k,BODY,fr,8,[[r,d[0]],[r,d[1]],[r+0.8,d[1]],[r+0.8,d[2]],[r+0.13,d[3]],[r+0.13,d[4]],[r+0.76,d[5]],[r+0.76,d[6]],[r-0.92,d[7]],[0.0,d[7]]])
}

;; One ring mount around the tube, its lugs and four sunk bolts.
fn _mount(dict k,f64 mid) {
   def f64 half=9.24
   def end=draft.frame([0.0,BORE,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0]),front=draft.frame([0.0,BORE,0.0],[0.0,1.0,0.0],[1.0,0.0,0.0])
   def list outline=draft.both([[9.44,-22.64],[10.34,-15.1],[20.2,-2.66],[20.2,2.66],[10.34,15.1]])
   draft.ring(k,RING,draft.place(end,outline,mid+half),draft.place(end,draft.poly(8,13.69),mid+half))
   draft.ring(k,RING,draft.place(front,_swap(outline),half-mid),draft.place(front,draft.poly(8,13.69),half-mid))
   draft.box(k,RING,[-10.34,BORE+15.08,mid-half],[10.34,BORE+15.1,mid+half])
   draft.face(k,RING,[[-9.44,55.36,mid-half],[9.44,55.36,mid-half],[9.44,55.36,mid+half],[-9.44,55.36,mid+half]])
   for right in [false,true] {
      kit.mirror(k,right)
      draft.face(k,RING,[[9.44,55.36,mid-half],[10.34,62.9,mid-half],[10.34,62.9,mid+half],[9.44,55.36,mid+half]])
      draft.loft(k,RING,[[[20.2,BORE-2.66,mid-half],[20.2,BORE+2.66,mid-half],[20.2,BORE+2.66,mid+half],[20.2,BORE-2.66,mid+half]],
            [[22.84,BORE-2.66,mid-half+2.07],[22.84,BORE+2.66,mid-half+2.07],[22.84,BORE+2.66,mid+half-2.07],[22.84,BORE-2.66,mid+half-2.07]]],false)
      ;; Sloped shoulders, notched around the bolts.
      for up in [1.0,-1.0] {
         mut list edge=[[10.34,mid+half],[20.2,mid+half]]
         for z in [mid+4.67,mid-4.67] {
            def list notch=[[20.2,1.18],[19.71,2.03],[17.68,2.87],[15.66,2.03],[14.82,0.0],[15.66,-2.03],[17.68,-2.87],[19.71,-2.03],[20.2,-1.18]]
            mut list wall=[]
            for p in notch { def list q=[p[0],z+float(p[1])] edge=edge.append(q) wall=wall.append(q) }
            for i in range(wall.len-1) {
               def list a=wall[i],b=wall[i+1]
               def list w=[[a[0],BORE+up*_shoulder(float(a[0])),a[1]],[b[0],BORE+up*_shoulder(float(b[0])),b[1]],[b[0],BORE+up*2.66,b[1]],[a[0],BORE+up*2.66,a[1]]]
               draft.face(k,RING,up>0.0 ? w : _mirrored(w))
            }
            draft.rod(k,RING,[17.68,BORE,z],[17.68,BORE+up*(up>0.0 ? 4.72 : 2.84),z],2.85,8)
         }
         edge=edge.append([20.2,mid-half]) edge=edge.append([10.34,mid-half])
         mut list pts=[]
         for q in edge { pts=pts.append([q[0],BORE+up*_shoulder(float(q[0])),q[1]]) }
         draft.cap(k,RING,up>0.0 ? pts : _mirrored(pts))
      }
   }
   kit.mirror(k,false)
}

;; Height of a ring's sloped shoulder above the bore.
fn _shoulder(f64 x) f64 { 15.1-1.2617*(x-10.34) }

fn _line(dict k,int f,f64 x0,f64 y0,f64 x1,f64 y1,f64 z) { draft.face(k,f,[[x0,y0,z],[x1,y0,z],[x1,y1,z],[x0,y1,z]]) }

;; The reticle plate at the front focal plane: a crosshair ruled in half
;; units, a dotted hold-over tree and a broken red ring.
fn _reticle(dict k) {
   def f64 z= -96.27,y=BORE,unit=0.525
   for s in [-1.0,1.0] {
      ;; A heavy post that comes to a point, ticked where it starts to narrow.
      draft.face(k,LINES,[[s*5.45,y-0.03,z],[s*7.87,y-0.54,z],[s*12.41,y-0.54,z],[s*12.41,y+0.54,z],[s*7.87,y+0.54,z],[s*5.45,y+0.03,z]])
      _line(k,LINES,s*7.87-0.03,y-0.81,s*7.87+0.03,y+0.81,z)
      _line(k,LINES,s>0.0 ? 0.27 : -5.25,y-0.03,s>0.0 ? 5.25 : -0.27,y+0.03,z)
      for i in range(1,11) {
         def f64 x=s*(0.0+unit*float(i)),h=i==10 ? 0.8 : (i==5 ? 0.54 : (i<3 ? 0.11 : (i%2==1 ? 0.28 : 0.07)))
         _line(k,LINES,x-0.027,y-h,x+0.027,y+h,z)
      }
      ;; Hold-over dots on both sides of the stem.
      for row in range(10) {
         def f64 yy=y-0.525-unit*float(row)
         for i in range(1,row<2 ? 3 : (row==2 ? 4 : (row==3 ? 5 : 6))) { _line(k,LINES,s*unit*float(i)-0.05,yy-0.05,s*unit*float(i)+0.05,yy+0.05,z) }
      }
      for arc in [[[0.20,1.07],[0.78,0.82]],[[0.78,0.82],[1.02,0.39]],[[0.94,-0.34],[0.69,-0.68]]] {
         def a=arc[0],b=arc[1]
         mut list bar=[]
         for p in [[a,1.0],[b,1.0],[b,0.88],[a,0.88]] { bar=bar.append([s*float(p[0][0])*float(p[1]),y+float(p[0][1])*float(p[1]),z]) }
         draft.face(k,RED,bar)
      }
   }
   draft.face(k,LINES,[[-0.54,65.59,z],[0.54,65.59,z],[0.54,67.49,z],[0.0,72.23,z],[-0.54,67.49,z]])
   for h in [67.49,70.13] { _line(k,LINES,-0.81,float(h)-0.03,0.81,float(h)+0.03,z) }
   _line(k,LINES,-0.03,72.75,0.03,77.73,z)
   for i in range(10) { _line(k,LINES,i%2==0 ? -0.28 : -0.07,72.75+unit*float(i),i%2==0 ? 0.28 : 0.07,72.81+unit*float(i),z) }
   def plate=draft.frame([0.0,BORE,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0])
   draft.face(k,RED,draft.place(plate,draft.poly(8,0.07),z))
   ;; The coarse cross and dot at the rear focal plane.
   _line(k,LINES,-6.38,y-0.09,-0.76,y+0.09,64.13)
   _line(k,LINES,0.76,y-0.09,6.38,y+0.09,64.13)
   _line(k,LINES,-0.09,72.45,0.09,77.24,64.13)
   draft.face(k,RED,draft.place(plate,draft.poly(8,0.16),64.13))
}

fn _scope(dict k) {
   def tube=draft.frame([0.0,BORE,0.0],[0.0,1.0,0.0],[-1.0,0.0,0.0])
   draft.lathe(k,BODY,tube,8,[[12.06,-121.74],[13.86,-121.74],[13.86,-115.79],[13.69,-115.79],[13.69,-0.25],[15.59,3.96],[17.76,6.89],[17.76,14.59],[16.89,14.59],[16.89,19.73],[16.04,19.73],
         [16.04,23.15],[16.41,23.15],[17.41,23.86],[17.86,52.18],[17.86,81.01],[15.51,81.01],[15.51,26.12],[12.06,18.03],[12.06,-121.74]])
   draft.lathe(k,PANE,tube,8,[[0,73.08],[15.58,73.08],[15.58,74.33],[0,74.33]])
   draft.lathe(k,PANE,tube,8,[[0,-115.72],[12.23,-115.72],[12.23,-114.47],[0,-114.47]])
   ;; Two knurled rings and the throw lever's stub.
   draft.lathe(k,RING,tube,8,[[16.62,7.3],[18.55,7.3],[18.55,9.37],[18.02,10.17],[18.02,12.07],[18.55,12.88],[18.55,14.94],[16.62,14.94],[16.62,7.3]])
   draft.lathe(k,RING,tube,8,[[17.29,29.18],[18.79,29.18],[18.79,32.1],[18.25,33.09],[18.25,35.62],[18.79,36.61],[18.79,39.53],[17.29,39.53],[17.29,29.18]])
   draft.lathe(k,RING,_left(0.0,BORE,12.45),8,[[3.96,16.2],[3.96,19.38],[1.09,19.38],[1.09,18.87],[0,18.87]])
   ;; Turret saddle: a cube with every edge cut, open where the tube passes.
   def end=draft.frame([0.0,BORE,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0])
   mut list loops=[]
   for row in [[-79.46,12.72,0.0],[-74.21,17.96,5.24],[-48.78,17.96,5.24],[-43.53,12.72,0.0]] { loops=loops.append(draft.place(end,draft.oct(0.0,0.0,float(row[1]),float(row[1]),float(row[2])),float(row[0]))) }
   draft.loft(k,BODY,loops,false,false)
   for z in [-79.46,-43.53] {
      for sx in [1.0,-1.0] { for sy in [1.0,-1.0] {
            def list p=[[12.72*sx,BORE+12.72*sy,z],[2.35*sx,BORE+12.72*sy,z],[9.68*sx,BORE+9.68*sy,z],[12.72*sx,BORE+2.35*sy,z]]
            draft.cap(k,BODY,(sx*sy>0.0)==(z> -50.0) ? p : _mirrored(p))
         } }
   }
   _turret(k,draft.upright(0.0,0.0,TURRET_Z),[92.68,99.53,100.85,101.68,102.87,104.15,105.47,106.38],15.03)
   def list out=[14.21,23.45,24.85,25.73,27.01,28.38,29.78,30.75]
   _turret(k,_right(0.0,BORE,TURRET_Z),out,16.02)
   _turret(k,_left(0.0,BORE,TURRET_Z),out,16.02)
   ;; Cantilever base, rail feet and cross bolts.
   _mount(k,-12.46)
   _mount(k,-90.63)
   def bar=draft.frame([0.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   draft.prism(k,RING,bar,[[48.75,-97.77],[50.23,-99.67],[55.9,-99.67],[55.9,-81.48],[54.41,-79.94],[54.41,-24.82],[48.75,-24.82]],-8.47,8.47)
   def list thin=draft.place(end,draft.rect(-8.47,48.75-BORE,8.47,54.41-BORE),-24.82),thick=draft.rect(-10.15,48.75-BORE,10.15,57.32-BORE)
   draft.loft(k,RING,[thin,draft.place(end,thick,-21.55),draft.place(end,thick,-2.77)],false)
   for right in [false,true] {
      kit.mirror(k,right)
      for foot in [[8.36,-56.62],[9.92,-11.86]] {
         def fr=draft.frame([0.0,46.4,foot[1]],[0.0,1.0,0.0],[0.0,0.0,1.0])
         def list pad=draft.rect(-8.2,-9.84,8.2,9.84)
         draft.loft(k,RING,[draft.place(fr,pad,float(foot[0])),draft.place(fr,pad,14.18),draft.place(fr,draft.rect(-7.58,-9.09,7.58,9.09),15.25)])
      }
   }
   kit.mirror(k,false)
   for z in [-11.86,-56.62] { draft.rod(k,BODY,[-19.44,45.91,z],[16.14,45.91,z],4.92,8) }
   _reticle(k)
}

;; --------------------------------------------------------------------------
fn create(str name) dict {
   mut list finishes=_finishes()
   if name=="Laser" { finishes=_finishes(65,94,126) }
   if name=="Light" { finishes=_finishes(231,231,231) }
   if name=="OpticDot" { finishes=[draft.paint("Black",48,51,54,0.5,0.45)] }
   if name=="Scope" { finishes=[draft.paint("Anodised",32,32,32,0.0,0.80),draft.paint("Mount",3,3,3,0.0,0.80),draft.paint("Reticle",0,0,0,0.0,0.80),draft.paint("Illuminated",255,3,0,0.0,0.80),draft.paint("Glass",127,168,182,0.0,0.72,0.05)] }
   def ctx=draft.begin(name,finishes),k=kit.create(finishes.len,9000,21000)
   if name=="Suppressor" { _suppressor(k) }
   elif name=="SuppressorShort" { _suppressor_short(k) }
   elif name=="Brake" { _brake(k) }
   elif name=="FlashHider" { _flash_hider(k) }
   elif name=="Laser" { _laser(k) }
   elif name=="Light" { _light(k) }
   elif name=="OpticDot" { _optic_dot(k) }
   elif name=="OpticMini" { _optic_mini(k) }
   elif name=="OpticBox" { _optic_box(k) }
   else { _scope(k) }
   _=kit.still(k,ctx,name)
   ctx
}
