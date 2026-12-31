;; Native parametric mesh geometry. Right-handed, Y-up, outward CCW triangles.
;; All arrays are flat (XYZ positions/normals, scalar triangle indices).
;; Geometry is material-independent so a scene can share accessor storage.
module core.math.parse.3d.gltf.primitives(box,chamfer_box,sphere,spline,revolve,extrude,torus,arc,arc_beveled,geometry)
use core
use core.math (sin,cos,max,min,sqrt,abs)

fn box() dict {
   "Unit box centered at the origin, with independent flat-shaded faces."
   def list faces=[
      [[1.0,0.0,0.0],[0.0,0.0,-1.0],[0.0,1.0,0.0]],
      [[-1.0,0.0,0.0],[0.0,0.0,1.0],[0.0,1.0,0.0]],
      [[0.0,1.0,0.0],[1.0,0.0,0.0],[0.0,0.0,-1.0]],
      [[0.0,-1.0,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0]],
      [[0.0,0.0,1.0],[1.0,0.0,0.0],[0.0,1.0,0.0]],
      [[0.0,0.0,-1.0],[-1.0,0.0,0.0],[0.0,1.0,0.0]]
   ]
   def list corners=[[-1.0,-1.0],[1.0,-1.0],[1.0,1.0],[-1.0,1.0]]
   mut list positions=[]
   mut list normals=[]
   mut list indices=[]
   mut list uv=[]
   for face_i in range(faces.len) {
      def list face=faces[face_i]
      def list n=face[0]
      def list u=face[1]
      def list v=face[2]
      for corner_i in range(4) {
         def list c=corners[corner_i]
         uv=uv.append(0.5+float(c[0])*0.5).append(0.5-float(c[1])*0.5)
         for axis in range(3) {
            positions=positions.append(0.5*(float(n[axis])+float(c[0])*float(u[axis])+float(c[1])*float(v[axis])))
            normals=normals.append(float(n[axis]))
         }
      }
      def int a=face_i*4
      indices=indices.append(a).append(a+1).append(a+2).append(a).append(a+2).append(a+3)
   }
   {"positions":positions,"normals":normals,"indices":indices,"uv":uv,
      "min":[-0.5,-0.5,-0.5],"max":[0.5,0.5,0.5]}
}

fn sphere(int segments=32,int stacks=16) dict {
   "Unit-diameter smooth sphere, shared rings and nondegenerate pole triangles."
   def int cols=max(3,min(segments,96))
   def int rows=max(2,min(stacks,64))
   def f64 pi=3.141592653589793
   mut list positions=[0.0,0.5,0.0]
   mut list normals=[0.0,1.0,0.0]
   mut list indices=[]
   mut list low=[0.0,-0.5,0.0]
   mut list high=[0.0,0.5,0.0]
   for ring in range(1,rows) {
      def f64 theta=pi*float(ring)/float(rows)
      def f64 radius=sin(theta)
      def f64 y=cos(theta)
      for col in range(cols) {
         def f64 phi=2.0*pi*float(col)/float(cols)
         def list n=[radius*cos(phi),y,radius*sin(phi)]
         for axis in range(3) {
            def f64 component=float(n[axis])
            def f64 p=component*0.5
            normals=normals.append(component)
            positions=positions.append(p)
            low[axis]=min(float(low[axis]),p)
            high[axis]=max(float(high[axis]),p)
         }
      }
   }
   def int bottom=1+(rows-1)*cols
   positions=positions.append(0.0).append(-0.5).append(0.0)
   normals=normals.append(0.0).append(-1.0).append(0.0)
   for col in range(cols) {
      def int next=(col+1)%cols
      indices=indices.append(0).append(1+next).append(1+col)
      for ring in range(rows-2) {
         def int a=1+ring*cols+col
         def int b=1+ring*cols+next
         def int c=b+cols
         def int d=a+cols
         indices=indices.append(a).append(b).append(c).append(a).append(c).append(d)
      }
      def int last=1+(rows-2)*cols
      indices=indices.append(last+col).append(last+next).append(bottom)
   }
   {"positions":positions,"normals":normals,"indices":indices,"min":low,"max":high}
}

