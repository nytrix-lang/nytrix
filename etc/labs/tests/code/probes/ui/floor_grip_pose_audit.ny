;; CPU-only joint audit for the scripted Museum floor-hold pose matrix.
;;
;;   ny floor_grip_pose_audit.ny 04-fp-guns.jsonl 04-fp-guns.marks
;;
;; Reads the rig's own pose dumps with the torso and wrist geometry posecheck
;; uses, and reports event counts with the unsaturated wrist bend.
use core
use core.math (sqrt,acos,ceil)
use core.str as str
use core.os (args,exit,file_read)
use core.math.parse.data.json (json_decode)

fn _sub(list a,list b) list { [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])] }

fn _dot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn _norm(list v) list {
   def f64 n=sqrt(_dot(v,v))
   n>0.0000000001 ? [float(v[0])/n,float(v[1])/n,float(v[2])/n] : [0.0,0.0,0.0]
}

fn _cross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),
      float(a[2])*float(b[0])-float(a[0])*float(b[2]),
      float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn _torso(list hips,list up,list lat,list ahead,list p,f64 limb) f64 {
   ;; How deep a joint of radius `limb` sits in the body, in metres.
   def list rel=_sub(p,hips)
   def f64 height=_dot(rel,up)
   if height < -0.10 || height>0.62 { return 0.0 }
   mut f64 width=0.135
   mut f64 depth=0.082
   if height>0.15 && height<=0.34 { width=0.092 depth=0.072 }
   if height>0.34 {
      def f64 k=(height-0.34)/0.26
      width=0.118+0.047*(k>1.0 ? 1.0 : k) depth=0.100
   }
   def f64 x=_dot(rel,lat)/(width+limb),z=_dot(rel,ahead)/(depth+limb)
   def f64 r2=x*x+z*z
   r2<1.0 ? (1.0-sqrt(r2))*(depth+limb) : 0.0
}

fn _at(dict frame,dict where,str name) list {
   def list p=frame["j"][int(where[name])]
   [float(p[0])/1000.0,float(p[1])/1000.0,float(p[2])/1000.0]
}

fn _measure(dict frame,dict where) list {
   ;; [left forearm depth, left wrist degrees, right depth, right degrees]
   def list hips=_at(frame,where,"Hips")
   def list up=_norm(_sub(_at(frame,where,"Neck"),hips))
   def list across=_sub(_at(frame,where,"UpperArm.R"),_at(frame,where,"UpperArm.L"))
   def f64 lean=_dot(across,up)
   def list lat=_norm([float(across[0])-lean*float(up[0]),float(across[1])-lean*float(up[1]),float(across[2])-lean*float(up[2])])
   def list ahead=_cross(up,lat)
   mut list row=[]
   for side in ["L","R"] {
      def list elbow=_at(frame,where,"Forearm."+side),wrist=_at(frame,where,"Hand."+side),knuckle=_at(frame,where,"Middle1."+side)
      def list mid=[(float(elbow[0])+float(wrist[0]))*0.5,(float(elbow[1])+float(wrist[1]))*0.5,(float(elbow[2])+float(wrist[2]))*0.5]
      def f64 a=_torso(hips,up,lat,ahead,elbow,0.045),b=_torso(hips,up,lat,ahead,mid,0.042)
      def f64 c=_dot(_norm(_sub(wrist,elbow)),_norm(_sub(knuckle,wrist)))
      row=row.append(float(a>b ? a : b))
      row=row.append(float(acos(c>1.0 ? 1.0 : (c < -1.0 ? -1.0 : c))*57.29577951308232))
   }
   row
}

fn _fixed(f64 v) str {
   ;; One decimal.
   def int t=int(v*10.0+0.5)
   to_str(t/10)+"."+to_str(t%10)
}

fn _lines(str file) list {
   def got=file_read(file)
   if !is_ok(got) { print("cannot read "+file) exit(2) }
   str.split(unwrap(got),"\n")
}

fn _audit(str poses,str marks) int {
   mut dict where={}
   mut str order=""
   mut list frames=[]
   for line in _lines(poses) {
      if str.strip(line)=="" { continue }
      def row=json_decode(line)
      if !is_dict(row) { print("unreadable pose line") return 1 }
      def names=row.get("names",0)
      if is_list(names) {
         ;; Each newly loaded world writes its own rig header.
         def str now=str.join(names," ")
         if order!="" && now!=order { print("Joint order changed across scenes") return 1 }
         order=now
         for i in range(names.len) { where[to_str(names[i])]=i }
         continue
      }
      frames=frames.append(row)
   }
   mut list stamps=[]
   for line in _lines(marks) {
      def str t=str.strip(line)
      def int cut=str.find(t," ")
      if cut>0 { stamps=stamps.append([str.atoi(slice(t,0,cut)),str.strip(slice(t,cut+1,t.len))]) }
   }
   if frames.len>0 && stamps.len>0 && to_str(stamps[stamps.len-1][1])!="end" {
      stamps=stamps.append([int(frames[frames.len-1]["m"])+1,"end"])
   }
   for i in range(stamps.len-1) {
      def str name=to_str(stamps[i][1])
      if name=="end" { continue }
      def int from=int(stamps[i][0]),until=int(stamps[i+1][0])
      mut int n=0
      mut int torso=0
      mut int any_wrist=0
      mut int left=0
      mut int right=0
      mut f64 deep=0.0
      mut list bends=[]
      for f in frames {
         def int when=int(f["m"])
         if when<from || when>=until { continue }
         def list v=_measure(f,where)
         def f64 dr=float(v[2]),wl=float(v[1]),wr=float(v[3])
         n+=1
         if dr>0.01 { torso+=1 }
         if wl>50.0 { left+=1 }
         if wr>50.0 { right+=1 }
         if wl>50.0 || wr>50.0 { any_wrist+=1 }
         if dr>deep { deep=dr }
         bends=bends.append(wr)
      }
      if n==0 { print(name+": 0 frames") continue }
      def list s=sorted(bends)
      def f64 median=n%2==1 ? float(s[n/2]) : (float(s[n/2-1])+float(s[n/2]))*0.5
      mut int p90=ceil(float(n)*0.90)-1
      if p90>=n { p90=n-1 }
      print(name+": frames="+to_str(n)+" torsoR="+to_str(torso)+" wrist="+to_str(any_wrist)+" wristR="+to_str(right)
         +" wristL="+to_str(left)+" right_wrist_median="+_fixed(median)+" p90="+_fixed(float(s[p90]))
         +" max="+_fixed(float(s[n-1]))+" max_forearm_depth_mm="+_fixed(1000.0*deep))
   }
   0
}

mut list given=[]
for a in args() { if str.endswith(to_str(a),".jsonl") || str.endswith(to_str(a),".marks") { given=given.append(to_str(a)) } }

if given.len!=2 { print("usage: floor_grip_pose_audit.ny POSE.jsonl POSE.marks") exit(2) }
exit(_audit(given[0],given[1]))
