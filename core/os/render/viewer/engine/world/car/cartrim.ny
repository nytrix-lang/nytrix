;; Fit hardware to vehicle attachment groups once, before the parked bake
;; or the live panel upload. Coordinates here are in chassis space, metres.
module core.os.render.viewer.engine.world.car.cartrim(fit,LENS)
use core
use core.common as cmn
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.geometry.car as shape

def int LENS=8
def int SEAL=0xff12100e,GRAPHITE=0xff292521,BEAD=0xff514942,NICKEL=0xffc7bcb1

fn _tri(ptr indices,int face,int a,int b,int c,bool reverse) {
   store32(indices,a,12*face)
   store32(indices,reverse ? c : b,12*face+4)
   store32(indices,reverse ? b : c,12*face+8)
}

fn _curve(f64 x) f64 {
   ;; Rounded rectangle with a soft transition to the flat sides.
   0.36*x+0.64*(x<0.0 ? -sqrt(-x) : sqrt(x))
}

;; Each section is [depth, half width, half height, colour, optional lift].
;; Single-vertex poles close the ends without degenerate triangles. The
;; lateral frame maps (u,v,depth) to (-z,y,x) on a door or mirror stalk.
fn _loft(list parts,str group,int finish,f64 side,f64 x,f64 y,f64 z,bool lateral,
   f64 slope,f64 rake,int sides,list rows) list {
   def int count=rows.len*sides
   def ptr p=malloc(count*24),nor=malloc(count*24),idx=malloc(count*24),col=malloc(count*4)
   if !p || !nor || !idx || !col {
      if p { free(p) }
      if nor { free(nor) }
      if idx { free(idx) }
      if col { free(col) }
      return parts
   }
   mut int n=0,faces=0,prev=0,prior=0
   for row in rows {
      def f64 d=row[0],w=row[1],h=row[2],lift=row.len>4 ? float(row[4]) : 0.0
      def int ink=row[3],size=w==0.0 ? 1 : sides,start=n
      mut int i=0
      while i<size {
         def f64 a=6.28318530718*float(i)/float(sides)
         def f64 u=w*_curve(cos(a)),v=h*_curve(sin(a))+lift
         def f64 depth=d+slope*u+rake*v
         write_f(p,3*n,side*(x+(lateral ? depth : u)))
         write_f(p,3*n+1,y+v)
         write_f(p,3*n+2,z+(lateral ? -u : depth))
         store32(col,ink,4*n)
         i+=1 n+=1
      }
      if prior>0 {
         i=0
         while i<sides {
            def int j=(i+1)%sides
            if prior>1 {
               _tri(idx,faces,prev+i,prev+j,size==1 ? start : start+i,side<0.0)
               faces+=1
            }
            if size>1 {
               _tri(idx,faces,prior==1 ? prev : prev+j,start+j,start+i,side<0.0)
               faces+=1
            }
            i+=1
         }
      }
      prior=size prev=start
   }
   def part={"group":group,"finish":finish,"n":n,"tris":faces,"pos":p,"nor":nor,"idx":idx,"col":col}
   shape.normals(part)
   parts.append(part)
}

fn _optic(list parts,str group,f64 side,f64 x,f64 y,f64 z,f64 w,f64 h,f64 toe) list {
   ;; The seal overlaps the cap. A narrow bright bevel runs round the
   ;; recessed, slightly convex silver surface. Its normal points aft.
   def list rim=_loft(parts,group,shape.TRIM,side,x,y,z,false,toe,0.035,32,[
         [0.006,0.90*w,0.87*h,SEAL],[-0.003,0.91*w,0.89*h,SEAL],
         [-0.004,0.94*w,0.93*h,BEAD],[-0.003,0.986*w,0.98*h,GRAPHITE],
         [0.001,w,h,GRAPHITE],[0.012,w,h,SEAL],[0.019,0.96*w,0.96*h,SEAL]])
   _loft(rim,group,LENS,side,x,y,z,false,toe,0.035,32,[
         [0.000,0.0,0.0,0xffd5bfaa],[0.00045,0.46*w,0.45*h,0xffd8c3ae],
         [0.0016,0.82*w,0.80*h,0xffd1bda7],[0.0025,0.925*w,0.91*h,0xffae9986]])
}