fn geometry(str kind) dict {
   "Dispatch a named primitive; unknown names are not silently substituted."
   if kind=="cylinder" { return revolve([[0.0,-0.5],[0.5,-0.5],[0.5,0.5],[0.0,0.5]]) }
   if kind=="torus" { return torus() }
   if kind=="bevel" {
      return extrude([[-0.45,-0.5],[0.45,-0.5],[0.5,-0.45],[0.5,0.45],
            [0.45,0.5],[-0.45,0.5],[-0.5,0.45],[-0.5,-0.45]],1.0,0.035)
   }
   if kind=="box" { return box() }
   if kind=="sphere" { return sphere() }
   {}
}

fn _finish(list p,list n,list uv,list ix) dict {
   def list lo=[p[0],p[1],p[2]]
   def list hi=[p[0],p[1],p[2]]
   for i in range(3,p.len) {
      def int axis=i%3
      lo[axis]=min(float(lo[axis]),float(p[i]))
      hi[axis]=max(float(hi[axis]),float(p[i]))
   }
   {"positions":p,"normals":n,"indices":ix,"uv":uv,"min":lo,"max":hi}
}

fn _cb_face(list p0,list n0,list uv0,list ix0,list pts,list out,list half,bool flat_base) list {
   ;; One flat face: its corners in any order around it, the outward
   ;; direction, and the box half extents for the face-relative UVs.
   ;; Seat the bottom ring on the floor before computing the face normal.
   ;; The four bevels and corner triangles now close a flat octagonal base.
   if flat_base {
      for q in pts { if float(q[1])<0.0 { q[1]= -float(half[1]) } }
   }
   def list a=pts[0],b=pts[1],c=pts[2]
   def f64 ux=float(b[0])-float(a[0]),uy=float(b[1])-float(a[1]),uz=float(b[2])-float(a[2])
   def f64 vx=float(c[0])-float(a[0]),vy=float(c[1])-float(a[1]),vz=float(c[2])-float(a[2])
   mut f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 len=sqrt(nx*nx+ny*ny+nz*nz)
   if len<=0.0 { return [p0,n0,uv0,ix0] }
   nx/=len ny/=len nz/=len
   mut list p=p0,n=n0,uv=uv0,ix=ix0
   def bool flip=nx*float(out[0])+ny*float(out[1])+nz*float(out[2])<0.0
   if flip { nx= -nx ny= -ny nz= -nz }
   ;; UVs as box() lays them, 0..1 across the face it belongs to.
   def f64 ax=abs(float(out[0])),ay=abs(float(out[1])),az=abs(float(out[2]))
   def int base=p.len/3
   for q in pts {
      def f64 x=float(q[0]),y=float(q[1]),z=float(q[2])
      p=p.append(x).append(y).append(z)
      n=n.append(nx).append(ny).append(nz)
      mut f64 u=0.0,v=0.0
      if ax>=ay && ax>=az { u=0.5+z/(2.0*float(half[2])) v=0.5-y/(2.0*float(half[1])) }
      elif ay>=az { u=0.5+x/(2.0*float(half[0])) v=0.5-z/(2.0*float(half[2])) }
      else { u=0.5+x/(2.0*float(half[0])) v=0.5-y/(2.0*float(half[1])) }
      uv=uv.append(u).append(v)
   }
   for j in range(1,pts.len-1) {
      if flip { ix=ix.append(base).append(base+j+1).append(base+j) }
      else { ix=ix.append(base).append(base+j).append(base+j+1) }
   }
   [p,n,uv,ix]
}

