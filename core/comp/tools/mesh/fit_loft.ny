;; Fit a shared editable loft to an indexed Ny meshport module.
;;
;; Run after meshport. The section controls stay in Ny, while hard-edge corner
;; indices, authored normals, paint, UVs, winding, joints and clips stay intact.
;;
;;   ny core/comp/tools/mesh/fit_loft.ny SOURCE OUTPUT [--stations 3..64]
use core
use core.str as str
use core.math as math
use core.math.parse.data.json as json
use core.math.parse.data.zlib as zlib
use core.encoding as codec
use core.os (file_exists,file_read,file_write)
use core.comp.tools.project.files as files

fn _fail(str why,int code=1) {
   eprint("error: "+why)
   files.tidy()
   exit(code)
}

fn _replace_first(str s,str old,str new) str {
   def at=str.find(s,old)
   if at<0 { return s }
   str.str_slice(s,0,at)+new+str.str_slice(s,at+old.len,s.len)
}

fn _fmt_fixed(f64 v,int precision) str {
   mut f64 x=v
   mut str sign=""
   if x<0.0 { sign="-" x=0.0-x }
   mut f64 scale=1.0
   for i in range(precision) { scale=scale*10.0 }
   def int total=math.round(x*scale)
   ;; Split without overflowing: total is small for these reports, but keep
   ;; formatting exact with integer division by 10^precision.
   def int div=1
   for i in range(precision) { div=div*10 }
   def int ip=total/div
   def int fp=total%div
   mut str frac=to_str(fp)
   while frac.len<precision { frac="0"+frac }
   if precision==0 { return sign+to_str(ip) }
   sign+to_str(ip)+"."+frac
}

fn _f32_bits(f64 v) int {
   def bytes b=bytes(4)
   store32_f32(b,v,0)
   load32(b,0)
}

fn _bytes_of_f64s(list values) bytes {
   def bytes b=bytes(8*values.len)
   for i in range(values.len) { store64_f64(b,float(values[i]),8*i) }
   b
}

fn _b64(any raw) str {
   codec.base64_encode(ptr_add(raw,0),len(raw))
}

fn _table(any raw) str {
   def str encoded=_b64(zlib.compress_zlib(raw,9))
   "s.table("+to_str(len(raw))+",\""+encoded+"\")"
}

fn _interp_increasing(list xp,list fp,list query) list {
   ;; NumPy-compatible piecewise linear interpolation over strictly increasing xp.
   mut list out=[]
   def int m=xp.len
   if m==0 { for x in query { out=out.append(0.0) } return out }
   if m==1 {
      for x in query { def f64 f0=float(fp[0])
         out=out.append(f0) }
      return out
   }
   mut int j=0
   for xv in query {
      def f64 x=float(xv)
      if x<=float(xp[0]) { def f64 f0=float(fp[0])
         out=out.append(f0)
         continue }
      if x>=float(xp[m-1]) { def f64 fl=float(fp[m-1])
         out=out.append(fl)
         continue }
      while j+1<m && float(xp[j+1])<=x { j+=1 }
      def f64 x0=float(xp[j]),x1=float(xp[j+1])
      def f64 y0=float(fp[j]),y1=float(fp[j+1])
      def f64 slope=(y1-y0)/(x1-x0)
      out=out.append(slope*(x-x0)+y0)
   }
   out
}

fn _lower_bound(list xs,f64 v) int {
   mut int lo=0
   mut int hi=xs.len
   while lo<hi {
      def int mid=(lo+hi)/2
      if float(xs[mid])<v { lo=mid+1 } else { hi=mid }
   }
   lo
}

