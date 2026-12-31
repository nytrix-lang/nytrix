;; The film and the language share the same editable artwork.
;; A boot-style ASCII pixel-art reveal settles into the crisp centered mark.
module core.os.render.viewer.film.mark(FRAMES, logo_asset, mark_card, shot, render)
use core
use core.os (file_read)
use core.str (str_replace,to_hex,str_slice)
use core.math.parse.img.png as png
use core.os.render.viewer.film.presentation as a

def int FRAMES=120
def str ASCII=".:+=*#@"
def str ASCII_FACE="ProFontWindows, JetBrainsMono Nerd Font, monospace"
mut str ascii_cache=""

fn logo_asset() str {
   "Read the canonical mark and give the nested SVG a one-unit-per-viewBox-unit coordinate system."
   def result=file_read("etc/assets/images/logo.svg")
   assert(is_ok(result),"read mark svg")
   def asset=unwrap(result)
   str_replace(str_replace(asset,"width=\"100%\" height=\"100%\"","width=\"100\" height=\"100\"")," href="," xlink:href=")
}

fn mark_card(str logo,f64 alpha,f64 grow) str {
   def f64 base=540.0
   def f64 size=base*grow
   def f64 scale=size/100.0
   def str mark=a.group(a.group(logo,-50.0,-50.0),720.0,360.0,scale,0.0,1.0)
   a.group(mark,0.0,0.0,1.0,0.0,alpha)
}

fn _mark_pixel(ptr source,int n,int x,int y) list {
   if x<0 { x=0 } elif x>=n { x=n-1 }
   if y<0 { y=0 } elif y>=n { y=n-1 }
   def int rgba=load32(source,(y*n+x)*4)
   def int alpha=(rgba>>24)&255
   [(rgba&255)*alpha/255,((rgba>>8)&255)*alpha/255,((rgba>>16)&255)*alpha/255]
}

fn _cell_color(ptr source,int n,int col,int row,int cols,int rows) list {
   def f64 cw=1.0/float(cols),ch=1.0/float(rows)
   def f64 x0=float(col)*cw,y0=float(row)*ch
   def int xa=int((x0+cw*0.25)*float(n)),xb=int((x0+cw*0.75)*float(n))
   def int ya=int((y0+ch*0.25)*float(n)),yb=int((y0+ch*0.75)*float(n))
   def p0=_mark_pixel(source,n,xa,ya),p1=_mark_pixel(source,n,xb,ya)
   def p2=_mark_pixel(source,n,xa,yb),p3=_mark_pixel(source,n,xb,yb)
   [(int(p0[0])+int(p1[0])+int(p2[0])+int(p3[0]))/4,
      (int(p0[1])+int(p1[1])+int(p2[1])+int(p3[1]))/4,
      (int(p0[2])+int(p1[2])+int(p2[2])+int(p3[2]))/4]
}

;; Build the same typographic logo grid as the startup screen from the
;; canonical PNG: four samples per cell, density from luminance, color
;; shifted towards the same violet as the slash.
fn ascii_mark() str {
   if ascii_cache.len>0 { return ascii_cache }
   def raw=file_read("etc/assets/images/logo.png")
   assert(is_ok(raw),"read mark logo")
   def im=png.decode(unwrap(raw))
   assert(is_dict(im),"decode mark logo")
   def int n=int(im.get("width",0))
   assert(n>=16 && n==int(im.get("height",0)),"square mark logo")
   def ptr source=__ffi_untag_ptr(im.get("data",0))
   def int cols=30,rows=30
   def f64 pitch=500.0/float(cols)
   mut str out="<g font-family='"+ASCII_FACE+"' font-size='19' font-weight='600' text-anchor='middle'>"
   for row in range(rows) {
      for col in range(cols) {
         def c=_cell_color(source,n,col,row,cols,rows)
         def int r=int(c[0]),g=int(c[1]),b=int(c[2])
         def int peak=max(r,max(g,b))
         if peak>=25 {
            def int lum=(r*54+g*183+b*19)/256
            def int idx=min(ASCII.len-1,max(0,lum*(ASCII.len-1)/255))
            def str ch=str_slice(ASCII,idx,idx+1)
            def int rr=min(255,(r*220+167*35)/255)
            def int gg=min(255,(g*220+145*35)/255)
            def int bb=min(255,(b*220+255*35)/255)
            def f64 x=(float(col)+0.5)*pitch
            def f64 y=(float(row)+0.5)*pitch+5.6
            out+="<text x='"+to_str(x)+"' y='"+to_str(y)+"' fill='#"+to_hex(rr,2)+to_hex(gg,2)+to_hex(bb,2)+"'>"+ch+"</text>"
         }
      }
   }
   ascii_cache=out+"</g>"
   ascii_cache
}

fn shot(str logo,f64 clock) str {
   ;; Work in local 500-unit logo coordinates. Both reveals follow the
   ;; slope of the artwork. Disjoint clips keep the glyphs off the vector.
   def f64 draw=a.ease("out",clock/0.43)
   def f64 spread=a.ease("smooth",(clock-0.18)/0.67)
   def f64 fill=a.ease("smooth",(clock-0.56)/0.89)
   def f64 leave=a.ease("smooth",(clock-3.40)/0.56)
   def f64 size=1.03+0.05*a.ease("out",clock/1.76)
   def f64 reach=329.0*spread
   def f64 edge=329.0*fill
   mut str body=""
   if spread>0.0 && fill<1.0 {
      ;; Local diagonal coordinate d = x + 7y/8 - 468.75.
      def f64 lo=468.75-reach,li=468.75-edge,ri=468.75+edge,hi=468.75+reach
      body+="<defs><clipPath id='cells'><path d='M"+to_str(lo)+" 0h"+to_str(li-lo)+"l-437.5 500h-"+to_str(li-lo)+"Z M"+to_str(ri)+" 0h"+to_str(hi-ri)+"l-437.5 500h-"+to_str(hi-ri)+"Z'/></clipPath></defs>"
      body+="<g clip-path='url(#cells)'>"+ascii_mark()+"</g>"
   }
   if fill>0.0 {
      def f64 radius=edge*(1.0-leave)
      body+="<defs><clipPath id='resolve'><path d='M"+to_str(468.75-radius)+" 0h"+to_str(2.0*radius)+"l-437.5 500h-"+to_str(2.0*radius)+"Z'/></clipPath></defs>"
      body+="<g clip-path='url(#resolve)'>"+a.group(logo,0,0,5.0)+"</g>"
   }
   if draw>0.0 && clock<0.92 {
      def f64 w=2.2+6.0*a.ease("there_back",clock/0.92)
      body+=a.group(a.trace([[135.0,381.43],[365.0,118.57]],draw,"#a38aff",w),0,0,1,0,1.0-a.ease("smooth",(clock-0.46)/0.46))
   }
   a.frame(a.group(a.group(body,-250,-250),720,360,size),1440,720,"#000000")
}

fn render(str dir) int {
   a.frames_dir(dir)
   def str logo=logo_asset()
   for i in range(FRAMES) { _=a.write_frame(dir,i,shot(logo,float(i)/30.0)) }
   FRAMES
}

#main {
   def str dir=a.slide_dir("mark")
   print("mark",render(dir),dir)
}