fn chamfer_box(f64 w,f64 h,f64 d,f64 c,bool flat_base=false) dict {
   "Box of w x h x d metres centred at the origin, every edge chamfered by c, flat shaded: 6 faces, 12 bevels, 8 corners."
   def list half=[w*0.5,h*0.5,d*0.5]
   def f64 cc=min(c,0.45*min(w,min(h,d)))
   mut list p=[],n=[],uv=[],ix=[]
   ;; A point from a sign per axis and which axes sit at the full extent.
   for axis in range(3) {
      for s in [-1.0,1.0] {
         mut list pts=[]
         for corner in [[-1.0,-1.0],[1.0,-1.0],[1.0,1.0],[-1.0,1.0]] {
            mut list q=[0.0,0.0,0.0]
            q[axis]=s*float(half[axis])
            def int i=(axis+1)%3,j=(axis+2)%3
            q[i]=float(corner[0])*(float(half[i])-cc)
            q[j]=float(corner[1])*(float(half[j])-cc)
            pts=pts.append(q)
         }
         mut list out=[0.0,0.0,0.0]
         out[axis]=s
         def r=_cb_face(p,n,uv,ix,pts,out,half,flat_base)
         p=r[0] n=r[1] uv=r[2] ix=r[3]
      }
   }
   for m in range(3) {
      def int i=(m+1)%3,j=(m+2)%3
      for si in [-1.0,1.0] {
         for sj in [-1.0,1.0] {
            mut list pts=[]
            for t in [-1.0,1.0] {
               mut list q=[0.0,0.0,0.0]
               q[m]=t*(float(half[m])-cc) q[i]=si*float(half[i]) q[j]=sj*(float(half[j])-cc)
               pts=pts.append(q)
            }
            for t in [1.0,-1.0] {
               mut list q=[0.0,0.0,0.0]
               q[m]=t*(float(half[m])-cc) q[i]=si*(float(half[i])-cc) q[j]=sj*float(half[j])
               pts=pts.append(q)
            }
            mut list out=[0.0,0.0,0.0]
            out[i]=si out[j]=sj
            def r=_cb_face(p,n,uv,ix,pts,out,half,flat_base)
            p=r[0] n=r[1] uv=r[2] ix=r[3]
         }
      }
   }
   for sx in [-1.0,1.0] {
      for sy in [-1.0,1.0] {
         for sz in [-1.0,1.0] {
            def f64 x=sx*float(half[0]),y=sy*float(half[1]),z=sz*float(half[2])
            def f64 xi=sx*(float(half[0])-cc),yi=sy*(float(half[1])-cc),zi=sz*(float(half[2])-cc)
            def r=_cb_face(p,n,uv,ix,[[x,yi,zi],[xi,y,zi],[xi,yi,z]],[sx,sy,sz],half,flat_base)
            p=r[0] n=r[1] uv=r[2] ix=r[3]
         }
      }
   }
   _finish(p,n,uv,ix)
}

fn spline(list points,int steps=4) list {
   "Smooth curve through every [radius,height] point, for lathe profiles."
   if points.len<3 || steps<2 { return points }
   mut list out=[]
   for i in range(points.len-1) {
      def list a=points[max(0,i-1)],b=points[i],c=points[i+1],d=points[min(points.len-1,i+2)]
      ;; Centripetal spacing: no loops or overshoot between uneven points.
      def f64 u=_knot(a,b),v=_knot(b,c),w=_knot(c,d)
      for k in range(steps) {
         def f64 t=float(k)/float(steps),t2=t*t,t3=t2*t
         mut list p=[]
         for j in range(2) {
            def f64 p0=float(a[j]),p1=float(b[j]),p2=float(c[j]),p3=float(d[j])
            def f64 m1=u>0.000001 ? v*((p1-p0)/u-(p2-p0)/(u+v)+(p2-p1)/v) : p2-p1
            def f64 m2=w>0.000001 ? v*((p2-p1)/v-(p3-p1)/(v+w)+(p3-p2)/w) : p2-p1
            def f64 q=(2.0*t3-3.0*t2+1.0)*p1+(t3-2.0*t2+t)*m1+(3.0*t2-2.0*t3)*p2+(t3-t2)*m2
            p=p.append(j==0 && q<0.0 ? 0.0 : q)
         }
         out=out.append(p)
      }
   }
   out.append(points[points.len-1])
}