fn _loss(list z,list radii,list knots,bool axis_only=false) f64 {
   mut list keys=[]
   for i in range(knots.len) { if bool(knots[i]) { keys=keys.append(i) } }
   mut list xp=[]
   for k in keys { def any zk=z[k]
      xp=xp.append(zk) }
   mut int nz=z.len
   mut f64 total=0.0
   for axis in range(2) {
      mut list fp=[]
      for k in keys { def any rk=radii[k][axis]
         fp=fp.append(rk) }
      def list approx=_interp_increasing(xp,fp,z)
      mut f64 sum=0.0
      for i in range(nz) {
         def f64 d=float(approx[i])-float(radii[i][axis])
         sum=sum+d*d
      }
      total=total+sum/float(nz)
   }
   total
}

fn _fit(list points,int budget) list {
   mut f64 low=float(points[0][2]),high=low
   for p in points {
      def f64 z=float(p[2])
      if z<low { low=z }
      if z>high { high=z }
   }
   if low==high { _fail("the mesh needs depth along Z") }
   mut list z=[]
   def f64 step=(high-low)/128.0
   for i in range(129) {
      if i==128 { z=z.append(high) }
      else { z=z.append(low+step*float(i)) }
   }
   if low<0.0 && high>0.0 {
      z=z.append(0.0)
      z=sorted(z)
      mut list unique=[]
      for zv in z {
         if unique.len==0 || float(zv)!=float(unique[unique.len-1]) { unique=unique.append(zv) }
      }
      z=unique
   }
   def int nz=z.len
   mut list mids=[]
   for i in range(nz-1) { def f64 zi=float(z[i])
      def f64 zj=float(z[i+1])
      mids=mids.append((zj+zi)/2.0) }
   mut list radii=[]
   mut list populated=[]
   for i in range(nz) { radii=radii.append([0.0,0.0]) populated=populated.append(false) }
   for p in points {
      def int bin=_lower_bound(mids,float(p[2]))
      populated[bin]=true
      def f64 ax=math.abs(float(p[0])),ay=math.abs(float(p[1]))
      if ax>float(radii[bin][0]) { radii[bin][0]=ax }
      if ay>float(radii[bin][1]) { radii[bin][1]=ay }
   }
   mut list px=[]
   for i in range(nz) { if bool(populated[i]) { def any zi=z[i]
         px=px.append(zi) } }
   for axis in range(2) {
      mut list fp=[]
      for i in range(nz) { if bool(populated[i]) { def any ri=radii[i][axis]
            fp=fp.append(ri) } }
      def list vals=_interp_increasing(px,fp,z)
      for i in range(nz) {
         def f64 r=float(vals[i])
         radii[i][axis]=r<1e-8 ? 1e-8 : r
      }
   }
   mut list fixed=[]
   for i in range(nz) { fixed=fixed.append(false) }
   fixed[0]=true
   fixed[nz-1]=true
   for i in range(nz) { if float(z[i])==0.0 { fixed[i]=true } }
   mut list knots=[]
   for i in range(nz) { def bool fi=bool(fixed[i])
      knots=knots.append(fi) }
   def f64 start=_loss(z,radii,knots)
   mut int count=0
   for i in range(nz) { if bool(knots[i]) { count+=1 } }
   while count<budget {
      def f64 current=_loss(z,radii,knots)
      mut f64 best=1e300
      mut int best_i=-1
      for i in range(nz) {
         if bool(knots[i]) { continue }
         knots[i]=true
         def f64 score=_loss(z,radii,knots)
         knots[i]=false
         if score<best { best=score best_i=i }
      }
      if best_i<0 || best>=current { break }
      knots[best_i]=true
      count+=1
   }
   for round in range(20) {
      def f64 before=_loss(z,radii,knots)
      mut list snapshot=[]
      for i in range(nz) { if bool(knots[i]) && !bool(fixed[i]) { snapshot=snapshot.append(i) } }
      for k in snapshot {
         def f64 with_k=_loss(z,radii,knots)
         knots[k]=false
         mut f64 best=1e300
         mut int best_i=-1
         for i in range(nz) {
            if bool(knots[i]) { continue }
            knots[i]=true
            def f64 score=_loss(z,radii,knots)
            knots[i]=false
            if score<best { best=score best_i=i }
         }
         if best_i>=0 && best<with_k { knots[best_i]=true }
         else { knots[k]=true }
      }
      if _loss(z,radii,knots)>=before { break }
   }
   def f64 final_loss=_loss(z,radii,knots)
   mut list indices=[]
   for i in range(nz) { if bool(knots[i]) { indices=indices.append(i) } }
   print(to_str(indices.len)+" stations, projected envelope RMS "+
      _fmt_fixed(1000.0*math.sqrt(start),4)+" -> "+
      _fmt_fixed(1000.0*math.sqrt(final_loss),4)+" mm")
   mut list rows=[]
   for i in indices {
      def any zr=z[i]
      def any r0=radii[i][0]
      def any r1=radii[i][1]
      rows=rows.append([zr,r0,r1,0.0,0.0])
   }
   rows
}

