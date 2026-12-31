;; Prism exhibits.py, expressed in the island's Y-up frame. Authored
;; motion is independent of the live solver and scrubs deterministically.
module core.os.render.viewer.play.museum.kinetics(animate,column)
use core
use core.math (min,max,sin,cos,asin,acos,sqrt)
use core.math.parse.3d.gltf.builder as gb

fn _track(dict ctx,dict clip,int node,int time,str path,list values,int count) {
   def int output=gb.add_accessor(ctx,gb.pack_f32(values),5126,path=="rotation" ? "VEC4" : "VEC3",count)
   def int sampler=gb.push(clip,"samplers",{"input":time,"output":output,"interpolation":"LINEAR"})
   _=gb.push(clip,"channels",{"sampler":sampler,"target":{"node":node,"path":path}})
}

fn _orbit(dict ctx,dict nodes) {
   def clip={"name":"Orrery / Nested transforms","channels":[],"samplers":[]}
   mut list times=[]
   for k in range(49) { times=times.append(float(k)/6.0) }
   def int time=gb.add_accessor(ctx,gb.pack_f32(times),5126,"SCALAR",49,{"min":[0.0],"max":[8.0]})
   for name in ["Orrery / Solar path","Orrery / Lunar path"] {
      mut list values=[]
      def f64 rate=name=="Orrery / Solar path" ? 1.0 : -3.0
      for k in range(49) {
         def f64 angle=rate*3.141592653589793*float(k)/48.0
         values=values.extend([0.0,sin(angle),0.0,cos(angle)])
      }
      _track(ctx,clip,int(nodes[name]),time,"rotation",values,49)
   }
   _=gb.push(gb.json_doc(ctx),"animations",clip)
}

fn _cascade(dict ctx,dict nodes,f64 floor_offset) {
   ;; Compute the contact wave backwards from the leading tile.
   ;; h sin(theta - phi) + thickness = pitch cos(phi).
   def clip={"name":"Dynamics / Slide, rebound and cascade","channels":[],"samplers":[]}
   def f64 contact=asin(0.20/1.08)
   def f64 limit=acos(0.10/0.30)
   mut list times=[],frames=[]
   for k in range(397) {
      def f64 t=float(k)/120.0
      times=times.append(t)
      def f64 phase=max(0.0,(t-0.5)/0.14)
      def int lead=min(9,int(phase))
      def list tilt=[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]
      tilt[lead]=min(limit,(phase-float(lead))*contact)
      mut int i=lead
      while i>0 {
         def f64 phi=float(tilt[i])
         tilt[i-1]=phi+asin((0.3*cos(phi)-0.1)/1.08)
         i-=1
      }
      frames=frames.append(tilt)
   }
   def int time=gb.add_accessor(ctx,gb.pack_f32(times),5126,"SCALAR",397,{"min":[0.0],"max":[3.3]})
   for i in range(10) {
      def int idx=int(nodes["Cascade / Tile "+to_str(i+1)])
      def pos=gb.json_doc(ctx)["nodes"][idx]["translation"]
      mut list offset=[],turn=[]
      for frame in frames {
         def f64 a=float(frame[i])
         def f64 s=sin(a),c=cos(a)
         offset=offset.extend([pos[0],float(pos[1])-0.54+0.54*c+0.05*s,float(pos[2])+0.05+0.54*s-0.05*c])
         turn=turn.extend([sin(0.5*a),0.0,0.0,cos(0.5*a)])
      }
      _track(ctx,clip,idx,time,"translation",offset,397)
      _track(ctx,clip,idx,time,"rotation",turn,397)
   }
   _dynamics(ctx,clip,floor_offset)
   _=gb.push(gb.json_doc(ctx),"animations",clip)
}

