;; Indexed surface recipes. Hard edges and texture seams split render vertices,
;; while each control point and normal only needs to be authored once.
module core.math.parse.3d.gltf.surface(table,patch,channel,attribute,grid,stamp,combine,sweep,batches)
use core
use core.encoding (base64_decode_text)
use core.math (sqrt,abs,min,max,sin,cos)
use core.math.parse.data.zlib (decompress_zlib_exact_silent)
use core.math.parse.3d.gltf.builder as gb

fn table(int size,str text) str {
   "Read a bounded, typed control table emitted by meshport."
   assert(size>0 && size<=268435456,"invalid control table size")
   def str out=decompress_zlib_exact_silent(base64_decode_text(text),size)
   assert(out.len==size,"invalid compressed control table")
   out
}

fn _pool(any values,str keys,int count,int width,int reflect) bytes {
   def bytes result=bytes(count*width)
   def ptr p=result,src=values
   assert(keys.len==count*2 && values.len%width==0,"invalid corner stream")
   mut int i=0
   while i<count {
      def int source=load16(keys,2*i)*width
      assert(source+width<=values.len,"corner is outside control pool")
      for k in range(width/4) {
         def int bits=load32(src,source+k*4)
         store32(p,k==reflect ? (bits^0x80000000) : bits,i*width+4*k)
      }
      i+=1
   }
   result
}

fn _skin(dict ctx,int count,list runs) list {
   def bytes joints=bytes(4*count),weights=bytes(16*count)
   def ptr j=joints,w=weights
   mut int i=0
   for run in runs {
      def int bone=int(run[0]),end=i+int(run[1])
      assert(bone>=0 && bone<256 && end<=count && end>i,"bad rigid skin run")
      while i<end {
         store32(j,bone,i*4)
         store32_f32(w,1.0,16*i)
         store32(w,0,16*i+4) store32(w,0,16*i+8) store32(w,0,16*i+12)
         i+=1
      }
   }
   assert(i==count,"unassigned skin vertices")
   [gb.add_accessor(ctx,joints,5121,"VEC4",count,{},{"target":34962}),gb.add_accessor(ctx,weights,5126,"VEC4",count,{},{"target":34962})]
}

;; Each step addresses a previous edge or introduces a point. The first
;; three codes reuse corners of the last face, code 3 advances the frontier,
;; and 4+ are explicit references for irregular patches and closing seams.
fn _faces(str steps,int count,int corners,bool flip) bytes {
   def bytes result=bytes(corners*2)
   def ptr dst=result
   mut int i=0,next=0
   assert(corners>0 && corners%3==0 && steps.len==2*corners,"invalid face stream")
   while i<corners {
      for k in range(3) {
         def int op=load16(steps,2*(i+k))
         mut int at=op-4
         if op==3 { at=next next+=1 }
         elif op<3 {
            assert(i>=3,"edge without parent")
            at=load16(dst,2*(i-3+(flip && op>0 ? 3-op : op)))
         }
         assert(at>=0 && at<count,"index beyond vertex count")
         store16(dst,at,2*(i+(flip && k>0 ? 3-k : k)))
      }
      i+=3
   }
   result
}

;; Preserve authored splits by accumulating on render vertices. An isolated
;; corner or a collapsed triangle keeps its original normal.
fn _reshape(ptr p,ptr n,ptr ix,int count,int corners,list lo,list hi) {
   def bytes scratch=bytes(24*count)
   def ptr sums=scratch
   for k in range(3) {
      lo[k]=load32_f32(p,4*k)
      hi[k]=lo[k]
   }
   for i in range(count) {
      for k in range(3) {
         def f64 v=load32_f32(p,12*i+4*k)
         assert(abs(v)<=3.4e38,"nonfinite deformed point")
         lo[k]=min(float(lo[k]),v)
         hi[k]=max(float(hi[k]),v)
         store64_f64(sums,0.0,24*i+8*k)
      }
   }
   for t in range(corners/3) {
      def int a=12*load16(ix,6*t),b=12*load16(ix,6*t+2),c=12*load16(ix,6*t+4)
      for k in range(3) {
         def int u=4*((k+1)%3),v=4*((k+2)%3)
         def f64 x=load32_f32(p,a+u),y=load32_f32(p,a+v)
         def f64 area=(load32_f32(p,b+u)-x)*(load32_f32(p,c+v)-y)-(load32_f32(p,b+v)-y)*(load32_f32(p,c+u)-x)
         for j in range(3) {
            def int offset=24*load16(ix,6*t+2*j)+8*k
            store64_f64(sums,load64_f64(sums,offset)+area,offset)
         }
      }
   }
   for i in range(count) {
      def f64 x=load64_f64(sums,24*i),y=load64_f64(sums,24*i+8),z=load64_f64(sums,24*i+16)
      def f64 length=sqrt(x*x+y*y+z*z)
      if length>1e-18 {
         for k in range(3) { store32_f32(n,load64_f64(sums,24*i+8*k)/length,12*i+4*k) }
      }
   }
}

