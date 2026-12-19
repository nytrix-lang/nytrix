;; Bounded APNG frame decoding. Reuse PNG's checked pixel decoder for each
;; frame's IDAT stream, then composite straight-alpha RGBA on the canvas.
module core.math.parse.img.apng(is_animation, decode_frames)
use core
use core.checksum as csum
use core.math.parse.img.png as png
use core.os.atomic as atom

fn _u32(str data, int p) int {
   (load8(data,p)<<24) | (load8(data,p+1)<<16) | (load8(data,p+2)<<8) | load8(data,p+3)
}

fn _u16(str data, int p) int { (load8(data,p)<<8) | load8(data,p+1) }

fn _put32(any data, int p, int value) {
   store8(data,(value>>24)&255,p)
   store8(data,(value>>16)&255,p+1)
   store8(data,(value>>8)&255,p+2)
   store8(data,value&255,p+3)
}

fn _tag(str data, int p, str kind) bool {
   memcmp(ptr_add(data,p+4),kind,4)==0
}

fn _signature(str data) bool {
   data.len>=33 && memcmp(data,"\x89PNG\r\n\x1a\n",8)==0 &&
      _u32(data,8)==13 && _tag(data,8,"IHDR")
}

fn is_animation(str data) bool {
   if !_signature(data) { return false }
   mut p=33
   while p+12<=data.len {
      def n=_u32(data,p)
      if n<0 || n>data.len-p-12 { return false }
      if _tag(data,p,"acTL") { return true }
      if _tag(data,p,"IDAT") || _tag(data,p,"IEND") { return false }
      p+=n+12
   }
   false
}

fn _write_crc(any out, int p, int n) {
   _put32(out,p+8+n,csum.crc32(out,p+4,n+4))
}

fn _decode_rect(str data, list prefix, dict frame, ptr stop) any {
   def ranges=frame.get("ranges",[])
   if ranges.len==0 { return 0 }
   mut size=45
   for row in prefix { size+=int(row[1]) }
   for row in ranges { size+=int(row[1])+12 }
   ;; Prefix and frame payloads are disjoint ranges of the input.
   if size>data.len+45 { return 0 }
   def raw=malloc(size+32)
   if !raw { return 0 }
   def out=init_str(raw,size)
   if !out { free(raw) return 0 }
   defer { free(out) }
   memcpy(out,data,33)
   _put32(out,16,int(frame["w"]))
   _put32(out,20,int(frame["h"]))
   _write_crc(out,8,13)
   mut p=33
   for row in prefix {
      def n=int(row[1])
      memcpy(ptr_add(out,p),ptr_add(data,int(row[0])),n)
      p+=n
   }
   for row in ranges {
      if stop && atom.atomic_load(stop)!=0 { return 0 }
      def n=int(row[1])
      _put32(out,p,n)
      memcpy(ptr_add(out,p+4),"IDAT",4)
      if n>0 { memcpy(ptr_add(out,p+8),ptr_add(data,int(row[0])),n) }
      _write_crc(out,p,n)
      p+=n+12
   }
   _put32(out,p,0)
   memcpy(ptr_add(out,p+4),"IEND",4)
   _write_crc(out,p,0)
   png.decode(out,stop)
}

fn _over(str canvas, int dst, str pixels, int src, bool replace) {
   def sa=int(load8(pixels,src+3))
   if replace || sa==255 {
      store32(canvas,load32(pixels,src),dst)
      return
   }
   if sa==0 { return }
   def da=int(load8(canvas,dst+3))
   def under=da*(255-sa)
   def alpha=sa*255+under
   for k in range(3) {
      def c=(int(load8(pixels,src+k))*sa*255+int(load8(canvas,dst+k))*under+alpha/2)/alpha
      store8(canvas,c,dst+k)
   }
   store8(canvas,(alpha+127)/255,dst+3)
}

fn _compose(str data, list prefix, list controls, int w, int h, int loops, ptr stop) any {
   def n=w*h*4
   def raw=zalloc(n+32)
   if !raw { return 0 }
   def canvas=init_str(raw,n)
   if !canvas { free(raw) return 0 }
   mut frames=[]
   mut success=false
   defer {
      free(canvas)
      if !success {
         for frame in frames { free(frame["data"]) }
      }
   }
   mut timestamp=0
   for ctl in controls {
      if stop && atom.atomic_load(stop)!=0 { return 0 }
      def fw=int(ctl["w"]),fh=int(ctl["h"]),x=int(ctl["x"]),y=int(ctl["y"])
      def image=_decode_rect(data,prefix,ctl,stop)
      if !is_dict(image) || image.get("data","").len!=fw*fh*4 { return 0 }
      def pixels=image["data"]
      def dispose=int(ctl["dispose"]),replace=int(ctl["blend"])==0
      def saved=dispose==2 ? malloc(n+32) : 0
      if dispose==2 && !saved { free(pixels) return 0 }
      if saved { memcpy(saved,canvas,n) }
      mut yy=0
      while yy<fh {
         if stop && atom.atomic_load(stop)!=0 {
            if saved { free(saved) }
            free(pixels)
            return 0
         }
         mut xx=0
         while xx<fw {
            _over(canvas,((y+yy)*w+x+xx)*4,pixels,(yy*fw+xx)*4,replace)
            xx+=1
         }
         yy+=1
      }
      free(pixels)
      def copy=malloc(n+32)
      if !copy {
         if saved { free(saved) }
         return 0
      }
      def snapshot=init_str(copy,n)
      if !snapshot {
         if saved { free(saved) }
         free(copy)
         return 0
      }
      memcpy(snapshot,canvas,n)
      def duration=int(ctl["duration"])
      timestamp+=duration
      frames=frames.append({"data":snapshot,"duration":duration,"duration_ns":ctl["duration_ns"],"timestamp":timestamp})
      if saved {
         memcpy(canvas,saved,n)
         free(saved)
      } elif dispose==1 {
         yy=0
         while yy<fh {
            memset(ptr_add(canvas,((y+yy)*w+x)*4),0,fw*4)
            yy+=1
         }
      }
   }
   success=true
   {"frames":frames,"width":w,"height":h,"channels":4,"loop_count":loops,
      "frame_count":frames.len,"duration":timestamp}
}