fn _storage(dict ctx,dict nodes) {
   def doc=gb.json_doc(ctx)
   def time=gb.add_accessor(ctx,gb.pack_f32([0,1,2]),5126,"SCALAR",3,{"min":[0],"max":[2]})
   def output=gb.add_accessor(ctx,gb.pack_f32([0,1,0]),5126,"SCALAR",3)
   def dense=gb.add_accessor(ctx,gb.pack_f32([0,0,0,0,0,0,0,0.31,0,0,0.31,0]),5126,"VEC3",4,
      {"min":[0,0,0],"max":[0,0.31,0]},{"target":34962})
   def ix=gb.append_buffer(ctx,gb.pack_uint([2,3],1))
   def values=gb.append_buffer(ctx,gb.pack_f32([0,0.31,0,0,0.31,0]))
   def sparse=gb.push(doc,"accessors",{"componentType":5126,"count":4,"type":"VEC3",
         "min":[0,0,0],"max":[0,0.31,0],"sparse":{"count":2,"indices":{"bufferView":ix,"componentType":5121},"values":{"bufferView":values}}})
   mut list channels=[]
   for name in ["Dense","Sparse"] {
      def idx=nodes[name]
      def mesh=doc["meshes"][doc["nodes"][idx]["mesh"]]
      mesh["weights"]=[0.0]
      mesh["primitives"][0]["targets"]=[{"POSITION":name=="Dense" ? dense : sparse}]
      channels=channels.append({"sampler":0,"target":{"node":idx,"path":"weights"}})
   }
   _=gb.push(doc,"animations",{"name":"Morph trace / Dense and sparse","samplers":[{"input":time,"output":output}],"channels":channels})
}

fn animate(dict ctx,dict nodes,f64 floor_offset=0.0) {
   _orbit(ctx,nodes)
   _cascade(ctx,nodes,floor_offset)
   _storage(ctx,nodes)
   _uv(ctx,nodes)
}

;; The three weighted joints belong only to this elastic column. The
;; humanoid remains the default physics skin, independent of display order.
fn column(list socket) dict {
   def ctx=gb.document("Prism / Elastic column")
   def doc=gb.json_doc(ctx)
   mut list pos=[],norm=[],ix=[],weights=[],joints=[],ibm=[]
   for j in range(37) {
      def f64 t=float(j)/36.0
      def f64 v=max(0.0,min(2.0,3.0*t-0.5))
      def int a=int(v)
      def f64 f=v-float(a)
      def f64 radius=0.14+0.085*sin(t*3.14159265)*sin(t*3.14159265)
      def f64 dr=0.085*3.14159265*sin(t*6.2831853)
      for k in range(24) {
         def f64 angle=6.2831853*float(k)/24.0+1.6*t
         def f64 c=cos(angle),s=sin(angle)
         def f64 slope= -(dr+0.11*6.2831853*c*cos(t*6.2831853))/1.08
         def f64 len=sqrt(c*c+s*s/0.2916+slope*slope)
         pos=pos.extend([radius*c+0.11*sin(t*6.2831853),1.08*t,0.54*radius*s])
         norm=norm.extend([c/len,slope/len,s/(0.54*len)])
         weights=weights.extend([1.0-f,f,0.0,0.0])
         joints=joints.extend([a,f>0.0 ? a+1 : 0,0,0])
         if j>0 {
            def int b=(j-1)*24+k
            def int d=(j-1)*24+(k+1)%24
            ix=ix.extend([b,b+24,d,d,b+24,d+24])
         }
      }
   }
   for k in range(1,23) { ix=ix.extend([0,k,k+1,864,865+k,864+k]) }
   def prim=gb.primitive(ctx,{"positions":pos,"normals":norm,"indices":ix,"min":[-0.335,0,-0.122],"max":[0.335,1.08,0.122]})
   def count=pos.len/3
   prim["attributes"]["JOINTS_0"]=gb.add_accessor(ctx,gb.pack_uint(joints,1),5121,"VEC4",count,{},{"target":34962})
   prim["attributes"]["WEIGHTS_0"]=gb.add_accessor(ctx,gb.pack_f32(weights),5126,"VEC4",count,{},{"target":34962})
   prim["material"]=0
   doc["materials"]=[{"name":"Satin chartreuse","pbrMetallicRoughness":{"baseColorFactor":[0.46,0.60,0.15,1],"roughnessFactor":0.28,"metallicFactor":0.54}}]
   doc["meshes"]=[{"primitives":[prim]}]
   doc["nodes"]=[{"name":"Elastic / Base","translation":socket,"children":[1]},
      {"name":"Elastic / Middle","translation":[0,0.36,0],"children":[2]},
      {"name":"Elastic / Tip","translation":[0,0.36,0]},
      {"name":"Motion / Skinned elastic column","mesh":0,"skin":0}]
   doc["scenes"][0]["nodes"]=[0,3]
   for i in range(3) { ibm=ibm.extend([1,0,0,0,0,1,0,0,0,0,1,0,0,-0.36*float(i),0,1]) }
   doc["skins"]=[{"joints":[0,1,2],"skeleton":0,"inverseBindMatrices":gb.add_accessor(ctx,gb.pack_f32(ibm),5126,"MAT4",3)}]
   def clip={"name":"Motion / Three-bone armature","channels":[],"samplers":[]}
   def time=gb.add_accessor(ctx,gb.pack_f32([0,1.166667,2.633333,4,8]),5126,"SCALAR",5,{"min":[0],"max":[8]})
   for i in [1,2] {
      mut list curve=[]
      for angle in(i==1 ? [0.0,0.54,-0.41,0.0,0.0] : [0.0,-0.74,0.63,0.0,0.0]) {
         curve=curve.extend([0,0,sin(float(angle)*0.5),cos(float(angle)*0.5)])
      }
      _track(ctx,clip,i,time,"rotation",curve,5)
   }
   doc["animations"]=[clip]
   gb.model(ctx)
}