fn _local(list points,list stations) list {
   mut list spans=[]
   def bytes span_bytes=bytes(points.len)
   def bytes coord_bytes=bytes(24*points.len)
   def int ns=stations.len
   for pi in range(points.len) {
      def p=points[pi]
      def f64 pz=float(p[2])
      ;; searchsorted over stations[1:,0]
      mut int lo=0
      mut int hi=ns-1
      while lo<hi {
         def int mid=(lo+hi)/2
         if float(stations[mid+1][0])<pz { lo=mid+1 } else { hi=mid }
      }
      def int idx=lo
      if idx+1>=ns { _fail("point outside the fitted loft span") }
      def a=stations[idx],b=stations[idx+1]
      def f64 t=(pz-float(a[0]))/(float(b[0])-float(a[0]))
      mut list frame=[]
      for k in range(5) { def any ak=a[k]
         def any bk=b[k]
         frame=frame.append(float(ak)+t*(float(bk)-float(ak))) }
      def f64 uvx=(float(p[0])-float(frame[3]))/float(frame[1])
      def f64 uvy=(float(p[1])-float(frame[4]))/float(frame[2])
      def f64 rx=uvx*float(frame[1])+float(frame[3])
      def f64 ry=uvy*float(frame[2])+float(frame[4])
      def f64 rz=float(frame[0])
      if _f32_bits(rx)!=_f32_bits(float(p[0])) ||
      _f32_bits(ry)!=_f32_bits(float(p[1])) ||
      _f32_bits(rz)!=_f32_bits(float(p[2])) {
         _fail("precision loss in reconstructed points")
      }
      store8(span_bytes,idx,pi)
      store64_f64(coord_bytes,uvx,24*pi)
      store64_f64(coord_bytes,uvy,24*pi+8)
      store64_f64(coord_bytes,t,24*pi+16)
   }
   [span_bytes,coord_bytes]
}