fn decode_frames(str data, int max_bytes=67108864, int max_frames=256, ptr stop=0) any {
   "Decodes APNG with source/over blend, all disposal operations and millisecond delays. The default PNG image is excluded if it has no fcTL."
   if !_signature(data) || data.len>8388608 { return 0 }
   def w=_u32(data,16),h=_u32(data,20)
   if w<=0 || h<=0 || w>16384 || h>16384 || w>16777216/h { return 0 }
   def bytes=w*h*4
   mut count=0,loops=0,seq=0,p=8,chunks=0
   mut seen_idat=false,idat_ended=false,seen_end=false,seen_plte=false,seen_trns=false
   mut prefix=[],controls=[]
   mut frame={}
   while p+12<=data.len {
      if stop && atom.atomic_load(stop)!=0 { return 0 }
      chunks+=1
      if chunks>8192 { return 0 }
      def n=_u32(data,p),payload=p+8
      if n<0 || n>data.len-p-12 { return 0 }
      if csum.crc32(data,p+4,n+4)!=_u32(data,payload+n) { return 0 }
      def idat=_tag(data,p,"IDAT")
      if seen_idat && !idat { idat_ended=true }
      if _tag(data,p,"IHDR") {
         if p!=8 || n!=13 { return 0 }
      } elif _tag(data,p,"acTL") {
         if count!=0 || seen_idat || n!=8 { return 0 }
         count=_u32(data,payload)
         loops=_u32(data,payload+4)
         if count<=0 || count>max_frames || count>max_bytes/bytes { return 0 }
      } elif _tag(data,p,"fcTL") {
         if count==0 || n!=26 || _u32(data,payload)!=seq { return 0 }
         seq+=1
         if frame.len>0 {
            if frame["ranges"].len==0 { return 0 }
            controls=controls.append(frame)
         }
         if controls.len>=count { return 0 }
         def fw=_u32(data,payload+4),fh=_u32(data,payload+8),x=_u32(data,payload+12),y=_u32(data,payload+16)
         if fw<=0 || fh<=0 || fw>w || fh>h || x>w-fw || y>h-fh { return 0 }
         if !seen_idat && (controls.len!=0 || x!=0 || y!=0 || fw!=w || fh!=h) { return 0 }
         def numerator=_u16(data,payload+20),denominator=_u16(data,payload+22)
         def den=denominator==0 ? 100 : denominator
         def dispose=load8(data,payload+24),blend=load8(data,payload+25)
         if dispose>2 || blend>1 { return 0 }
         frame={"w":fw,"h":fh,"x":x,"y":y,"duration":(1000*numerator+den/2)/den,
            "duration_ns":(1000000000*numerator+den/2)/den,
            "dispose":dispose,"blend":blend,"idat":!seen_idat,"ranges":[]}
      } elif idat {
         if idat_ended { return 0 }
         seen_idat=true
         if frame.len>0 {
            if !frame["idat"] { return 0 }
            frame["ranges"]=frame["ranges"].append([payload,n])
         }
      } elif _tag(data,p,"fdAT") {
         if !seen_idat || frame.len==0 || frame["idat"] || n<4 || _u32(data,payload)!=seq { return 0 }
         seq+=1
         frame["ranges"]=frame["ranges"].append([payload+4,n-4])
      } elif _tag(data,p,"PLTE") {
         if seen_idat || seen_plte || seen_trns || n<3 || n>768 || n%3!=0 { return 0 }
         seen_plte=true
         prefix=prefix.append([p,n+12])
      } elif _tag(data,p,"tRNS") {
         if seen_idat || seen_trns || n<1 || n>256 { return 0 }
         seen_trns=true
         prefix=prefix.append([p,n+12])
      } elif _tag(data,p,"IEND") {
         if n!=0 || p+12!=data.len || !seen_idat { return 0 }
         seen_end=true
         break
      } elif (load8(data,p+4)&32)==0 { return 0 }
      p+=n+12
   }
   if !seen_end || frame.len==0 || frame["ranges"].len==0 || count!=controls.len+1 { return 0 }
   controls=controls.append(frame)
   _compose(data,prefix,controls,w,h,loops,stop)
}