fn _pod(list parts,str group,f64 side,f64 x,f64 y,f64 z,bool cage) list {
   def int paint=shape.BODY_INK()
   def f64 w=cage ? 0.094 : 0.113,h=cage ? 0.062 : 0.069
   mut list out=_loft(parts,group,shape.PAINT,side,x,y,z,false,-0.23,0.035,32,[
         [0.012,0.96*w,0.97*h,paint],[0.019,w,h,paint],[0.038,1.01*w,0.994*h,paint],
         [0.065,0.96*w,0.932*h,paint],[0.087,0.82*w,0.80*h,paint],
         [0.102,0.60*w,0.60*h,paint],[0.110,0.35*w,0.36*h,paint],[0.114,0.0,0.0,paint]])
   out=_optic(out,group,side,x,y,z,w,h,-0.23)
   if cage {
      return _loft(out,group,shape.TRIM,side,0.690,0.291,0.636,true,0.0,0.0,16,[
            [-0.03,0.038,0.028,GRAPHITE],[0.040,0.039,0.030,GRAPHITE],
            [0.061,0.027,0.025,SEAL,0.013],[0.132,0.019,0.017,BEAD,0.154],[0.168,0.024,0.018,GRAPHITE,0.180]])
   }
   _loft(out,group,shape.TRIM,side,0.820,0.603,0.403,true,-0.06,0.0,20,[
         [-0.106,0.051,0.061,SEAL],[-0.043,0.054,0.060,GRAPHITE],[-0.031,0.050,0.056,BEAD],
         [-0.025,0.046,0.053,GRAPHITE],[0.012,0.035,0.030,GRAPHITE],[0.052,0.035,0.026,GRAPHITE],
         [0.059,0.037,0.028,SEAL],[0.068,0.036,0.027,BEAD],[0.096,0.035,0.023,GRAPHITE,0.005],
         [0.135,0.032,0.020,GRAPHITE,0.021]])
}

fn _coupe_door(list parts,str group,f64 side) list {
   ;; Curved upper door skin. The pull stands proud of its inset surround.
   mut list out=_loft(parts,group,shape.TRIM,side,0.839,0.428,-0.347,true,-0.009,-0.30,20,[
         [-0.009,0.104,0.036,SEAL],[0.002,0.104,0.036,GRAPHITE],[0.006,0.099,0.032,BEAD],
         [0.006,0.093,0.027,GRAPHITE],[0.003,0.088,0.024,SEAL],[0.003,0.0,0.0,SEAL]])
   out=_loft(out,group,shape.METAL,side,0.839,0.434,-0.332,true,-0.009,-0.30,16,[
         [0.001,0.071,0.010,GRAPHITE],[0.012,0.073,0.012,GRAPHITE],
         [0.021,0.069,0.010,NICKEL],[0.022,0.061,0.008,BEAD],[0.022,0.0,0.0,GRAPHITE]])
   out=_loft(out,group,shape.METAL,side,0.839,0.426,-0.424,true,-0.009,-0.30,12,[
         [0.003,0.010,0.010,GRAPHITE],[0.007,0.010,0.010,NICKEL],
         [0.008,0.007,0.007,BEAD],[0.008,0.0,0.0,GRAPHITE]])
   ;; Beltline gasket with a fine satin reveal, following the lower window.
   _loft(out,group,shape.TRIM,side,0.790,0.535,-0.066,false,0.0,0.0,12,[
         [-0.440,0.0,0.0,SEAL],[-0.435,0.008,0.009,GRAPHITE],
         [0.43,0.016,0.009,GRAPHITE],[0.445,0.0,0.0,SEAL]])
}

