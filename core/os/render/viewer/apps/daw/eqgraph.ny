;; Display the same cascaded peaking filters compiled by the audio engine.
;; Dynamic EQ is signal-dependent; the plotted maximum is explicitly labeled.
module core.os.render.viewer.apps.daw.eqgraph(draw)
use core
use core.math (max,min,pow,log10)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.graph as graph
use core.os.sound.daw.equalizer as eq

fn draw(dict s,str id,list bands,bool dynamic=false) {
   if !eq.valid(bands) { return }
   def f64 scale=gui.scale()
   ;; All Studio paths currently compile the engine at 48 kHz.
   def int rate=int(s.get("driver",{}).get("rate",48000))
   def int hz=rate==44100 || rate==96000 ? rate : 48000
   def str key=to_str([bands,hz])
   def str cache="eq_curve:"+id
   if s.get(cache+"_key","")!=key {
      mut list values=[]
      mut f64 magnitude=0.0
      for i in range(129) {
         def f64 f=20.0*pow(1000.0,float(i)/128.0)
         def f64 db=eq.response(bands,hz,f)
         values=values.append(db)
         magnitude=max(magnitude,abs(db))
      }
      s[cache]=values
      s[cache+"_range"]=max(12.0,6.0*float(int(magnitude/6.0)+1))
      s[cache+"_key"]=key
   }
   gui.text_colored(dynamic ? "EQ · full-engagement response" : "EQ · frequency response","text_dim")
   gui.spacer_px(150.0*scale)
   def list rect=gui.last_item_rect()
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<78.0*scale { return }
   graph.panel(rect,gui.theme_color("surface"),5.0*scale)
   def f64 px=x+32.0*scale,py=y+9.0*scale,pw=max(1.0,w-42.0*scale),ph=h-32.0*scale
   def f64 span=float(s[cache+"_range"])
   def list plot=[px,py,pw,ph]
   def f64 zero=py+ph*0.5
   def int dim=gui.theme_color_u32("text_dim")
   def int grid=gui.theme_color_u32("text_dim",0.15)
   def int ink=gui.theme_color_u32("accent")
   def int shade=gui.theme_color_u32("accent",0.18)
   def int clear=shade&0xffffff
   for row in range(5) {
      def f64 yy=py+ph*float(row)*0.25
      gui.paint_rect(px,yy,pw,1.0,row==2 ? gui.theme_color_u32("text_dim",0.5) : grid)
      gui.paint_text(x+4.0*scale,min(y+h-29.0*scale,max(y+1.0,yy-7.0*scale)),to_str(int(span*(1.0-float(row)*0.5))),dim,true)
   }
   for f in [20.0,50.0,100.0,200.0,500.0,1000.0,2000.0,5000.0,10000.0,20000.0] {
      def f64 xx=px+pw*log10(float(f)/20.0)/3.0
      gui.paint_rect(xx,py,1.0,ph,grid)
   }
   mut list coords=[],tri=[]
   def list values=s[cache]
   for i in range(values.len) {
      def f64 xx=px+pw*float(i)/128.0
      def f64 yy=zero-ph*0.5*float(values[i])/span
      if i>0 {
         def list a=coords[i-1]
         def f64 ax=float(a[0]),ay=float(a[1])
         tri=tri.append(ax).append(zero).append(clear).append(ax).append(ay).append(shade).append(xx).append(yy).append(shade)
         tri=tri.append(ax).append(zero).append(clear).append(xx).append(yy).append(shade).append(xx).append(zero).append(clear)
      }
      coords=coords.append([xx,yy])
   }
   graph.begin_clip(plot)
   _=gui.paint_triangles(tri)
   graph.stroke(coords,ink,1.8*scale)
   graph.end_clip()
   gui.paint_text(px,py+ph+4.0*scale,"20",dim,true)
   if pw>=150.0*scale {
      gui.paint_text(px+pw*log10(50.0)/3.0-6.0*scale,py+ph+4.0*scale,"1k",dim,true)
   }
   gui.paint_text(px+pw-23.0*scale,py+ph+4.0*scale,"20k",dim,true)
}
