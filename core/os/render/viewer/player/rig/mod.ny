;; Share the controller skin with Motion Lab. Servo is a separate procedural rig test.
module core.os.render.viewer.player.rig(create,rig_generate,bake,animate)
use core
use core.os.path as path
use core.math.parse.3d.gltf.compose as compose
use core.math (sin,cos,sqrt,atan2,min,abs)
use core.math.parse.3d.gltf as gltf
use core.math.physics.controller as controller
use core.math.parse.3d.gltf.builder as builder
use core.os.render.viewer.player.rig.geometry as geo
use core.os.render.viewer.geometry.vector as vec
use core.os.render.viewer.player.rig.gait as gait
use core.os.render.viewer.geometry.quaternion as rot

fn _floats(dict ctx,list vals,str shape,int count,dict extra={},int target=0) int {
   builder.add_accessor(ctx,builder.pack_f32(vals),5126,shape,count,extra,target==0 ? {} : {"target":target})
}

fn _uints(dict ctx,list vals,int width,str shape,int count,dict extra={},int target=0) int {
   builder.add_accessor(ctx,builder.pack_uint(vals,width),width==1 ? 5121 : 5123,shape,count,extra,target==0 ? {} : {"target":target})
}

fn _flatten(list rows) list {
   mut list out=[]
   for r in rows { out=out.extend(r) }
   out
}

fn _mesh(dict ctx,list parts,int material_count,str name) dict {
   def names=geo.joint_names()
   mut list primitives=[]
   mut list sections=[]
   for material in range(material_count) {
      mut list positions=[]
      mut list normals=[]
      mut list uv=[]
      mut list joints=[]
      mut list weights=[]
      mut list indices=[]
      mut int count=0
      mut list lo=[100.0,100.0,100.0]
      mut list hi=[-100.0,-100.0,-100.0]
      for part in parts {
         if int(part["material"])!=material { continue }
         def int joint=part["joint"]
         def list p=part["positions"]
         def list n=part["normals"]
         def list u=part["uv"]
         def list ix=part["indices"]
         sections=sections.append({"name":part["name"],"bone":names[joint],"primitive":primitives.len,
               "firstVertex":count,"vertexCount":p.len,"firstIndex":indices.len,"indexCount":ix.len})
         for i in range(p.len) {
            def v=p[i]
            positions=positions.extend(v)
            normals=normals.extend(n[i])
            uv=uv.extend(u[i])
            joints=joints.extend([joint,0,0,0])
            weights=weights.extend([255,0,0,0])
            for k in range(3) {
               def f64 value=float(v[k])
               if value<float(lo[k]) { lo[k]=value }
               if value>float(hi[k]) { hi[k]=value }
            }
         }
         for i in ix { indices=indices.append(count+int(i)) }
         count+=p.len
      }
      if count==0 { continue }
      assert(count<=65535,"rig material batch fits unsigned short indices")
      def int a=_floats(ctx,positions,"VEC3",count,{"min":lo,"max":hi},34962)
      def int b=_floats(ctx,normals,"VEC3",count,{},34962)
      def int c=_floats(ctx,uv,"VEC2",count,{},34962)
      def int d=_uints(ctx,joints,1,"VEC4",count,{},34962)
      def int e=_uints(ctx,weights,1,"VEC4",count,{"normalized":true},34962)
      def int ix=_uints(ctx,indices,2,"SCALAR",indices.len,{},34963)
      primitives=primitives.append({"material":material,"attributes":{"POSITION":a,"NORMAL":b,"TEXCOORD_0":c,"JOINTS_0":d,"WEIGHTS_0":e},"indices":ix})
   }
   return {"name":name,"primitives":primitives,"extras":{"sections":sections}}
}

fn _channel(dict animation,int node,str path,int time,int output) int {
   def int sampler=builder.push(animation,"samplers",{"input":time,"output":output,"interpolation":"LINEAR"})
   builder.push(animation,"channels",{"sampler":sampler,"target":{"node":node,"path":path}})
}

fn _time(dict ctx,int count,f64 duration) int {
   mut list times=[]
   for i in range(count) { times=times.append(duration*float(i)/float(count-1)) }
   _floats(ctx,times,"SCALAR",count,{"min":[0.0],"max":[duration]})
}

fn _animation(dict ctx,list parts,list piv,list parents,bool step) dict {
   def f64 duration=step ? 2.0 : 4.0
   def int frames=step ? 61 : 121
   def int t_static=_time(ctx,2,duration)
   def int t_rot=_time(ctx,frames,duration)
   def list hips=gait.hips_keys(parts,step)
   def int t_hip=hips.len==2 ? t_static : _time(ctx,hips.len,duration)
   def int scale=_floats(ctx,[1.0,1.0,1.0,1.0,1.0,1.0],"VEC3",2)
   def dict anim={"name":step ? "Humanoid / Step cycle" : "Humanoid / Reach","samplers":[],"channels":[]}
   for j in range(piv.len) {
      def local=parents[j]<0 ? piv[j] : vec.vsub(piv[j],piv[parents[j]])
      def list translation=j==1 ? hips : [local,local]
      def int ta=_floats(ctx,_flatten(translation),"VEC3",translation.len)
      _channel(anim,j,"translation",j==1 ? t_hip : t_static,ta)
      def rotations=gait.rotation_keys(step,j)
      def int ra=_floats(ctx,_flatten(rotations),"VEC4",rotations.len)
      _channel(anim,j,"rotation",rotations.len==2 ? t_static : t_rot,ra)
      _channel(anim,j,"scale",t_static,scale)
   }
   anim
}