fn _pool_matches(str source) list {
   ;; Regex-equivalent scan for:
   ;; (s\.patch\(ctx,[^\n]+\n\s*\[)s\.table\((\d+),"([^"]+)"\)
   mut list matches=[]
   mut int pos=0
   while pos<source.len {
      def int at=str.find_from(source,"s.patch(ctx,",pos)
      if at<0 { break }
      def int nl=str.find_from(source,"\n",at)
      if nl<0 { pos=at+1 continue }
      if nl<=at+12 { ;; [^\n]+ requires at least one character
         pos=at+1
         continue
      }
      mut int q=nl+1
      while q<source.len {
         def int c=load8(source,q)
         if c==32 || c==9 || c==10 || c==13 || c==11 || c==12 { q+=1 } else { break }
      }
      if q>=source.len || load8(source,q)!=91 { pos=at+1 continue }
      def int group1_end=q+1
      if str.str_slice(source,group1_end,group1_end+8)!="s.table(" {
         pos=at+1
         continue
      }
      mut int d=group1_end+8
      mut int d0=d
      while d<source.len && load8(source,d)>=48 && load8(source,d)<=57 { d+=1 }
      if d==d0 || d+2>source.len || load8(source,d)!=44 || load8(source,d+1)!=34 {
         pos=at+1
         continue
      }
      def int len_text_len=d-d0
      def str len_text=str.str_slice(source,d0,d)
      def int b64_start=d+2
      def int quote=str.find_from(source,"\"",b64_start)
      if quote<0 { pos=at+1 continue }
      if quote+1>=source.len || load8(source,quote+1)!=41 { pos=at+1 continue }
      matches=matches.append({"start":at,"end":quote+2,"group1_end":group1_end,
            "len":len_text,"b64":str.str_slice(source,b64_start,quote)})
      pos=quote+2
   }
   matches
}

fn _lines_edited(str body,int expected) list {
   ;; Regex-equivalent re.subn for:
   ;; (?m)^( +s\.table\(\d+,"[^"]+"\),-?\d+)\)\)$
   mut str out=""
   mut int count=0
   mut int pos=0
   while true {
      def int nl=str.find_from(body,"\n",pos)
      def int end=(nl<0) ? body.len : nl
      def str line=str.str_slice(body,pos,end)
      def bool matched=_is_final_table_line(line)
      if matched {
         out=out+str.str_slice(line,0,line.len-2)+",edited))"
         count+=1
      } else { out=out+line }
      if nl<0 { break }
      out=out+"\n"
      pos=nl+1
   }
   [count,out]
}

fn _is_final_table_line(str line) bool {
   mut int i=0
   while i<line.len && load8(line,i)==32 { i+=1 }
   if i==0 || str.str_slice(line,i,i+8)!="s.table(" { return false }
   i+=8
   mut int d=i
   while i<line.len && load8(line,i)>=48 && load8(line,i)<=57 { i+=1 }
   if i==d || i+1>=line.len || load8(line,i)!=44 || load8(line,i+1)!=34 { return false }
   i+=2
   mut int q=i
   while i<line.len && load8(line,i)!=34 { i+=1 }
   if i>=line.len || i+2>=line.len || load8(line,i+1)!=41 || load8(line,i+2)!=44 { return false }
   i+=3
   if i<line.len && load8(line,i)==45 { i+=1 }
   mut int n=i
   while i<line.len && load8(line,i)>=48 && load8(line,i)<=57 { i+=1 }
   if i==n || line.len-i!=2 { return false }
   load8(line,i)==41 && load8(line,i+1)==41
}

fn _generate(str source,int budget) str {
   def list matches=_pool_matches(source)
   mut list pools=[]
   for m in matches {
      def str len_text=to_str(m["len"])
      def int declared=str.atoi(len_text)
      def str b64=to_str(m["b64"])
      if codec.base64_decoded_len(b64)<0 { _fail("bad control pool") }
      def str payload=codec.base64_decode_text(b64)
      def str raw=zlib.decompress_zlib(payload)
      if zlib.error()!="" || len(raw)!=declared || len(raw)%12!=0 { _fail("bad control pool") }
      mut list pool=[]
      mut int off=0
      while off<len(raw) {
         pool=pool.append([float(load32_f32(raw,off)),float(load32_f32(raw,off+4)),
               float(load32_f32(raw,off+8))])
         off+=12
      }
      pools=pools.append(pool)
   }
   mut int patches=0
   mut int scan=0
   while scan<source.len {
      def int at=str.find_from(source,"s.patch(ctx,",scan)
      if at<0 { break }
      patches+=1
      scan=at+12
   }
   if pools.len==0 || pools.len!=patches { _fail("expected an unmodified meshport module") }
   mut list points=[]
   for pool in pools {
      for p in pool { points=points.append(p) }
   }
   def list stations=_fit(points,budget)
   mut list row_texts=[]
   for row in stations {
      mut list cells=[]
      for v in row { cells=cells.append(json.json_encode(float(v))) }
      row_texts=row_texts.append("["+str.join(cells,", ")+"]")
   }
   def str rows=str.join(row_texts,",\n      ")
   mut str body=""
   mut int pos=0
   for mi in range(matches.len) {
      def m=matches[mi]
      def int start=int(m["start"]),end=int(m["end"]),g1=int(m["group1_end"])
      body=body+str.str_slice(source,pos,g1)
      def list local=_local(pools[mi],stations)
      body=body+"loft.points(profile,"+_table(local[0])+",\n         "+_table(local[1])+")"
      pos=end
   }
   body=body+str.str_slice(source,pos,source.len)
   def list edited=_lines_edited(body,pools.len)
   body=to_str(edited[1])
   def int count=int(edited[0])
   if count!=pools.len || str.str_contains(body,"\"TANGENT\"") {
      _fail("expected meshport patches without explicit tangents")
   }
   print(to_str(points.len)+" control points in "+to_str(pools.len)+" patches, exact float32 round trip")
   body=_replace_first(body,"Generated by core/comp/tools/mesh/meshport.ny. Indexed surface controls in scene metres.",
      "Generated by meshport.ny and fit_loft.ny. Section dimensions in metres.")
   body=_replace_first(body,"(create)\nuse core\n",
      "(create,sections,model)\nuse core\nuse core.math.parse.3d.gltf.loft as loft\n")
   body=_replace_first(body,"fn create() dict {",
      ";; [depth, half width, half height, horizontal offset, vertical offset]\n"+
      "fn sections() list {\n   [\n      "+rows+"\n   ]\n}\n\n"+
      "fn create() dict {\n   model([])\n}\n\n"+
      "fn model(list custom) dict {\n"+
      "   \"Build with custom section controls. Keep the original number of sections.\"\n"+
      "   def bool edited=custom.len>0\n"+
      "   assert(!edited || custom.len=="+to_str(stations.len)+",\"wrong section count\")\n"+
      "   def profile=edited ? custom : sections()")
   body
}

fn _parse_int(str value) int {
   mut bool digit=false
   for i in range(value.len) {
      def c=load8(value,i)
      if c>=48 && c<=57 { digit=true }
      else { _fail("invalid --stations value: "+value,2) }
   }
   if !digit && value.len>0 { _fail("invalid --stations value: "+value,2) }
   str.atoi(value)
}

def list words=files.arguments()
mut list positional=[]
mut list stations_values=[]
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--stations" || str.startswith(w,"--stations=") {
      mut str value=""
      if w=="--stations" {
         if i+1>=words.len { _fail("argument --stations: expected one argument",2) }
         value=to_str(words[i+1])
         i+=1
      } else { value=str.str_slice(w,11,w.len) }
      stations_values=stations_values.append(_parse_int(value))
   } elif str.startswith(w,"-") && w!="--" {
      _fail("unrecognized arguments: "+w,2)
   } else { positional=positional.append(w) }
   i+=1
}

if positional.len!=2 { _fail("usage: fit_loft.ny SOURCE OUTPUT [--stations 3..64]",2) }
mut int budget=24

if stations_values.len>1 { _fail("argument --stations: expected one argument",2) }
if stations_values.len==1 {
   budget=int(stations_values[0])
   if budget<3 || budget>64 { _fail("argument --stations: invalid choice: "+to_str(budget)+" (choose from 3..64)",2) }
}

def str source_path=to_str(positional[0]),output_path=to_str(positional[1])
def any source_read=file_read(source_path)

if !is_ok(source_read) { _fail("cannot read "+source_path) }
def str code=_generate(unwrap(source_read),budget)

if file_exists(output_path) { _fail("output already exists: "+output_path) }
match file_write(output_path,code) {
   ok(n) -> { if int(n)!=code.len { _fail("short write: "+output_path) } }
   err(e) -> { _=e _fail("cannot write "+output_path) }
}