fn _louvers(list parts,f64 side) list {
   ;; Satin blades over the four existing dark wells in the coupe bonnet.
   ;; The lower edge drops into the well, the trailing edge lifts clear.
   mut list out=parts
   for i in range(4) {
      def f64 z=1.30+0.052*float(i)
      def f64 y=z<=1.43 ? 0.557-0.079167*(z-1.19) : 0.538-0.10625*(z-1.43)
      out=_loft(out,"shell",shape.TRIM,side,0.235,y,z,false,0.0,0.0,12,[
            [-0.015,0.0,0.0,SEAL,0.014],[-0.014,0.108,0.003,BEAD,0.014],
            [-0.010,0.113,0.004,GRAPHITE,0.013],[0.012,0.113,0.004,GRAPHITE,0.004],
            [0.015,0.107,0.003,SEAL,0.001],[0.016,0.0,0.0,SEAL,0.001]])
   }
   out
}

fn _stock_pod(ptr p,ptr idx,int t) bool {
   mut int j=0
   while j<3 {
      def int a=3*load32(idx,12*t+4*j)
      def f64 x=abs(read_f(p,a)),y=read_f(p,a+1),z=read_f(p,a+2)
      if x<0.728 || x>0.9 || y<0.528 || y>0.706 || z<0.373 || z>0.554 { return false }
      j+=1
   }
   true
}

;; The stock coupe has a separate 43-face pod and a matching inner lining
;; in each door mesh. Retire that island from the display copy only. Check
;; its topology before compacting, leaving custom door trims untouched.
fn _mount(dict part) {
   def ptr p=part["pos"],idx=part["idx"],nor=part["nor"],col=part["col"]
   def int n=part["n"],t=part["tris"]
   mut int i=0,hits=0
   while i<t { if _stock_pod(p,idx,i) { hits+=1 } i+=1 }
   if hits!=43 || hits==t { return }
   def ptr used=zalloc(4*n)
   if !used { return }
   i=0
   mut int at=0
   while i<t {
      if !_stock_pod(p,idx,i) {
         mut int j=0
         while j<3 {
            def int k=load32(idx,12*i+4*j)
            store32(idx,k,4*at) store32(used,1,4*k)
            at+=1 j+=1
         }
      }
      i+=1
   }
   mut int keep=0
   i=0
   while i<n {
      if load32(used,4*i)!=0 {
         if i!=keep {
            memcpy(p+keep*24,p+i*24,24)
            memcpy(nor+keep*24,nor+i*24,24)
            store32(col,load32(col,4*i),4*keep)
         }
         store32(used,keep,4*i)
         keep+=1
      }
      i+=1
   }
   i=0
   while i<at { store32(idx,load32(used,4*load32(idx,4*i)),4*i) i+=1 }
   part["n"]=keep part["tris"]=t-hits
   free(used)
}

;; Keep one mesh per panel and finish. Multiple blades, screws and seals
;; share a draw, while their separately computed hard normals survive.
fn _batch(list parts) list {
   mut dict bundles={}
   mut list order=[]
   for part in parts {
      def str key=to_str(part["group"])+"/"+to_str(part["finish"])
      if !bundles.contains(key) { bundles[key]=[] order=order.append(key) }
      bundles[key]=bundles[key].append(part)
   }
   mut list out=[]
   for key in order {
      def list group=bundles[key]
      if group.len==1 { out=out.append(group[0]) continue }
      mut int n=0,t=0
      for piece in group { n+=int(piece["n"]) t+=int(piece["tris"]) }
      def ptr p=malloc(n*24),nor=malloc(n*24),col=malloc(n*4),idx=malloc(t*12)
      if !p || !nor || !col || !idx {
         if p { free(p) }
         if nor { free(nor) }
         if col { free(col) }
         if idx { free(idx) }
         out=out.extend(group)
         continue
      }
      mut int base=0,offset=0
      for piece in group {
         def int vertices=piece["n"],indices=3*int(piece["tris"])
         memcpy(p+base*24,piece["pos"],vertices*24)
         memcpy(nor+base*24,piece["nor"],vertices*24)
         memcpy(col+base*4,piece["col"],vertices*4)
         def ptr src=piece["idx"]
         mut int j=0
         while j<indices { store32(idx,base+load32(src,4*j),4*(offset+j)) j+=1 }
         base+=vertices offset+=indices
      }
      out=out.append({"group":group[0]["group"],"finish":group[0]["finish"],"n":n,"tris":t,"pos":p,"nor":nor,"idx":idx,"col":col})
      shape.release(group)
   }
   out
}

