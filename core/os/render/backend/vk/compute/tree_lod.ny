;; Far-tree LOD from the mesh optimizer. meadow.glsl mode 95 runs the real
;; tree generator once per species and variant (10 m tall, no wind) into the
;; GI buffer's capture area; build() reads that back once, simplifies each
;; template into two levels and uploads them with one indirect draw command
;; per template level. Bark (and palm fronds, which are strips) is welded
;; and reduced by meshopt simplify_sloppy, which keeps original vertices so
;; every attribute stays exact; leaf cards are thinned and the survivors
;; enlarged about their centres so the crown keeps its cover.
;;
;; Offsets mirror meadow.glsl (TPL_*), in vec4 units of the GI buffer.
;; Vertex layout, 48 bytes: (position from the root, card u), (normal,
;; card v), tint; tint.w is the fragment kind, 0 for a dropped vertex.
module core.os.render.backend.vk.compute.tree_lod(build)
use core
use core.math (sqrt,min,max)
use core.math.parse.3d.meshopt as mo
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.buffers (mapped_readback,_copy_buffer_region,_upload_host_to_buffer,_destroy_bound_buffer)

def int TREE_V=4152
def int BARK=1392
def int VARIANTS=3
def int TEMPLATES=15
def int LODS=2
def int INST_CAP=1024
def int FLAG=58856
def int CMDS=58857
def int VERTS=124425
def int VERT_CAP=98304
def int RAW=419337

;; GI buffer bytes this layout needs (blades.ny sizes the buffer with it).
def int BYTES_END=(RAW+TEMPLATES*TREE_V*3)*16
def int V=48

fn _kind(ptr v) f64 { load32_f32(v,44) }

fn _put(ptr out,int at,ptr src) { memcpy(ptr_add(out,at*V),src,V) }

;; Weld the vertices of the chosen triangles (exact position and card
;; coordinates), so the simplifier sees connected wood.
fn _weld(ptr raw,list tris,ptr verts,ptr idx) int {
   mut dict seen=dict(tris.len*2+16)
   mut int n=0
   mut int w=0
   for t in tris {
      mut int c=0
      while c<3 {
         def ptr v=ptr_add(raw,(int(t)*3+c)*V)
         def int key=(load32(v,0)*73856093)^(load32(v,4)*19349663)^(load32(v,8)*83492791)^(load32(v,12)*2654435761)^(load32(v,28)*40503)
         mut int at=int(seen.get(key,-1))
         if at<0 { at=n memcpy(ptr_add(verts,n*V),v,V) seen[key]=n n+=1 }
         store32(idx,at,w*4)
         w+=1
         c+=1
      }
   }
   n
}

