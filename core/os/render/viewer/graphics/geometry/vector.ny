;; Three-component, metre-space vector helpers for procedural geometry and poses.
;; Normalizing a degenerate vector is a caller error, rather than a silent zero.
module core.os.render.viewer.graphics.geometry.vector(vadd,vsub,vscale,vmad,vcross,vdot,vunit)
use core
use core.math (sqrt)

fn vadd(list a,list b) list { [float(a[0])+float(b[0]),float(a[1])+float(b[1]),float(a[2])+float(b[2])] }

fn vsub(list a,list b) list { [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])] }

fn vscale(list a,f64 s) list { [float(a[0])*s,float(a[1])*s,float(a[2])*s] }

fn vmad(list a,list b,f64 s) list {
   "a plus b scaled by s, in one list."
   [float(a[0])+float(b[0])*s,float(a[1])+float(b[1])*s,float(a[2])+float(b[2])*s]
}

fn vcross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn vdot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn vunit(list a) list {
   def f64 n=sqrt(vdot(a,a))
   assert(n>0.000000001,"nondegenerate shell vector: "+to_str(a))
   vscale(a,1.0/n)
}