fn _camera_rotation(list eye,list target) list {
   ;; Camera local +Z points backwards. Yaw followed by pitch creates the
   ;; authored world-up frame; local -Z looks at target.
   def d=vec.vsub(eye,target)
   def f64 yaw=atan2(d[0],d[2])*0.5
   def f64 pitch=-atan2(d[1],sqrt(float(d[0])*float(d[0])+float(d[2])*float(d[2])))*0.5
   rot.qnorm(rot.qmul([0.0,sin(yaw),0.0,cos(yaw)],[sin(pitch),0.0,0.0,cos(pitch)]))
}

fn _cameras(dict doc,bool motion) list {
   def list views=[
      ["Assembly",[1.21,1.42,3.25],[0.0,0.91,0.0],38.0],
      ["Front",[0.0,0.94,3.08],[0.0,0.91,0.0],39.0],
      ["Profile",[3.13,1.04,0.04],[0.0,0.91,0.0],39.0],
      ["Rear",[0.05,0.96,-3.15],[0.0,0.91,0.0],39.0],
      ["Optics",[0.26,1.71,0.69],[0.0,1.608,0.0],32.0],
      ["Dorsal",[0.52,1.48,-0.94],[0.0,1.33,0.0],37.0],
      ["Gait",[0.73,0.34,1.24],[0.0,0.34,0.06],34.0]]
   mut list roots=[]
   for i in range(views.len) {
      if motion && (i==4 || i==5) { continue }
      def v=views[i]
      def int c=builder.push(doc,"cameras",{"name":v[0],"type":"perspective","perspective":{
               "aspectRatio":1.5,"yfov":float(v[3])*0.017453292519943295,"znear":0.01,"zfar":60.0}})
      def d=vec.vsub(v[1],v[2])
      def int n=builder.push(doc,"nodes",{"name":v[0],"camera":c,"translation":v[1],"rotation":_camera_rotation(v[1],v[2]),
            "extras":{"target":v[2],"focusDistance":sqrt(vec.vdot(d,d))}})
      roots=roots.append(n)
   }
   roots
}

fn create(str variant="motion",str root="") dict {
   "Return an editable scene with the controller asset or the procedural Servo fixture."
   if variant=="motion" {
      def file=root=="" ? path.resolve_repo_asset("etc/assets/models/Player.glb") : path.join(root,"Player.glb")
      def model=compose.open_model(file)
      if !model.get("ok",false) { return dict(0) }
      def doc=model["doc"]
      def binary=model["bin"]
      def scene=doc["scenes"][0]
      scene["nodes"]=scene["nodes"].extend(_cameras(doc,true))
      scene["extras"]["defaultCamera"]="Front"
      return {"doc":doc,"size":len(binary),"chunks":[[0,binary]]}
   }
   if variant!="servo" { return dict(0) }
   def str title="Prism Servo"
   def dict ctx=builder.document("Nytrix / Prism parametric rig")
   def dict doc=builder.json_doc(ctx)
   def list names=geo.joint_names()
   def list piv=geo.joint_pivots()
   def list parents=geo.joint_parents()
   def list parts=geo.parts(false)
   def list materials=geo.materials(false)
   doc["materials"]=materials
   builder.extension(doc,"KHR_materials_emissive_strength")
   builder.push(doc,"meshes",_mesh(ctx,parts,materials.len,"Prism / 7.5 heads"))
   mut list ibm=[]
   mut list ids=[]
   for j in range(names.len) {
      def local=parents[j]<0 ? piv[j] : vec.vsub(piv[j],piv[parents[j]])
      mut list children=[]
      for k in range(j+1,names.len) { if int(parents[k])==j { children=children.append(k) } }
      def dict node={"name":names[j],"translation":local,"rotation":gait.rest_rotation(j)}
      if children.len>0 { node["children"]=children }
      ids=ids.append(builder.push(doc,"nodes",node))
      def p=piv[j]
      ibm=ibm.extend([1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,-p[0],-p[1],-p[2],1.0])
   }
   def int inverse_bind=_floats(ctx,ibm,"MAT4",names.len)
   builder.push(doc,"skins",{"name":"Prism Humanoid","joints":ids,"skeleton":0,"inverseBindMatrices":inverse_bind})
   def int mesh_node=builder.push(doc,"nodes",{"name":"A01 / Articulated shells",
         "mesh":0,"skin":0,"extras":{"closedShells":true,"playerSkin":true}})
   def int armature=builder.push(doc,"nodes",{"name":title,"children":[0],"extras":{
            "playerRig":true,"galleryPose":"Relaxed A stance","heightMeters":1.8,"restPose":"T-pose","skeletonBasis":"Y-up glTF; anatomical left/right"}})
   def list roots=[].append(armature).append(mesh_node)
   def list cameras=_cameras(doc,false)
   doc["scenes"]=[{"name":title,"nodes":roots.extend(cameras),"extras":{"defaultCamera":"Assembly","metersPerUnit":1}}]
   builder.push(doc,"animations",_animation(ctx,parts,piv,parents,false))
   builder.push(doc,"animations",_animation(ctx,parts,piv,parents,true))
   ctx
}

