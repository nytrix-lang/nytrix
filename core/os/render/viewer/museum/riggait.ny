;; Native armature pose, Reach / Step cycle and support-sole grounding.
;; Joint local axes use the common glTF bind basis. This is equivalent to
;; conjugating the Blender bone-local rotations by their bind orientations.
module core.os.render.viewer.museum.riggait(rest_rotation,pose_rotation,world_pose,ground_height,sole_vertices,rotation_keys,hips_keys,qmul,qnorm)
use core
use core.math (sin,cos,sqrt,acos)
use core.os.render.viewer.museum.riggeometry as geo

fn _clamp(f64 v,f64 lo,f64 hi) f64 {
   if v<lo { return lo }
   if v>hi { return hi }
   v
}

fn qmul(list a,list b) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3])
   def f64 p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   [w*p+x*s+y*r-z*q,w*q-x*r+y*s+z*p,w*r+x*q-y*p+z*s,w*s-x*p-y*q-z*r]
}

fn qnorm(list q) list {
   def f64 x=float(q[0]),y=float(q[1]),z=float(q[2]),w=float(q[3])
   def f64 n=sqrt(x*x+y*y+z*z+w*w)
   [x/n,y/n,z/n,w/n]
}

fn _slerp(list a,list b,f64 t) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3])
   mut f64 p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   mut f64 dot=x*p+y*q+z*r+w*s
   if dot<0.0 {
      dot=-dot
      p=-p
      q=-q
      r=-r
      s=-s
   }
   if dot>0.9995 {
      return qnorm([x+(p-x)*t,y+(q-y)*t,z+(r-z)*t,w+(s-w)*t])
   }
   def f64 theta=acos(_clamp(dot,-1.0,1.0))
   def f64 inv=1.0/sin(theta)
   def f64 u=sin((1.0-t)*theta)*inv
   def f64 v=sin(t*theta)*inv
   [x*u+p*v,y*u+q*v,z*u+r*v,w*u+s*v]
}

fn _axis(int axis,f64 deg) list {
   def f64 half=deg*0.008726646259971648
   def f64 s=sin(half)
   [axis==0 ? s : 0.0,axis==1 ? s : 0.0,axis==2 ? s : 0.0,cos(half)]
}

fn rest_rotation(int j) list {
   if j==5 || j==9 { return _axis(2,j==5 ? -62.0 : 62.0) }
   if j==6 || j==10 { return _axis(1,j==6 ? -14.0 : 14.0) }
   if j==14 || j==18 { return _axis(2,j==14 ? 3.0 : -3.0) }
   if j==16 || j==20 { return _axis(2,j==16 ? -3.0 : 3.0) }
   [0.0,0.0,0.0,1.0]
}

;; The authored automatic Bezier handles flatten extrema and endpoints.
;; With uniformly spaced keys and a monotonic middle key, continuous
;; acceleration gives a slope 1.5 times the mean of the adjacent secants.
;; Evaluate quaternion components separately before normalization, as the
;; source animation did, rather than interpolating the angle directly.
fn _phase(f64 t,list keys) f64 {
   def f64 x=_clamp(t,0.0,float(keys.len-1))
   def int i=min(keys.len-2,int(x))
   def f64 u=x-float(i)
   def f64 a=keys[i]
   def f64 b=keys[i+1]
   ;; Monotonic cubic, flattening the peak/trough handles.
   mut f64 m0=0.0
   mut f64 m1=0.0
   if i>0 {
      def f64 before=a-float(keys[i-1])
      def f64 after=b-a
      if before*after>0.0 { m0=0.75*(before+after) }
   }
   if i+2<keys.len {
      def f64 before=b-a
      def f64 after=float(keys[i+2])-b
      if before*after>0.0 { m1=0.75*(before+after) }
   }
   def f64 u2=u*u
   def f64 u3=u2*u
   (2.0*u3-3.0*u2+1.0)*a+(u3-2.0*u2+u)*m0+(-2.0*u3+3.0*u2)*b+(u3-u2)*m1
}

fn _key_rotation(int axis,f64 degrees,f64 t,list phases) list {
   mut list sin_keys=[]
   mut list cos_keys=[]
   for phase in phases {
      def f64 half=degrees*float(phase)*0.008726646259971648
      sin_keys=sin_keys.append(sin(half))
      cos_keys=cos_keys.append(cos(half))
   }
   def f64 s=_phase(t,sin_keys)
   def f64 c=_phase(t,cos_keys)
   qnorm([axis==0 ? s : 0.0,axis==1 ? s : 0.0,axis==2 ? s : 0.0,c])
}

