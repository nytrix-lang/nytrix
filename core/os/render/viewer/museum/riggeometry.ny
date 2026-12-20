;; Parametric Prism shells, ported from chamber.py, servo.py and mannequin.py.
;; Coordinates are metres in the T-pose bind space, Y up, facing +Z.
module core.os.render.viewer.museum.riggeometry(joint_names,joint_parents,joint_pivots,parts,materials,vadd,vsub,vscale,vcross,vdot,vunit)
use core
use core.math (sin,cos,sqrt,pow)

fn vadd(list a,list b) list { [float(a[0])+float(b[0]),float(a[1])+float(b[1]),float(a[2])+float(b[2])] }

fn vsub(list a,list b) list { [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])] }

fn vscale(list a,f64 s) list { [float(a[0])*s,float(a[1])*s,float(a[2])*s] }

fn vcross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn vdot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn vunit(list a) list {
   def f64 n=sqrt(vdot(a,a))
   assert(n>0.000000001,"nondegenerate shell vector: "+to_str(a))
   vscale(a,1.0/n)
}

fn joint_names() list {
   ["Root","Hips","Spine","Chest","Clavicle.L","UpperArm.L","Forearm.L","Hand.L",
      "Clavicle.R","UpperArm.R","Forearm.R","Hand.R","Neck","Head",
      "Thigh.L","Shin.L","Foot.L","Toe.L","Thigh.R","Shin.R","Foot.R","Toe.R"]
}

fn joint_parents() list { [-1,0,1,2,3,4,5,6,3,8,9,10,3,12,1,14,15,16,1,18,19,20] }

fn joint_pivots() list {
   [[0.0,0.0,0.0],[0.0,0.87,0.0],[0.0,1.02,0.0],[0.0,1.23,0.0],
      [0.012,1.45,0.0],[0.196,1.46,0.0],[0.477,1.46,0.0],[0.715,1.46,0.0],
      [-0.012,1.45,0.0],[-0.196,1.46,0.0],[-0.477,1.46,0.0],[-0.715,1.46,0.0],
      [0.0,1.48,0.0],[0.0,1.56,0.0],
      [0.105,0.91,0.0],[0.118,0.507,0.012],[0.117,0.104,-0.012],[0.117,0.056,0.136],
      [-0.105,0.91,0.0],[-0.118,0.507,0.012],[-0.117,0.104,-0.012],[-0.117,0.056,0.136]]
}

fn _material(str name,list color,f64 rough,f64 metal=0.0) dict {
   {"name":name,"pbrMetallicRoughness":{"baseColorFactor":color,"metallicFactor":metal,"roughnessFactor":rough}}
}

fn _linear(f64 x) f64 { pow((x/255.0+0.055)/1.055,2.4) }

fn _rgb(int r,int g,int b) list { [_linear(float(r)),_linear(float(g)),_linear(float(b)),1.0] }

fn materials(bool motion) list {
   if motion {
      return [_material("Chalk",[0.84,0.82,0.76,1.0],0.50),
         _material("Graphite",[0.18,0.207,0.21,1.0],0.68),
         _material("Smoked glass",[0.032,0.057,0.062,1.0],0.18,0.36)]
   }
   def signal=_material("Signal / 3.2",_rgb(106,228,220),0.42)
   signal["emissiveFactor"]=[0.045,0.65,0.55]
   signal["extensions"]={"KHR_materials_emissive_strength":{"emissiveStrength":3.2}}
   [_material("Porcelain",_rgb(231,236,232),0.34),_material("Carbon elastomer",_rgb(54,65,66),0.58),
      _material("Celadon enamel",_rgb(94,128,127),0.26,0.24),_material("Anodized copper",_rgb(183,153,113),0.25,0.84),
      _material("Smoked visor",_rgb(16,51,65),0.12,0.62),signal]
}

fn _spec(int joint,str tag,list start,list end,list profile,int material,int segments=24) dict {
   {"joint":joint,"tag":tag,"start":start,"end":end,"profile":profile,"material":material,"segments":segments}
}

fn _vertical(int j,str tag,list p,int m) dict {
   _spec(j,tag,[0.0,0.0,0.0],[0.0,1.0,0.0],p,m)
}

fn _oval(int j,str tag,list c,list dims,int m) dict {
   mut list p=[]
   for i in range(13) {
      def f64 t=-1.48+2.96*float(i)/12.0
      p=p.append([(1.0+sin(t))*0.5,float(dims[0])*cos(t),float(dims[2])*cos(t)])
   }
   _spec(j,tag,vsub(c,[0.0,dims[1],0.0]),vadd(c,[0.0,dims[1],0.0]),p,m)
}