fn fit(list parts,int shell,bool imported) list {
   "Consume a fresh shape.build result. Release the returned parts once via shape.release."
   if shell==8 { return parts }
   if shell==1 && imported && cmn.env_trim("NY_VEHICLE_GLB")!="" { return parts }
   ;; Retain each model's hinge, arm and housing. Use the existing glass
   ;; extents to fit the optic on both the generated and loaded variants.
   mut list out=[]
   mut bool found=false
   for part in parts {
      def str group=part["group"]
      if shell==1 && imported && (group=="door_l" || group=="door_r") && (int(part["finish"])==shape.PAINT || int(part["finish"])==shape.CLOTH) {
         _mount(part)
      }
      if group=="mirror_l" || group=="mirror_r" {
         found=true
         if int(part["finish"])==shape.METAL {
            def ptr p=part["pos"]
            mut f64 x0=9.0,y0=9.0,z0=9.0,x1= -9.0,y1= -9.0,z1= -9.0
            mut int i=0
            while i<int(part["n"]) {
               def f64 x=abs(read_f(p,3*i)),y=read_f(p,3*i+1),z=read_f(p,3*i+2)
               x0=low(x0,x) y0=low(y0,y) z0=low(z0,z)
               x1=high(x1,x) y1=high(y1,y) z1=high(z1,z)
               i+=1
            }
            def f64 side=group=="mirror_l" ? 1.0 : -1.0
            def int before=out.len
            out=_optic(out,group,side,(x0+x1)*0.5,(y0+y1)*0.5,(z0+z1)*0.5-0.006,
               (x1-x0)*0.55,(y1-y0)*0.57,shell>=4 ? -0.10 : -0.14)
            if out.len==before+2 { shape.release([part]) continue }
         }
      }
      out=out.append(part)
   }
   if !found {
      for side in [1.0,-1.0] {
         def str suffix=side>0.0 ? "_l" : "_r"
         if shell==0 { out=_pod(out,"mirror"+suffix,side,0.879,0.483,0.580,true) }
         elif shell==1 && imported {
            out=_pod(out,"mirror"+suffix,side,0.995,0.635,0.336,false)
            out=_coupe_door(out,"door"+suffix,side)
            out=_louvers(out,side)
         }
      }
   }
   ;; Use the same outlets as the jet emitter, including the staggered
   ;; tips on the twin-pipe shell. Roll back the rim into a dark bore.
   for tip in shape.PIPES(shell) {
      def f64 r=shell==2 && imported ? 0.035 : (shape.cage(shell) ? 0.052 : 0.044)
      out=_loft(out,"shell",shape.METAL,1.0,float(tip[0]),float(tip[1]),float(tip[2]),false,0.0,0.0,20,[
            [0.021,0.0,0.0,SEAL],[0.021,r*0.77,r*0.77,SEAL],
            [-0.015,r*0.82,r*0.82,GRAPHITE],[-0.019,r*0.88,r*0.88,BEAD],
            [-0.019,r*0.96,r*0.96,NICKEL],[-0.016,r,r,NICKEL],
            [0.009,r,r,BEAD],[0.013,r*0.94,r*0.94,GRAPHITE],[0.086,r*0.94,r*0.94,GRAPHITE]])
   }
   _batch(out)
}