fn rig_generate(str output,str variant="motion") bool {
   "Generate a new self-contained model. The builder preserves existing assets."
   def dict ctx=create(variant)
   if ctx.len==0 { return false }
   builder.write_glb(ctx,output)
}

fn bake(dict ctx,str name,list frames,f64 fps=30.0) int {
   "Bake local player_pose samples into an in-place glTF clip. Returns its index or -1."
   if name=="" || frames.len<2 || !(fps>0.0 && fps<=240.0) { return -1 }
   def doc=builder.json_doc(ctx)
   def binding=gait.player_binding(doc)
   if !binding.contains("ids") { return -1 }
   for clip in doc.get("animations",[]) { if clip["name"]==name { return -1 } }
   def ids=binding["ids"]
   ;; Validate every frame before appending any data to the shared buffer.
   for frame in frames {
      if !is_dict(frame) { return -1 }
      for j in range(1,ids.len) {
         def key=frame.get(ids[j],dict(0))
         if key.get("R",[]).len!=4 || (j==1 && key.get("T",[]).len!=3) { return -1 }
      }
   }
   def animation={"name":name,"samplers":[],"channels":[]}
   def int time=_time(ctx,frames.len,float(frames.len-1)/fps)
   for j in range(1,ids.len) {
      def int id=int(ids[j])
      mut list rotations=[],positions=[]
      for frame in frames {
         def key=frame.get(id)
         rotations=rotations.extend(rot.qnorm(key["R"]))
         if j==1 { positions=positions.extend(key["T"]) }
      }
      if j==1 { _channel(animation,id,"translation",time,_floats(ctx,positions,"VEC3",frames.len)) }
      _channel(animation,id,"rotation",time,_floats(ctx,rotations,"VEC4",frames.len))
   }
   builder.push(doc,"animations",animation)
}

fn animate(dict ctx,str name,list keys,int fps=30) int {
   "Generate an in-place controller clip from timed intent keys in seconds."
   if keys.len<2 || fps<1 || fps>240 { return -1 }
   def fields=["speed","pitch","aim","lean","prone","kick","mantle"]
   mut f64 end=-1.0
   mut list timeline=[]
   for key in keys {
      if !is_dict(key) { return -1 }
      def f64 t=float(key.get("time",-1.0))
      if !(t>end && t<=120.0) || (timeline.len==0 && t!=0.0) { return -1 }
      def pose=timeline.len==0 ? dict(10) : dict_clone(timeline[timeline.len-1])
      for field in fields {
         def f64 v=float(key.get(field,pose.get(field,0.0)))
         def f64 limit=field=="speed" ? 6.0 : (field=="pitch" ? 85.0 : 1.0)
         if !(v>= -limit && v<=limit) || (v<0.0 && field!="speed" && field!="pitch" && field!="lean") { return -1 }
         pose[field]=v
      }
      pose["time"]=t
      timeline=timeline.append(pose)
      end=t
   }
   def int count=int(end*float(fps)+0.5)
   def binding=gait.player_binding(builder.json_doc(ctx))
   if count<1 || !binding.contains("clips") { return -1 }
   def data=gltf.parse_glb_bytes(builder.encode(ctx))
   if data.contains("error") { return -1 }
   def body=controller.spawn(0.0,0.18,0.0,0.0)
   body["ground"]=true
   mut list frames=[]
   mut int k=1
   mut f64 phase=0.0
   for i in range(count+1) {
      def f64 t=end*float(i)/float(count)
      while k<timeline.len-1 && t>float(timeline[k]["time"]) { k+=1 }
      def a=timeline[k-1],b=timeline[k]
      def f64 u=(t-float(a["time"]))/(float(b["time"])-float(a["time"]))
      def f64 weight=u*u*(3.0-2.0*u)
      for field in fields { body[field]=float(a.get(field))+weight*(float(b.get(field))-float(a.get(field))) }
      def f64 speed=float(body["speed"])
      def f64 distance=abs(speed)
      body["clock"]=t
      body["vz"]=0.0-speed
      def bool crawling=float(body["prone"])>0.5
      body["crawl_back"]=crawling && speed<0.0
      body["phase"]=phase-float(int(phase))
      body["stride"]=min(1.0,distance/1.65)
      frames=frames.append(gait.player_pose(binding,body,data))
      phase+=(crawling ? speed : distance)*end/float(count)/(crawling ? controller.crawl_stride : (distance>3.4 ? 3.6 : 1.88))
      phase-=float(int(phase))
      if phase<0.0 { phase+=1.0 }
   }
   gltf.gltf_free_data(data)
   bake(ctx,name,frames,float(count)/end)
}