fn _knot(list a,list b) f64 {
   def f64 x=float(b[0])-float(a[0]),y=float(b[1])-float(a[1])
   sqrt(sqrt(x*x+y*y))
}

fn revolve(list profile,int segments=32,bool smooth=false) dict {
   "Turn an ordered [radius,height] profile about +Y. Trace the outside upwards.
   Start/end at radius zero for caps. Repeat the first point to close a loop.
   Profile corners stay sharp by default. Duplicate UV seams only along smooth rings."
   if profile.len<2 { return {} }
   def int cols=max(3,min(segments,512))
   mut list p=[],n=[],ix=[],uv=[],slopes=[]
   mut f64 distance=0.0
   for i in range(1,profile.len) {
      def list a=profile[i-1]
      def list b=profile[i]
      if a.len!=2 || b.len!=2 || float(a[0])<0.0 || float(b[0])<0.0 || float(a[0])+float(b[0])<=0.0 { return {} }
      def f64 dr=float(b[0])-float(a[0])
      def f64 dy=float(b[1])-float(a[1])
      def f64 length=sqrt(dr*dr+dy*dy)
      if !(length>0.0000001) { return {} }
      distance+=length
      slopes=slopes.append([dy/length,-dr/length,distance])
   }
   def bool closed=profile[0]==profile[profile.len-1]
   for band in range(slopes.len) {
      def int start=p.len/3
      for side in range(2) {
         def list point=profile[band+side]
         def list slope=slopes[band]
         mut f64 nx=float(slope[0]),ny=float(slope[1])
         def int adjacent=side==0 ? band-1 : band+1
         if smooth && (closed || (adjacent>=0 && adjacent<slopes.len)) {
            def list neighbor=slopes[(adjacent+slopes.len)%slopes.len]
            nx+=float(neighbor[0])
            ny+=float(neighbor[1])
            def f64 length=sqrt(nx*nx+ny*ny)
            if !(length>0.0000001) { return {} }
            nx/=length
            ny/=length
         }
         def f64 v=band+side==0 ? 1.0 : 1.0-float(slopes[band+side-1][2])/distance
         def f64 r=float(point[0])
         for col in range(cols+1) {
            def f64 u=float(col)/float(cols)
            def f64 angle=col==cols ? 0.0 : 6.283185307179586*u
            def f64 c=cos(angle),s=sin(angle)
            p=p.append(r*c).append(float(point[1])).append(r*s)
            n=n.append(nx*c).append(ny).append(nx*s)
            uv=uv.append(u).append(v)
         }
      }
      for col in range(cols) {
         def int a=start+col
         def int b=a+cols+1
         if float(profile[band][0])>0.0 { ix=ix.append(a).append(b).append(a+1) }
         if float(profile[band+1][0])>0.0 { ix=ix.append(a+1).append(b).append(b+1) }
      }
   }
   _finish(p,n,uv,ix)
}

fn torus(f64 major=0.40,f64 tube=0.10,int segments=48,int sides=12) dict {
   "Smooth ring in the XZ plane, major radius measured to tube center."
   if !(major>tube && tube>0.0) { return {} }
   def int count=max(3,min(sides,96))
   mut list profile=[]
   for i in range(count) {
      def f64 t=6.283185307179586*float(i)/float(count)
      profile=profile.append([major+tube*cos(t),tube*sin(t)])
   }
   revolve(profile.append(profile[0]),segments,true)
}

