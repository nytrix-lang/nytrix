;; Native Prism motion and mechanical rig generators. No external model reads.
;; The same 22-joint skeleton drives every rigid skin section.
module core.os.render.viewer.museum.rig(create,rig_generate)
use core
use core.math (sin,cos,sqrt,atan2)
use core.math.parse.3d.gltf.builder as builder
use core.os.render.viewer.museum.riggeometry as geo
use core.os.render.viewer.museum.riggait as gait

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
      def local=parents[j]<0 ? piv[j] : geo.vsub(piv[j],piv[parents[j]])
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
   def d=geo.vsub(eye,target)
   def f64 yaw=atan2(d[0],d[2])*0.5
   def f64 pitch=-atan2(d[1],sqrt(float(d[0])*float(d[0])+float(d[2])*float(d[2])))*0.5
   gait.qnorm(gait.qmul([0.0,sin(yaw),0.0,cos(yaw)],[sin(pitch),0.0,0.0,cos(pitch)]))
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
      def d=geo.vsub(v[1],v[2])
      def int n=builder.push(doc,"nodes",{"name":v[0],"camera":c,"translation":v[1],"rotation":_camera_rotation(v[1],v[2]),
            "extras":{"target":v[2],"focusDistance":sqrt(geo.vdot(d,d))}})
      roots=roots.append(n)
   }
   roots
}

fn create(str variant="motion") dict {
   "Create a native editable GLB builder context for Prism Motion or Prism Servo."
   if variant!="motion" && variant!="servo" { return {} }
   def bool motion=variant=="motion"
   def str title=motion ? "Prism Motion" : "Prism Servo"
   def dict ctx=builder.document("Nytrix / Prism parametric rig")
   def dict doc=builder.json_doc(ctx)
   def list names=geo.joint_names()
   def list piv=geo.joint_pivots()
   def list parents=geo.joint_parents()
   def list parts=geo.parts(motion)
   def list materials=geo.materials(motion)
   doc["materials"]=materials
   if !motion { builder.extension(doc,"KHR_materials_emissive_strength") }
   builder.push(doc,"meshes",_mesh(ctx,parts,materials.len,motion ? "Motion study" : "Prism / 7.5 heads"))
   mut list ibm=[]
   mut list ids=[]
   for j in range(names.len) {
      def local=parents[j]<0 ? piv[j] : geo.vsub(piv[j],piv[parents[j]])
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
   def int mesh_node=builder.push(doc,"nodes",{"name":motion ? "Mannequin" : "A01 / Articulated shells",
         "mesh":0,"skin":0,"extras":{"closedShells":true}})
   def int armature=builder.push(doc,"nodes",{"name":title,"children":[0],"extras":{
            "galleryPose":"Relaxed A stance","heightMeters":1.8,"restPose":"T-pose","skeletonBasis":"Y-up glTF; anatomical left/right"}})
   def list roots=[].append(armature).append(mesh_node)
   def list cameras=_cameras(doc,motion)
   doc["scenes"]=[{"name":title,"nodes":roots.extend(cameras),"extras":{"defaultCamera":motion ? "Front" : "Assembly","metersPerUnit":1}}]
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