fn patch(dict ctx,int finish,int count,int corners,list bounds,list points,list normals,list uv,list runs,str faces,int reflect= -1,bool reshape=false) dict {
   "Emit a material patch in metres. Reflection axis is -1 (none), 0 (X), 1 (Y) or 2 (Z)."
   assert(count>=3 && count<=65532 && reflect>= -1 && reflect<=2,"invalid patch size or axis")
   assert(bounds.len==2 && bounds[0].len==3 && bounds[1].len==3,"invalid position bounds")
   mut list lo=[],hi=[]
   for k in range(3) {
      def f64 a=float(bounds[0][k]),b=float(bounds[1][k])
      assert(a<=b && abs(a)<=3.4e38 && abs(b)<=3.4e38,"invalid position range")
      lo=lo.append(k==reflect ? 0.0-b : a)
      hi=hi.append(k==reflect ? 0.0-a : b)
   }
   def bytes p=_pool(points[0],points[1],count,12,reflect)
   def bytes n=_pool(normals[0],normals[1],count,12,reflect)
   def bytes ix=_faces(faces,count,corners,reflect>=0)
   if reshape { _reshape(p,n,ix,count,corners,lo,hi) }
   def dict target={"target":34962}
   def dict attributes={}
   attributes["POSITION"]=gb.add_accessor(ctx,p,5126,"VEC3",count,{"min":lo,"max":hi},target)
   attributes["NORMAL"]=gb.add_accessor(ctx,n,5126,"VEC3",count,{},target)
   if uv.len>0 { attributes["TEXCOORD_0"]=gb.add_accessor(ctx,_pool(uv[0],uv[1],count,8,-1),5126,"VEC2",count,{},target) }
   if runs.len>0 {
      def list skin=_skin(ctx,count,runs)
      attributes["JOINTS_0"]=skin[0] attributes["WEIGHTS_0"]=skin[1]
   }
   def dict out={"attributes":attributes,"indices":gb.add_accessor(ctx,ix,5123,"SCALAR",corners,{},{"target":34963})}
   if finish>=0 { out["material"]=finish }
   out
}

fn attribute(dict ctx,dict part,str key,int kind,str shape,str samples,int reflect= -1) {
   "Attach a packed vertex channel to a patch. Tangent parity follows the reflected triangle winding."
   def attrs=part["attributes"]
   def int count=int(ctx["doc"]["accessors"][attrs["POSITION"]]["count"])
   def int lanes=int({"VEC2":2,"VEC3":3,"VEC4":4}.get(shape,0))
   def int size=int({5121:1,5123:2,5126:4}.get(kind,0))
   assert(lanes>0 && size>0 && samples.len==count*lanes*size && !attrs.contains(key),"invalid or duplicate channel")
   assert(reflect>= -1 && reflect<3,"bad reflection")
   def bytes raw=bytes(samples.len)
   def ptr dst=raw,src=samples
   memcpy(dst,src,samples.len)
   if key=="TANGENT" && reflect>=0 {
      assert(kind==5126 && lanes==4,"expected float4 tangent")
      for i in range(count) {
         def int off=i*16+4*reflect
         store32(dst,load32(dst,off)^0x80000000,off)
         store32(dst,load32(dst,i*16+12)^0x80000000,i*16+12)
      }
   }
   _=dict_set(attrs,key,gb.add_accessor(ctx,raw,kind,shape,count,{},{"target":34962}))
}

fn channel(dict ctx,str shape,int count,str samples,dict extra={}) int {
   "Append bind transforms or keyframes without changing their FLOAT bits."
   def int width=int({"SCALAR":1,"VEC2":2,"VEC3":3,"VEC4":4,"MAT4":16}.get(shape,0))
   assert(count>0 && width>0 && samples.len==count*width*4,"bad float channel")
   gb.add_accessor(ctx,samples,5126,shape,count,extra)
}

fn _numeric(list values) bool {
   for v in values { if !(is_float(v) || is_int(v)) || !(abs(float(v))<=3.4e38) { return false } }
   true
}