fn _limb(list piv,int j,int end,str tag,list profile,int m) dict {
   _spec(j,tag,piv[j],piv[end],profile,m)
}

fn _hub(int j,str tag,list a,list dir,f64 r,f64 length,int m,int sides=16,f64 depth=1.0) dict {
   _spec(j,tag,a,vadd(a,vscale(dir,length)),[[0.0,r*0.86,r*0.86*depth],[0.16,r,r*depth],
         [0.81,r,r*depth],[1.0,r*0.87,r*0.87*depth]],m,sides)
}

fn _collar(int j,str tag,f64 y,f64 r,f64 h,f64 d,int m) dict {
   _hub(j,tag,[0.0,y,0.0],[0.0,1.0,0.0],r,h,m,28,d/r)
}

fn _band(list piv,int j,int end,str tag,f64 a,f64 b,f64 r,int m,f64 depth=1.0) dict {
   _spec(j,tag,piv[j],piv[end],[[a,r*0.94,r*0.94*depth],[a+0.007,r,r*depth],
         [b-0.007,r,r*depth],[b,r*0.94,r*0.94*depth]],m,20)
}

fn _base_specs() list {
   def piv=joint_pivots()
   def names=joint_names()
   mut list out=[
      _vertical(1,"Pelvis",[[0.82,0.094,0.072],[0.855,0.148,0.096],[0.92,0.171,0.108],[0.973,0.152,0.096],[1.004,0.142,0.091]],1),
      _vertical(2,"Lumbar",[[0.99,0.14,0.092],[1.01,0.145,0.093],[1.08,0.126,0.088],[1.19,0.15,0.098],[1.25,0.161,0.101]],2),
      _vertical(2,"Belt",[[0.991,0.15,0.099],[1.011,0.15,0.098]],3),
      _vertical(3,"Rib cage",[[1.14,0.134,0.093],[1.18,0.158,0.103],[1.295,0.184,0.119],[1.33,0.177,0.123],
            [1.363,0.15,0.119],[1.396,0.13,0.115],[1.424,0.115,0.109],[1.46,0.112,0.101],[1.5,0.094,0.073]],0),
      _vertical(12,"Neck",[[1.46,0.057,0.058],[1.585,0.056,0.055]],1),
      _vertical(13,"Helmet",[[1.56,0.055,0.062],[1.594,0.083,0.086],[1.673,0.102,0.102],[1.724,0.101,0.1],
            [1.745,0.096,0.096],[1.766,0.086,0.088],[1.781,0.073,0.076],[1.791,0.056,0.059],[1.798,0.034,0.037],[1.8,0.016,0.018]],0),
      _oval(13,"Visor",[0.0,1.678,0.073],[0.094,0.047,0.046],4)]
   for i in range(2) {
      def int a=4+i*4
      def int l=14+i*4
      def f64 s=i==0 ? 1.0 : -1.0
      def str suffix=i==0 ? ".L" : ".R"
      for item in [[a+1,0.073],[a+2,0.049],[a+3,0.037],[l,0.078],[l+1,0.059],[l+2,0.045]] {
         def int j=int(item[0])
         def f64 r=float(item[1])
         out=out.append(_oval(j,names[j]+" socket",piv[j],[r,r,r],1))
      }
      out=out.append(_limb(piv,a,a+1,names[a],[[0.45,0.048,0.045],[0.91,0.061,0.059]],0))
      out=out.append(_limb(piv,a+1,a+2,names[a+1],[[0.04,0.062,0.066],[0.13,0.079,0.079],[0.31,0.073,0.071],[0.69,0.055,0.057],[0.89,0.049,0.048]],0))
      out=out.append(_limb(piv,a+2,a+3,names[a+2],[[0.11,0.046,0.046],[0.29,0.057,0.059],[0.55,0.051,0.05],[0.86,0.033,0.039]],2))
      out=out.append(_limb(piv,a+2,a+3,names[a+2],[[0.79,0.038,0.043],[0.87,0.037,0.042]],3))
      out=out.append(_limb(piv,l,l+1,names[l],[[0.064,0.078,0.078],[0.23,0.095,0.098],[0.5,0.086,0.092],[0.87,0.062,0.068],[0.92,0.057,0.06]],0))
      out=out.append(_limb(piv,l+1,l+2,names[l+1],[[0.085,0.057,0.059],[0.32,0.071,0.077],[0.48,0.066,0.073],[0.78,0.045,0.052],[0.92,0.04,0.043]],0))
      out=out.append(_limb(piv,l+1,l+2,names[l+1],[[0.765,0.049,0.055],[0.84,0.047,0.052]],2))
      def f64 x=s*0.117
      out=out.append(_spec(l+2,"Boot"+suffix,[x,0.055,-0.086],[x,0.055,0.17],
            [[0.0,0.04,0.041],[0.18,0.06,0.055],[0.49,0.065,0.054],[1.0,0.067,0.042]],1))
      out=out.append(_spec(l+3,"Toe"+suffix,[x,0.046,0.115],[x,0.046,0.251],
            [[0.0,0.061,0.041],[0.57,0.068,0.046],[0.9,0.06,0.039],[1.0,0.044,0.026]],2))
   }
   out
}