fn build(?handle gi) bool {
   "Read the captured templates back, simplify them and upload levels and draw commands. False leaves the stand-ins in place."
   if !gi { return false }
   def int raw_bytes=TEMPLATES*TREE_V*V
   def ptr rb=mapped_readback(raw_bytes)
   if !rb { return false }
   defer { _destroy_bound_buffer(load64_h(rb,0),load64_h(rb,8)) free(rb) }
   if !_copy_buffer_region(gi,load64_h(rb,0),RAW*16,0,raw_bytes,true) { return false }
   def ptr map=load64(rb,16)
   def ptr out=malloc(VERT_CAP*V)
   def ptr cmds=zalloc(32*16)
   def ptr verts=malloc(TREE_V*V)
   def ptr idx=malloc(TREE_V*4)
   def ptr reduced=malloc(TREE_V*4+8)
   defer { free(out) free(cmds) free(verts) free(idx) free(reduced) }
   if !out || !cmds || !verts || !idx || !reduced { return false }
   def list ratio=[0.30,0.10]
   def list keep=[2,4]
   def list grow=[1.41,2.0]
   mut int used=0
   mut int t=0
   while t<TEMPLATES {
      def ptr raw=ptr_add(map,t*TREE_V*V)
      def bool palm=t/VARIANTS==2
      ;; Triangles of wood (and palm fronds) for the simplifier; leaf cards
      ;; (six vertices each) are thinned instead.
      mut list wood=[]
      mut list cards=[]
      mut int k=0
      while k<TREE_V {
         if k<BARK || palm {
            if _kind(ptr_add(raw,k*V))>0.5 && _kind(ptr_add(raw,(k+1)*V))>0.5 && _kind(ptr_add(raw,(k+2)*V))>0.5 { wood=wood.append(k/3) }
            k+=3
         } else {
            mut bool live=true
            mut int c=0
            while c<6 { if !(_kind(ptr_add(raw,(k+c)*V))>0.5) { live=false } c+=1 }
            if live { cards=cards.append(k) }
            k+=6
         }
      }
      def int nv=_weld(raw,wood,verts,idx)
      def int icnt=wood.len*3
      mut int l=0
      while l<LODS {
         def int first=used
         ;; Wood: the mesh optimizer's reduction over welded vertices.
         mut int n=icnt
         mut ptr src=idx
         if icnt>=30 {
            def int target=max(9,(int(float(icnt)*float(ratio[l]))/3)*3)
            def f64 err=mo.simplify_sloppy(verts,nv,V,idx,icnt,true,target,ptr_add(reduced,8))
            def int got=int(load64(reduced,0))
            if err>0.0 && got>=3 { n=got src=ptr_add(reduced,8) }
         }
         if used+n+cards.len*6>VERT_CAP { return false }
         mut int i=0
         while i<n { _put(out,used,ptr_add(verts,int(load32(src,i*4))*V)) used+=1 i+=1 }
         ;; Leaves: every keep-th card, grown about its centre to keep the
         ;; crown's cover.
         def int every=int(keep[l])
         def f64 g=float(grow[l])
         mut int ci=0
         while ci<cards.len {
            if ci%every==0 {
               def ptr c0=ptr_add(raw,int(cards[ci])*V)
               mut f64 cx=0.0,cy=0.0,cz=0.0
               mut int c=0
               while c<6 {
                  def ptr v=ptr_add(c0,c*V)
                  cx+=load32_f32(v,0) cy+=load32_f32(v,4) cz+=load32_f32(v,8)
                  c+=1
               }
               cx/=6.0 cy/=6.0 cz/=6.0
               c=0
               while c<6 {
                  def ptr v=ptr_add(c0,c*V)
                  def ptr o=ptr_add(out,used*V)
                  memcpy(o,v,V)
                  store32_f32(o,cx+(load32_f32(v,0)-cx)*g,0)
                  store32_f32(o,cy+(load32_f32(v,4)-cy)*g,4)
                  store32_f32(o,cz+(load32_f32(v,8)-cz)*g,8)
                  used+=1
                  c+=1
               }
            }
            ci+=1
         }
         def int d=t*LODS+l
         store32(cmds,used-first,d*16) store32(cmds,0,d*16+4)
         store32(cmds,first,d*16+8) store32(cmds,d*INST_CAP,d*16+12)
         l+=1
      }
      t+=1
   }
   if profile.env_truthy_cached("NY_LOD_TRACE") {
      mut str line="[lod] tree templates "+to_str(used)+" vertices:"
      mut int d=0
      while d<TEMPLATES*LODS { line=line+" "+to_str(int(load32(cmds,d*16))) d+=1 }
      eprint(line)
   }
   if used<=0 { return false }
   if !_upload_host_to_buffer(out,gi,used*V,VERTS*16) { return false }
   if !_upload_host_to_buffer(cmds,gi,32*16,CMDS*16) { return false }
   def ptr flag=zalloc(16)
   if !flag { return false }
   defer { free(flag) }
   store32_f32(flag,1.0,0)
   _upload_host_to_buffer(flag,gi,16,FLAG*16)
}