fn _shape(list p,list n,list uv,list ix) dict {
   if p.len<9 || p.len%3!=0 || n.len!=p.len || ix.len==0 || ix.len%3!=0 || (uv.len>0 && uv.len*3!=2*p.len) { return {} }
   if !_numeric(p) || !_numeric(n) || !_numeric(uv) { return {} }
   def list lo=[3.4e38,3.4e38,3.4e38],hi=[-3.4e38,-3.4e38,-3.4e38]
   for i in range(p.len) {
      def int k=i%3
      def f64 v=float(p[i])
      lo[k]=min(float(lo[k]),v) hi[k]=max(float(hi[k]),v)
   }
   for index in ix { if !is_int(index) || int(index)<0 || int(index)>=p.len/3 { return {} } }
   {"positions":p,"normals":n,"indices":ix,"uv":uv,"min":lo,"max":hi}
}

fn grid(list rows,bool closed=false) dict {
   "Loft XYZ rings or open polylines. Smooth area-weighted normals, UV seam and shortest diagonals."
   if rows.len<2 || !is_list(rows[0]) { return {} }
   def int w=rows[0].len,h=rows.len,stride=w+(closed ? 1 : 0)
   if w<(closed ? 3 : 2) { return {} }
   mut list p=[],n=[],ix=[],uv=[]
   for j in range(h) {
      if !is_list(rows[j]) || rows[j].len!=w { return {} }
      for i in range(stride) {
         if !is_list(rows[j][i%w]) { return {} }
         def list a=rows[j][i%w]
         if a.len!=3 || !_numeric(a) { return {} }
         p=p.extend(a) n=n.extend([0.0,0.0,0.0])
         uv=uv.append(float(i)/float(stride-1)).append(float(j)/float(h-1))
      }
   }
   for j in range(h-1) { for i in range(stride-1) {
         def int a=j*stride+i,b=a+1,c=b+stride,d=a+stride
         mut f64 ac=0.0,bd=0.0
         for k in range(3) {
            def f64 u=float(p[3*a+k])-float(p[3*c+k]),v=float(p[3*b+k])-float(p[3*d+k])
            ac+=u*u bd+=v*v
         }
         ix=ix.extend(ac<=bd ? [a,b,c,a,c,d] : [a,b,d,b,c,d])
      } }
   for t in range(ix.len/3) {
      def int a=int(ix[t*3])*3,b=int(ix[t*3+1])*3,c=int(ix[t*3+2])*3
      for k in range(3) {
         def int u=(k+1)%3,v=(k+2)%3
         def f64 area=(float(p[b+u])-float(p[a+u]))*(float(p[c+v])-float(p[a+v]))-(float(p[c+u])-float(p[a+u]))*(float(p[b+v])-float(p[a+v]))
         for r in [a,b,c] { n[r+k]=float(n[r+k])+area }
      }
   }
   if closed {
      for j in range(h) { for k in range(3) {
            def int a=3*j*stride+k,b=a+3*w
            n[a]=float(n[a])+float(n[b]) n[b]=n[a]
         } }
   }
   for i in range(p.len/3) {
      def int a=3*i
      def f64 x=float(n[a]),y=float(n[a+1]),z=float(n[a+2]),len_=sqrt(x*x+y*y+z*z)
      if !(len_>1e-15) { return {} }
      for k in range(3) { n[a+k]=float(n[a+k])/len_ }
   }
   _shape(p,n,uv,ix)
}

fn stamp(dict shape,list frame) dict {
   "Affine instance using [origin,X,Y,Z]. Inverse-transpose normals and winding survive shear, scale and reflection."
   if frame.len!=4 || !_valid(shape) { return {} }
   for axis in frame { if !is_list(axis) || axis.len!=3 || !_numeric(axis) { return {} } }
   mut list cof=[]
   for i in range(3) {
      def list a=frame[1+(i+1)%3],b=frame[1+(i+2)%3]
      cof=cof.append([float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])])
   }
   mut f64 det=0.0
   for k in range(3) { det+=float(frame[1][k])*float(cof[0][k]) }
   if abs(det)<1e-18 { return {} }
   def int count=shape["positions"].len/3
   mut list p=list(count*3),n=list(count*3)
   def list src=shape["indices"]
   mut list ix=list(src.len)
   for i in range(count) {
      mut list transformed=[]
      mut f64 r=0.0
      for k in range(3) {
         mut f64 x=float(frame[0][k]),y=0.0
         for j in range(3) {
            x+=float(shape["positions"][3*i+j])*float(frame[j+1][k])
            y+=float(shape["normals"][3*i+j])*float(cof[j][k])
         }
         p=p.append(x) transformed=transformed.append(y) r+=y*y
      }
      if !(r>0.0) { return {} }
      for k in range(3) { n=n.append(float(transformed[k])*(det<0.0 ? -1.0 : 1.0)/sqrt(r)) }
   }
   for i in range(src.len/3) {
      def int a=i*3
      ix=ix.append(int(src[a])).append(int(src[a+(det<0.0 ? 2 : 1)])).append(int(src[a+(det<0.0 ? 1 : 2)]))
   }
   def list uv=[].extend(shape.get("uv",[]))
   _shape(p,n,uv,ix)
}