fn extrude(list polygon,f64 height=1.0,f64 bevel=0.0) dict {
   "Closed convex XZ footprint extruded around Y=0 with independent hard edges.
   Supply counterclockwise [x,z] points, without repeating the first. Bevel
   insets the cap towards the centroid by a fraction of the footprint width."
   if polygon.len<3 || !(height>0.0 && bevel>=0.0 && bevel<0.5) { return {} }
   mut f64 cx=0.0,cz=0.0
   for pt in polygon {
      if !is_list(pt) || pt.len!=2 { return {} }
      cx+=float(pt[0])
      cz+=float(pt[1])
   }
   cx/=float(polygon.len)
   cz/=float(polygon.len)
   mut list p=[],n=[],ix=[],uv=[]
   def f64 cap=1.0-2.0*bevel
   def f64 h=height*0.5
   for side in range(2) {
      def int base=p.len/3
      def f64 direction=side==0 ? -1.0 : 1.0
      for pt in polygon {
         def f64 x=cx+cap*(float(pt[0])-cx)
         def f64 z=cz+cap*(float(pt[1])-cz)
         p=p.append(x).append(direction*h).append(z)
         n=n.append(0.0).append(direction).append(0.0)
         uv=uv.append(x+0.5).append(z+0.5)
      }
      for j in range(1,polygon.len-1) {
         ix=ix.append(base).append(base+j+side).append(base+j+1-side)
      }
   }
   mut list radii=[cap]
   mut list levels=[0.0-h]
   if bevel>0.0 {
      radii=radii.append(1.0).append(1.0)
      levels=levels.append(0.0-h*cap).append(h*cap)
   }
   radii=radii.append(cap)
   levels=levels.append(h)
   for i in range(polygon.len) {
      def list a=polygon[i],b=polygon[(i+1)%polygon.len]
      def f64 dx=float(b[0])-float(a[0]),dz=float(b[1])-float(a[1])
      for j in range(polygon.len) {
         if j==i || j==(i+1)%polygon.len { continue }
         def list q=polygon[j]
         if !(dx*(float(q[1])-float(a[1]))>dz*(float(q[0])-float(a[0]))) { return {} }
      }
      for k in range(1,levels.len) {
         def f64 dr=float(radii[k])-float(radii[k-1]),dy=float(levels[k])-float(levels[k-1])
         def f64 nx=dy*dz,nz=-dy*dx
         def f64 ny=dr*(dx*(float(a[1])-cz)-dz*(float(a[0])-cx))
         def f64 length=sqrt(nx*nx+ny*ny+nz*nz)
         if !(length>0.0000001) { return {} }
         def int first=p.len/3
         for corner in range(4) {
            def int row=(corner==1 || corner==2) ? k : k-1
            def list pt=corner<2 ? a : b
            def f64 factor=float(radii[row])
            p=p.append(cx+factor*(float(pt[0])-cx)).append(float(levels[row])).append(cz+factor*(float(pt[1])-cz))
            n=n.append(nx/length).append(ny/length).append(nz/length)
            uv=uv.append(corner<2 ? 0.0 : 1.0).append(0.5-float(levels[row])/height)
         }
         ix=ix.append(first).append(first+1).append(first+2).append(first).append(first+2).append(first+3)
      }
   }
   _finish(p,n,uv,ix)
}

