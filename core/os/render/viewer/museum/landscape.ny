;; Prism's garden.py contour_landscape and limestone_ground.py, in the
;; assembled glTF orientation. The first two rings form the dry valley floor.
module core.os.render.viewer.museum.landscape(escarpment,grove)
use core
use core.math (sin,cos,sqrt)

fn escarpment() dict {
   def int count=180
   def radii=[41.0,56.0,64.0,73.0,80.0,92.0,108.0,120.0,210.0]
   mut list p=[],n=[],ix=[]
   for ring in range(radii.len) {
      for j in range(count) {
         def f64 a=6.283185307179586*float(j)/float(count)
         def f64 ridge=2.1+1.15*sin(3.0*a+0.3)+0.64*cos(7.0*a)+0.33*sin(15.0*a+0.2)
         def f64 r=float(radii[ring])+(ring==8 || ring==0 ? 0.0 : 1.6*cos(a*5.0+0.42*float(ring)))
         def f64 far=3.0+1.54*cos(4.0*a-1.6)+0.87*sin(9.0*a)+0.42*cos(19.0*a)
         def f64 y=ring<2 ? -1.06 : ring==2 ? 0.62*ridge : ring==3 ? 2.0+2.25*ridge :
         ring==4 ? 1.1+ridge : ring==5 ? 2.4+1.73*far : ring==6 ? 4.2+3.16*far : ring==7 ? 1.5+far : -0.32
         p=p.append(-r*sin(a)).append(y).append(-r*cos(a))
         if ring>0 {
            def int u=(ring-1)*count+j
            def int v=(ring-1)*count+(j+1)%count
            ix=ix.extend([u,u+count,v+count,u,v+count,v])
         }
      }
   }
   ;; Cross radial and angular derivatives. Wrap at the seam so the
   ;; silhouette stays smooth even in a long, grazing light.
   for ring in range(radii.len) {
      for j in range(count) {
         def int i=ring*count+j
         def int a=3*(ring==0 ? i : i-count)
         def int b=3*(ring==radii.len-1 ? i : i+count)
         def int c=3*(ring*count+(j+count-1)%count)
         def int d=3*(ring*count+(j+1)%count)
         def f64 u=float(p[b])-float(p[a]),v=float(p[b+1])-float(p[a+1]),w=float(p[b+2])-float(p[a+2])
         def f64 s=float(p[d])-float(p[c]),t=float(p[d+1])-float(p[c+1]),h=float(p[d+2])-float(p[c+2])
         def f64 x=v*h-w*t,y=w*s-u*h,z=u*t-v*s
         def f64 inv=1.0/sqrt(x*x+y*y+z*z)
         n=n.append(x*inv).append(y*inv).append(z*inv)
      }
   }
   def int centre=radii.len*count
   p=p.extend([0.0,-1.2,0.0])
   n=n.extend([0.0,1.0,0.0])
   for j in range(count) { ix=ix.extend([centre,j,(j+1)%count]) }
   {"positions":p,"normals":n,"indices":ix}
}

;; Prism garden.py used eleven-sided, wind-leaning profiles. A single
;; grove has two batches, repeated with different bearings on the apron.
fn grove(bool crown) dict {
   def profile=crown ? [[0.15,0.22],[0.19,0.62],[0.31,1.0],[0.48,0.92],
      [0.64,0.79],[0.78,0.59],[0.90,0.32],[1.0,0.028]] : [[0.0,0.18],[0.24,0.12]]
   mut list p=[],n=[],ix=[]
   for tree in range(7) {
      def f64 seed=float(tree)
      def f64 d=1.07*sqrt(seed)
      def f64 x=d*cos(seed*2.4),z=d*sin(seed*2.4)
      def f64 height=4.62+1.36*cos(seed*4.12),width=0.51+0.12*sin(seed*3.86)
      def int base=p.len/3
      for row in range(profile.len) {
         def f64 h=float(profile[row][0])
         def a=profile[row==0 ? 0 : row-1],b=profile[row+1==profile.len ? row : row+1]
         def f64 slope=width*(float(a[1])-float(b[1]))/(height*(float(b[0])-float(a[0])))
         def f64 inv=1.0/sqrt(1.0+slope*slope)
         for j in range(11) {
            def f64 angle=6.28318530718*float(j)/11.0
            def f64 u=cos(angle),v=sin(angle)
            def f64 r=width*float(profile[row][1])*(1.0+0.085*sin(float(j)*4.0+float(row)*0.7+seed))
            p=p.append(x+r*u+0.11*h*h).append(h*height).append(z+r*v)
            n=n.append(u*inv).append(slope*inv).append(v*inv)
            if row>0 {
               def int l=base+(row-1)*11+j,t=base+(row-1)*11+(j+1)%11
               ix=ix.extend([l,l+11,t+11,l,t+11,t])
            }
         }
      }
      def int tip=base+(profile.len-1)*11
      for j in range(1,10) { ix=ix.extend([base,base+j,base+j+1,tip,tip+j+1,tip+j]) }
   }
   {"positions":p,"normals":n,"indices":ix}
}
