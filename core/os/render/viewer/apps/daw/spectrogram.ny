;; Master FFT history. All drawing and storage live on the display thread.
module core.os.render.viewer.apps.daw.spectrogram(push,draw,reset,close)
use core
use core.math (pow,min,max)
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui

;; Three device blocks per column, 192 columns = 6.144 s at 48 kHz.
def int COLS=192
def int ROWS=64
def int BYTES=49152

fn _color(int level) int {
   def stops=[[10,13,23],[37,32,93],[60,91,178],[24,190,192],[172,230,141],[255,195,81],[255,98,65]]
   def int i=level*6/256,t=level*6-i*256
   mut int ink=0xff000000
   for c in range(3) {
      def int channel=(int(stops[i][c])*(256-t)+int(stops[i+1][c])*t)/256
      ink=ink|(channel<<(8*c))
   }
   ink
}

fn _create() dict {
   def ptr pixels=malloc(2*BYTES)
   if !pixels { return {} }
   mut list palette=[],bands=[]
   for i in range(256) { palette=palette.append(_color(i)) }
   for i in range(ROWS) { bands=bands.append(int(pow(256.0,float(i)/float(ROWS)))) }
   bands=bands.append(256)
   {"pixels":pixels,"tex":-1,"last":-1,"palette":palette,"bands":bands,"peak":zalloc(ROWS),"dirty":false}
}

fn close(dict s) {
   def hist=s.get("spectrogram",{})
   if hist.len==0 { return }
   if int(hist["tex"])>=0 { _=gfx.texture_destroy(int(hist["tex"])) }
   free(hist["pixels"]) free(hist["peak"])
   s["spectrogram"]={}
}

fn reset(dict s) {
   def hist=s.get("spectrogram",{})
   if hist.len>0 { hist["last"]= -1 hist["dirty"]=false }
}

fn push(dict s,list bins,int block) {
   "Keep the loudest sample per log band and 32 ms interval. DC is excluded."
   if bins.len<256 || block<1 || s.get("spectrum_hold",false) { return }
   if s.get("spectrogram",{}).len==0 { s["spectrogram"]=_create() }
   def hist=s["spectrogram"]
   if hist.len==0 { return }
   def ptr pixels=hist["pixels"],peak=hist["peak"]
   if !peak { close(s) return }
   def int slot=(block-1)/3,last=hist["last"],column=slot%COLS
   def palette=hist["palette"],bands=hist["bands"]
   if last<0 || slot<last || slot-last>=COLS {
      mut int n=0
      while n<BYTES { store32(pixels,palette[0],n) n+=4 }
   } elif slot>last+1 {
      ;; No audio was observed in the intervening intervals.
      for t in range(last+1,slot) {
         for row in range(ROWS) { store32(pixels,palette[0],4*(row*COLS+t%COLS)) }
      }
   }
   if last!=slot { memset(peak,0,ROWS) }
   mut int i=0
   while i<ROWS {
      mut int j=bands[i],level=load8(peak,i)
      def int end=bands[i+1]>j ? bands[i+1] : j+1
      while j<end {
         def f64 value=float(bins[j])
         if value>0.0 { def int k=value>=1.0 ? 255 : int(value*255.0) if k>level { level=k } }
         j+=1
      }
      store8(peak,level,i)
      store32(pixels,palette[level],4*((ROWS-1-i)*COLS+column))
      i+=1
   }
   hist["last"]=slot hist["dirty"]=true
}

fn _upload(dict hist) int {
   def ptr ring=hist["pixels"],out=ring+BYTES
   def int split=(int(hist["last"])+1)%COLS
   mut int tex=int(hist["tex"])
   if !hist["dirty"] { return tex }
   ;; Unwrap with at most two short copies per row, one texture upload.
   for i in range(ROWS) {
      def int row=4*i*COLS,head=4*split,tail=4*COLS-head
      memcpy(out+row,ring+row+head,tail)
      if head>0 { memcpy(out+row+tail,ring+row,head) }
   }
   if tex<0 { tex=gfx.texture_create_rgba(COLS,ROWS,out,37,1,33071,33071,false) hist["tex"]=tex }
   elif !gfx.texture_update_rgba(tex,COLS,ROWS,out) { return -1 }
   hist["dirty"]=false
   tex
}

fn draw(dict s,f64 height) {
   def hist=s.get("spectrogram",{})
   def f64 z=gui.scale(),width=gui.remaining_w()
   def int tex=int(hist.get("last",-1))>=0 ? _upload(hist) : -1
   if tex<0 {
      gui.spacer_px(height)
      def r=gui.last_item_rect()
      gui.paint_text(float(r[0])+4.0*z,float(r[1])+6.0*z,"Waiting for audio",gui.theme_color_u32("text_dim"),true)
      return
   }
   def r=gui.image("fft_history",tex,width,height)
   def f64 x=r[0],y=r[1],w=r[2],h=r[3]
   if w<144.0*z || h<60.0*z { return }
   def int grid=gui.theme_color_u32("text_dim",0.30)
   for i in range(3) {
      def f64 yy=y+h*float(i)/3.0
      gui.paint_rect(x,yy,w,1.0,grid)
      gui.paint_rect(x,yy,40.0*z,15.0*z,0xc0201410)
      gui.paint_text(x+3.0*z,yy,["24k","3.8k","600"][i],0xffebebea,true)
   }
   for i in range(4) {
      def f64 xx=x+w*(1.0-float(i)*2.0/6.144)
      gui.paint_rect(xx-1.0,y,1.0,h,grid)
      def f64 left=i==3 ? x : xx-31.0*z
      gui.paint_rect(left,y+h-16.0*z,31.0*z,16.0*z,0xc0201410)
      gui.paint_text(left+2.0*z,y+h-16.0*z,["0 s","-2","-4","-6"][i],0xffebebea,true)
   }
}