fn arc_beveled(f64 radius,f64 width,f64 depth,f64 start,f64 end,f64 bevel,int steps=90) dict {
   "Sweep a rectangular section with 45-degree chamfered edges (`bevel`
   wide) along a circular arc in XY, flat shaded per face, octagon caps."
   def f64 c=min(bevel,min(width,depth)*0.45)
   if c<=0.0 { return arc(radius,width,depth,start,end,steps) }
   if !(radius>width && width>0.0 && depth>0.0 && end>start && end-start<6.28318530718) { return {} }
   def int count=max(3,min(steps,512))
   def f64 ro=radius,ri=radius-width,hd=depth*0.5
   ;; Section, counterclockwise seen from the arc start: [radial, axial].
   def list sec=[[ro,-hd+c],[ro,hd-c],[ro-c,hd],[ri+c,hd],[ri,hd-c],[ri,-hd+c],[ri+c,-hd],[ro-c,-hd]]
   mut list p=[],n=[],uv=[],ix=[]
   for face in range(8) {
      def e0=sec[face],e1=sec[(face+1)%8]
      def f64 dr=float(e1[0])-float(e0[0]),dh=float(e1[1])-float(e0[1])
      def f64 l=sqrt(dr*dr+dh*dh)
      ;; Outward normal of the section edge (the section runs counterclockwise).
      def f64 nr=dh/l,nh= -dr/l
      for i in range(count+1) {
         def f64 t=float(i)/float(count)
         def f64 a=start+(end-start)*t
         def int k=p.len/3
         for j in range(2) {
            ;; Indexed, not a ternary of two lists (the native route typed it f64).
            def e=sec[(face+j)%8]
            def f64 r=float(e[0])
            p=p.append(r*cos(a)).append(r*sin(a)).append(float(e[1]))
            n=n.append(nr*cos(a)).append(nr*sin(a)).append(nh)
            uv=uv.append(t).append(float(j))
         }
         if i<count { ix=ix.extend([k,k+2,k+3,k,k+3,k+1]) }
      }
   }
   for side in [-1,1] {
      def f64 a=side<0 ? start : end
      def int k=p.len/3
      for i in range(8) {
         def e=sec[i]
         def f64 r=float(e[0])
         p=p.append(r*cos(a)).append(r*sin(a)).append(float(e[1]))
         n=n.append(-float(side)*sin(a)).append(float(side)*cos(a)).append(0.0)
         uv=uv.append((r-ri)/width).append((float(e[1])+hd)/depth)
      }
      for i in range(1,7) {
         if side<0 { ix=ix.extend([k,k+i,k+i+1]) } else { ix=ix.extend([k,k+i+1,k+i]) }
      }
   }
   _finish(p,n,uv,ix)
}

fn arc(f64 radius,f64 width,f64 depth,f64 start,f64 end,int steps=90) dict {
   "Sweep a rectangular section along a circular arc in XY. Angles in
   radians increase counterclockwise. Split the two caps and four edges."
   if !(radius>width && width>0.0 && depth>0.0 && end>start && end-start<6.28318530718) { return {} }
   def int count=max(3,min(steps,512))
   def list radii=[radius,radius,radius-width,radius-width]
   def list heights=[-depth*0.5,depth*0.5,depth*0.5,-depth*0.5]
   mut list p=[],n=[],uv=[],ix=[]
   for face in range(4) {
      def f64 radial=face==0 ? 1.0 : face==2 ? -1.0 : 0.0
      def f64 axial=face==1 ? 1.0 : face==3 ? -1.0 : 0.0
      for i in range(count+1) {
         def f64 t=float(i)/float(count)
         def f64 a=start+(end-start)*t
         def int k=p.len/3
         for j in range(2) {
            def int b=(face+j)%4
            def f64 r=float(radii[b])
            p=p.append(r*cos(a)).append(r*sin(a)).append(float(heights[b]))
            n=n.append(radial*cos(a)).append(radial*sin(a)).append(axial)
            uv=uv.append(t).append(float(j))
         }
         if i<count { ix=ix.extend([k,k+2,k+3,k,k+3,k+1]) }
      }
   }
   for side in [-1,1] {
      def f64 a=side<0 ? start : end
      def int k=p.len/3
      for i in range(4) {
         def int j=side<0 ? i : 3-i
         def f64 r=float(radii[j])
         p=p.append(r*cos(a)).append(r*sin(a)).append(float(heights[j]))
         n=n.append(-float(side)*sin(a)).append(float(side)*cos(a)).append(0.0)
         uv=uv.append(j<2 ? 1.0 : 0.0).append(j==1 || j==2 ? 1.0 : 0.0)
      }
      ix=ix.extend([k,k+1,k+2,k,k+2,k+3])
   }
   _finish(p,n,uv,ix)
}