fn _finish_specs() list {
   def piv=joint_pivots()
   def names=joint_names()
   def front=[0.0,0.0,1.0]
   def rear=[0.0,0.0,-1.0]
   mut list out=[
      _collar(3,"Pressure seal",1.494,0.09,0.024,0.076,1),
      _collar(12,"Neck / ceramic race",1.51,0.072,0.022,0.069,0),
      _collar(12,"Neck / slip ring",1.533,0.063,0.012,0.062,3),
      _collar(2,"Flexible rib / lower",1.02,0.142,0.017,0.094,1),
      _collar(2,"Flexible rib / upper",1.065,0.134,0.015,0.092,1),
      _collar(3,"Breastplate hem",1.146,0.146,0.018,0.099,1),
      _collar(1,"Pelvic harness",0.929,0.171,0.035,0.109,1),
      _hub(1,"Harness lock",[0.0,0.946,0.096],front,0.027,0.023,3,8),
      _hub(1,"Buckle inset",[0.0,0.946,0.115],front,0.017,0.006,1,8)]
   for item in [[0.109,0.052,0.017,1],[0.122,0.046,0.008,3],[0.129,0.039,0.005,4],
      [0.133,0.025,0.004,2],[0.136,0.013,0.004,5]] {
      out=out.append(_hub(3,"Telemetry / bezel",[0.0,1.346,item[0]],front,item[1],item[2],int(item[3]),32))
   }
   for i in range(6) {
      def f64 angle=float(i)*3.141592653589793/3.0
      out=out.append(_hub(3,"Datum "+to_str(i+1),[0.032*cos(angle),1.346+0.032*sin(angle),0.133],front,0.0025,0.0025,5,8))
   }
   for i in range(5) {
      out=out.append(_hub(3,"Spinal link "+to_str(i+1),[0.0,1.226+float(i)*0.034,-0.101],rear,0.014,0.028,1,8))
   }
   for i in range(2) {
      def int a=4+i*4
      def int l=14+i*4
      def int h=a+3
      def f64 s=i==0 ? 1.0 : -1.0
      def str side=i==0 ? ".L" : ".R"
      def outward=[s,0.0,0.0]
      for item in [[13,[0.089*s,1.659,-0.006],0.042],[l+1,vadd(piv[l+1],[0.047*s,0.0,0.0]),0.043],
         [l+2,vadd(piv[l+2],[0.036*s,0.0,0.0]),0.03],[l,vadd(piv[l],[0.066*s,0.0,0.0]),0.046]] {
         def int j=int(item[0])
         def c=item[1]
         def f64 r=item[2]
         def rings=[[0.0,r,0.017,1],[0.016,r*0.77,0.006,3],[0.021,r*0.54,0.004,4],[0.024,r*0.18,0.002,5]]
         for k in range(4) {
            def b=rings[k]
            out=out.append(_hub(j,names[j]+" / bearing "+to_str(k)+side,vadd(c,vscale(outward,b[0])),outward,b[1],b[2],int(b[3]),20))
         }
      }
      for k in range(3) {
         out=out.append(_hub(13,"Air intake "+to_str(k)+side,[s*(0.020+0.009*float(k)),1.617,0.069],front,0.0028,0.018,1,8,2.1))
      }
      out=out.append(_hub(13,"Optical sensor"+side,[s*0.039,1.679,0.109],front,0.010,0.012,2))
      out=out.append(_hub(13,"Optical lens"+side,[s*0.039,1.679,0.120],front,0.005,0.003,5))
      out=out.append(_hub(3,"Dorsal radiator"+side,[s*0.089,1.347,-0.082],rear,0.055,0.046,2,24))
      out=out.append(_hub(3,"Radiator cap"+side,[s*0.089,1.347,-0.124],rear,0.042,0.009,1,20))
      for k in range(4) {
         out=out.append(_hub(3,"Vent "+to_str(k)+side,[s*0.089,1.322+0.016*float(k),-0.132],rear,0.029,0.005,0,12,0.10))
      }
      out=out.append(_band(piv,a+1,a+2,"Shoulder"+side,0.04,0.205,0.084,2,1.045))
      out=out.append(_band(piv,a+1,a+2,"Shoulder trim"+side,0.20,0.236,0.079,3))
      out=out.append(_band(piv,a+1,a+2,"Flex seal"+side,0.699,0.79,0.057,1))
      out=out.append(_band(piv,a+2,a+3,"Gauntlet"+side,0.31,0.45,0.059,0,1.03))
      out=out.append(_band(piv,a+2,a+3,"Wrist seal"+side,0.682,0.737,0.046,1,1.06))
      out=out.append(_band(piv,l,l+1,"Thigh band"+side,0.694,0.752,0.078,2,1.04))
      out=out.append(_band(piv,l,l+1,"Thigh trim"+side,0.753,0.775,0.074,3,1.04))
      out=out.append(_band(piv,l+1,l+2,"Knee race"+side,0.08,0.22,0.07,1,1.07))
      out=out.append(_band(piv,l+1,l+2,"Ankle seal"+side,0.83,0.899,0.048,1,1.10))
      for item in [[a+1,0.037],[a+2,0.029],[l+1,0.043]] {
         def int j=int(item[0])
         def f64 r=item[1]
         def pos=vadd(piv[j],[0.0,0.0,r*1.14])
         out=out.append(_hub(j,"Hinge face "+names[j],pos,front,r,r*0.87,2))
         out=out.append(_hub(j,"Hinge pin "+names[j],vadd(pos,[0.0,0.0,r*0.77]),front,r*0.48,r*0.18,3,12))
      }
      def origin=piv[h]
      out=out.append(_spec(h,"Palm"+side,origin,vadd(origin,[0.098*s,0.0,0.0]),
            [[0.04,0.028,0.034],[0.41,0.026,0.046],[0.85,0.021,0.044],[1.0,0.016,0.038]],0,20))
      def lengths=[0.075,0.083,0.076,0.061]
      for digit in range(4) {
         def f64 length=lengths[digit]
         def f64 z=0.030-0.020*float(digit)
         def base=vadd(origin,[0.083*s,-0.002,z])
         def knuckle=vadd(base,[s*length*0.53,-0.006-0.002*float(digit),z*0.07])
         def end=vadd(knuckle,[s*length*0.43,-0.014-0.003*float(digit),z*0.10])
         out=out.append(_spec(h,"Finger "+to_str(digit+1)+" / base"+side,base,knuckle,
               [[0.0,0.010,0.009],[0.5,0.010,0.009],[1.08,0.009,0.008]],1,10))
         out=out.append(_spec(h,"Finger "+to_str(digit+1)+" / tip"+side,knuckle,end,
               [[0.0,0.008,0.007],[0.24,0.009,0.008],[0.84,0.008,0.007],[1.0,0.005,0.004]],0,10))
      }
      def thumb=vadd(origin,[s*0.032,-0.006,0.032])
      def mid=vadd(origin,[s*0.061,-0.028,0.051])
      def tip=vadd(origin,[s*0.094,-0.039,0.056])
      out=out.append(_spec(h,"Thumb base"+side,thumb,mid,[[0.0,0.018,0.016],[0.6,0.015,0.014],[1.12,0.012,0.011]],1,12))
      out=out.append(_spec(h,"Thumb tip"+side,mid,tip,[[0.0,0.012,0.011],[0.72,0.012,0.011],[1.0,0.008,0.007]],0,12))
   }
   out
}