fn combine(list shapes) dict {
   "Batch indexed instances of the same finish without welding hard edges."
   mut list p=[],n=[],uv=[],ix=[]
   for shape in shapes {
      if !is_dict(shape) || !_valid(shape) { return {} }
      def int base=p.len/3
      for index in shape["indices"] {
         if int(index)<0 || int(index)>=shape["positions"].len/3 { return {} }
         ix=ix.append(base+int(index))
      }
      p=p.extend(shape["positions"]) n=n.extend(shape["normals"]) uv=uv.extend(shape.get("uv",[]))
   }
   _shape(p,n,uv,ix)
}

fn _valid(dict shape) bool {
   for key in ["positions","normals","indices"] { if !is_list(shape.get(key,0)) { return false } }
   def uv=shape.get("uv",[])
   is_list(uv) && _shape(shape["positions"],shape["normals"],uv,shape["indices"]).len>0
}

fn _unit(f64 x,f64 y,f64 z) list {
   def f64 d=sqrt(x*x+y*y+z*z)
   if !(d>1.0e-12) { return [] }
   [x/d,y/d,z/d]
}

fn _cross(list a,list b) list {
   _unit(float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0]))
}

fn sweep(list path,int sides=12) dict {
   "Sweep an open tube along [x,y,z,radius] stations. Transport the radial axis to avoid roll at vertical tangents."
   if sides<3 || sides>4096 || path.len<2 { return {} }
   for station in path {
      if !is_list(station) || station.len!=4 || !_numeric(station) || float(station[3])<=0.0 { return {} }
   }
   mut list rows=[],axis=[],prev=[]
   for j in range(path.len) {
      def a=path[j>0 ? j-1 : j],b=path[j+1<path.len ? j+1 : j],c=path[j]
      if j>0 && c[0]==a[0] && c[1]==a[1] && c[2]==a[2] { return {} }
      def t=_unit(float(b[0])-float(a[0]),float(b[1])-float(a[1]),float(b[2])-float(a[2]))
      if t.len==0 { return {} }
      if j==0 { axis=_cross(t,abs(float(t[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0]) }
      else {
         ;; Minimal rotation mapping prev to t, applied to a perpendicular vector.
         mut f64 denom=1.0,dot=0.0
         for k in range(3) { denom+=float(prev[k])*float(t[k]) dot+=float(axis[k])*float(t[k]) }
         if denom<1e-8 { return {} }
         for k in range(3) { axis[k]=float(axis[k])-(float(prev[k])+float(t[k]))*dot/denom }
      }
      def side=_cross(t,axis)
      if side.len==0 { return {} }
      axis=_cross(side,t)
      mut list row=[]
      for i in range(sides) {
         def f64 angle=6.283185307179586*float(i)/float(sides)
         def f64 u=cos(angle)*float(c[3]),v=sin(angle)*float(c[3])
         mut list point=[]
         for k in range(3) { point=point.append(float(c[k])+u*float(axis[k])+v*float(side[k])) }
         row=row.append(point)
      }
      rows=rows.append(row)
      prev=t
   }
   grid(rows,true)
}

fn batches(list pieces) list {
   "Group [material, shape] pairs by first appearance. Returns [material, combined shape] pairs ready for builder.primitive."
   def groups={}
   mut list order=[],out=[]
   for pair in pieces {
      if !is_list(pair) || pair.len!=2 || !is_int(pair[0]) || !is_dict(pair[1]) { return [] }
      def int finish=int(pair[0])
      def str key=to_str(finish)
      if !groups.contains(key) { order=order.append(finish) groups[key]=[] }
      groups[key]=groups[key].append(pair[1])
   }
   for key in order {
      def merged=combine(groups[to_str(key)])
      if merged.len==0 { return [] }
      out=out.append([key,merged])
   }
   out
}