fn pose_rotation(int j,bool step,f64 t) list {
   def r=rest_rotation(j)
   if step {
      def f64 s=(j==5 || j==14 || j==15) ? 1.0 : -1.0
      def list stride=[0.0,1.0,0.0,-1.0,0.0]
      if j==5 || j==9 { return qmul(r,_key_rotation(0,-17.0*s,t*2.0,stride)) }
      if j==14 || j==18 { return qmul(r,_key_rotation(0,24.0*s,t*2.0,stride)) }
      if j==15 || j==19 {
         def list knee=j==15 ? [0.0,1.0,0.0,0.0,0.0] : [0.0,0.0,0.0,1.0,0.0]
         return qmul(r,_key_rotation(0,-26.0,t*2.0,knee))
      }
      return r
   }
   if j==5 || j==6 {
      def f64 a=sin(1.5707963267948966*_clamp(t,0.0,2.0))
      def f64 b=sin(1.5707963267948966*_clamp(t-2.0,0.0,2.0))
      def f64 first=a*a
      def f64 second=b*b
      if j==5 {
         return qmul(qmul(_axis(1,9.0*first-12.0*second),_axis(0,-75.0*first-45.0*second)),r)
      }
      return qmul(_axis(0,-22.0*first-51.0*second),r)
   }
   def list phases=[0.0,1.0,0.0,-0.65,0.0]
   if j==3 { return _key_rotation(1,8.0,t,phases) }
   if j==13 { return _key_rotation(1,16.0,t,phases) }
   r
}

fn _rotate(list q,list p) list {
   def v=[q[0],q[1],q[2]]
   def t=geo.vscale(geo.vcross(v,p),2.0)
   geo.vadd(p,geo.vadd(geo.vscale(t,q[3]),geo.vcross(v,t)))
}

fn _active(int j,bool step) bool {
   if step { return j==5 || j==9 || j==14 || j==15 || j==18 || j==19 }
   j==3 || j==5 || j==6 || j==13
}

fn rotation_keys(bool step,int j) list {
   def int frames=step ? 60 : 120
   if !_active(j,step) { return [rest_rotation(j),rest_rotation(j)] }
   mut list out=[]
   for i in range(frames+1) { out=out.append(qnorm(pose_rotation(j,step,float(i)/30.0))) }
   out
}

fn _sample(int j,bool step,f64 t) list {
   ;; Interpolate the actual 30 Hz quaternion keys, as a glTF LINEAR sampler.
   if !_active(j,step) { return rest_rotation(j) }
   def int max_key=step ? 60 : 120
   def f64 frame=_clamp(t*30.0,0.0,float(max_key))
   def int first=int(frame)
   def int next=min(first+1,max_key)
   _slerp(pose_rotation(j,step,float(first)/30.0),pose_rotation(j,step,float(next)/30.0),frame-float(first))
}

fn world_pose(list piv,list parents,bool animated,bool step,f64 t,f64 hip_y=0.0) list {
   mut list positions=[]
   mut list rotations=[]
   for j in range(piv.len) {
      def int parent=parents[j]
      def r=animated ? _sample(j,step,t) : rest_rotation(j)
      mut list local=parent<0 ? piv[j] : geo.vsub(piv[j],piv[parent])
      if j==1 { local=geo.vadd(local,[0.0,hip_y,0.0]) }
      if parent<0 {
         positions=positions.append(local)
         rotations=rotations.append(r)
      } else {
         positions=positions.append(geo.vadd(positions[parent],_rotate(rotations[parent],local)))
         rotations=rotations.append(qmul(rotations[parent],r))
      }
   }
   [positions,rotations]
}

fn sole_vertices(list parts) list {
   mut list soles=[]
   for part in parts {
      ;; Include every geometry section on these bones, including sockets.
      def int j=part["joint"]
      if j==16 || j==17 || j==20 || j==21 {
         soles=soles.append([j,part["positions"]])
      }
   }
   soles
}

fn ground_height(list sole,list piv,list world) f64 {
   mut f64 lowest=100.0
   def positions=world[0]
   def rotations=world[1]
   for part in sole {
      def int j=part[0]
      def q=rotations[j]
      def f64 y=positions[j][1]
      ;; Only Y of the rotated vertex is needed. Avoid allocating vectors
      ;; in the 120 Hz support-sole scan.
      def f64 rx=2.0*(float(q[0])*float(q[1])+float(q[2])*float(q[3]))
      def f64 ry=1.0-2.0*(float(q[0])*float(q[0])+float(q[2])*float(q[2]))
      def f64 rz=2.0*(float(q[1])*float(q[2])-float(q[0])*float(q[3]))
      def p=piv[j]
      for v in part[1] {
         def f64 h=y+rx*(float(v[0])-float(p[0]))+ry*(float(v[1])-float(p[1]))+rz*(float(v[2])-float(p[2]))
         if h<lowest { lowest=h }
      }
   }
   lowest
}

fn hips_keys(list parts,bool step) list {
   def piv=geo.joint_pivots()
   def parents=geo.joint_parents()
   ;; Reach animates the chest, arm and head only. Neither foot has an
   ;; animated ancestor, so its support height is constant for all 481 samples.
   if !step { return [piv[1],piv[1]] }
   def soles=sole_vertices(parts)
   def f64 rest=ground_height(soles,piv,world_pose(piv,parents,false,step,0.0))
   def int frames=240
   mut list keys=[]
   mut f64 amplitude=0.0
   for i in range(frames+1) {
      def world=world_pose(piv,parents,true,step,float(i)/120.0)
      def f64 correction=rest-ground_height(soles,piv,world)
      if abs(correction)>amplitude { amplitude=abs(correction) }
      keys=keys.append([0.0,float(piv[1][1])+correction,0.0])
   }
   if amplitude<0.00001 { return [piv[1],piv[1]] }
   keys
}