fn _motion_color(str name,list profile) int {
   if name.contains(" / ") { return -1 }
   if name.endswith(" socket") || name=="Pelvis" || name=="Neck" || name=="Lumbar" { return 1 }
   if name=="Belt" || name=="Visor" { return 2 }
   if name=="Helmet" || name=="Rib cage" { return 0 }
   for stem in ["Palm.","UpperArm.","Thigh.","Forearm.","Clavicle.","Boot.","Shin.","Toe."] {
      if name.startswith(stem) {
         if (stem=="Shin." || stem=="Forearm.") && profile.len==2 { return -1 }
         return 0
      }
   }
   -1
}

fn _mesh(dict spec,bool motion,int material) dict {
   def str tag=spec["tag"]
   def a=spec["start"]
   def b=spec["end"]
   def profile=spec["profile"]
   def delta=vsub(b,a)
   def axis=vunit(delta)
   def lateral=vunit(vcross(axis,abs(float(axis[2]))<0.9 ? [0.0,0.0,1.0] : [0.0,-1.0,0.0]))
   def depth=vcross(lateral,axis)
   def int sides=int(spec["segments"])/(motion ? 2 : 1)
   def int step=motion && tag.endswith(" socket") ? 2 : 1
   mut list rings=[]
   for i in range(profile.len) {
      if i%step!=0 { continue }
      def p=profile[i]
      mut list center=vadd(a,vscale(delta,p[0]))
      if motion && tag.startswith("Palm.") {
         if i>=2 { center=vadd(center,vscale(delta,(float(profile[profile.len-1][0])-float(profile[0][0]))*(i==2 ? 0.32 : 0.58))) }
      }
      mut list ring=[]
      for j in range(sides) {
         def f64 theta=6.283185307179586*float(j)/float(sides)
         mut list v=vadd(center,vadd(vscale(lateral,float(p[1])*cos(theta)),vscale(depth,float(p[2])*sin(theta))))
         if (tag.startswith("Boot.") || tag.startswith("Toe.")) && float(v[1])<0.012 {
            v[1]=max(-0.00150,1.65*float(v[1])-0.0078)
         }
         if motion && tag=="Lumbar" && i>=profile.len-2 { v[0]=float(v[0])*0.74 v[2]=float(v[2])*0.74 }
         ring=ring.append(v)
      }
      rings=rings.append(ring)
   }
   mut list xyz=[]
   mut list normals=[]
   mut list uv=[]
   mut list indices=[]
   def int rows=rings.len
   for i in range(rows) {
      def prev=rings[max(0,i-1)]
      def next=rings[min(rows-1,i+1)]
      def ring=rings[i]
      for j in range(sides+1) {
         def int c=j%sides
         xyz=xyz.append(ring[c])
         def tangent=vsub(next[c],prev[c])
         def across=vsub(ring[(c+1)%sides],ring[(c+sides-1)%sides])
         def raw=vcross(tangent,across)
         normals=normals.append(vunit(raw))
         uv=uv.append([float(j)/float(sides),float(i)/float(rows-1)])
         if i>0 && j>0 {
            def int k=xyz.len-1
            def int t=k-sides-1
            indices=indices.extend([t-1,k-1,k,t-1,k,t])
         }
      }
   }
   ;; Split cap normals and UVs from the longitudinal shell seams.
   ;; Mean ring centre direction is the original motion cap direction.
   mut list lo=[0.0,0.0,0.0]
   mut list hi=[0.0,0.0,0.0]
   for j in range(sides) {
      lo=vadd(lo,rings[0][j])
      hi=vadd(hi,rings[rows-1][j])
   }
   def normal=motion ? vunit(vsub(hi,lo)) : axis
   for end in [0,1] {
      def int base=xyz.len
      def ring=rings[end==0 ? 0 : rows-1]
      for j in range(sides) {
         xyz=xyz.append(ring[j])
         normals=normals.append(end==0 ? vscale(normal,-1.0) : normal)
         def f64 theta=6.283185307179586*float(j)/float(sides)
         uv=uv.append([0.5+0.49*cos(theta),0.5+0.49*sin(theta)])
      }
      for j in range(1,sides-1) {
         indices=indices.extend(end==0 ? [base,base+j,base+j+1] : [base,base+j+1,base+j])
      }
   }
   return {"name":tag,"joint":spec["joint"],"material":material,"positions":xyz,"normals":normals,"uv":uv,"indices":indices}
}

fn parts(bool motion) list {
   mut list specs=_base_specs()
   specs=specs.extend(_finish_specs())
   mut list out=[]
   for spec in specs {
      def int color=motion ? _motion_color(spec["tag"],spec["profile"]) : int(spec["material"])
      if color>=0 { out=out.append(_mesh(spec,motion,color)) }
   }
   out
}