fn _uv(dict ctx,dict nodes) {
   def clip={"name":"UV / Independent texture transforms","channels":[],"samplers":[]}
   def time=gb.add_accessor(ctx,gb.pack_f32([0,1,2,3,4,5,6,7,8]),5126,"SCALAR",9,{"min":[0],"max":[8]})
   for i in range(3) {
      mut list turn=[]
      for j in range(9) {
         def f64 angle=0.38*sin(0.7853981634*float(j))*float(i+1)
         turn=turn.extend([0.0,0.0,sin(angle),cos(angle)])
      }
      _track(ctx,clip,nodes["UV set "+to_str(i)],time,"rotation",turn,9)
   }
   _=gb.push(gb.json_doc(ctx),"animations",clip)
}

fn _dynamics(dict ctx,dict clip,f64 floor_offset) {
   ;; Repeatable release for scrubbing without a running physics world.
   ;; The same node poses and coefficients seed the interactive solver.
   ;; Nodes already include the hall translation; supports share that frame.
   def doc=gb.json_doc(ctx)
   mut list times=[]
   for k in range(145) { times=times.append(float(k)/30.0) }
   def time=gb.add_accessor(ctx,gb.pack_f32(times),5126,"SCALAR",145,{"min":[0],"max":[4.8]})
   for i in range(doc["nodes"].len) {
      def node=doc["nodes"][i]
      def body=node.get("extras",{}).get("physics",{})
      if body.get("mode",0)!=1 { continue }
      def name=node["name"]
      def pos=node["translation"]
      def f64 x=float(pos[0]),y=float(pos[1]),z=float(pos[2])
      def f64 radius=float(node["scale"][1])*0.5
      def f64 friction=float(body.get("friction",0.0))
      def f64 bounce=float(body.get("bounce",0.0))
      mut list points=[],turn=[]
      for k in range(145) {
         def f64 t=max(0.0,float(k)/30.0-0.35)
         if name=="Range / Slider" {
            def f64 travel=min(3.08,4.905*max(0.0,0.362-0.932*friction)*t*t)
            def f64 pitch=max(0.0,min(1.0,(2.92-travel)/0.42))
            points=points.extend([x+travel,max(floor_offset+0.522,y-0.388*travel),z])
            turn=turn.extend([0,0,-sin(0.18505*pitch),cos(0.18505*pitch)])
         } elif name=="Convex / Contact sphere" {
            def f64 roll=min(0.96,2.7*max(0.0,t-0.39)*max(0.0,t-0.39))
            def f64 support=floor_offset+max(0.48,0.972-0.71*roll)
            points=points.extend([x,max(support,y-4.905*t*t),z-roll])
            turn=turn.extend([-sin(2.5*roll),0,0,cos(2.5*roll)])
         } else {
            ;; Rebound balls land on their anvils ("rest", the strike face).
            def f64 floor=floor_offset+(name=="Concave / Contact sphere" ? 0.565 : float(node["extras"].get("rest",0.92))+radius)
            def f64 hit=sqrt((y-floor)/4.905)
            mut f64 h=y-4.905*t*t
            if t>hit {
               mut f64 rest=t-hit,speed=9.81*hit*bounce
               while speed>0.01 && rest>2.0*speed/9.81 {
                  rest-=2.0*speed/9.81
                  speed*=bounce
               }
               h=floor+max(0.0,rest*(speed-4.905*rest))
            }
            points=points.extend([x,h,z])
         }
      }
      _track(ctx,clip,i,time,"translation",points,145)
      if turn.len>0 { _track(ctx,clip,i,time,"rotation",turn,145) }
   }
}
