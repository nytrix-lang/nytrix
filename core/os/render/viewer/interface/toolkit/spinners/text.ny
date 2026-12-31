;; ImSpinner text loaders, port of imspinner_text.h (MIT).
;; Copyright (c) 2021-2022 Dalerank. See the shared ImSpinner MIT notice.
;; Upstream: https://github.com/dalerank/imspinner
;; Pinned revision: 8a4e32433f4bfde358db761aec345823c342121c.
;; Upstream timing, keyframe tables, and geometry are preserved. Coordinates
;; are relative to the cell centre; paint.text uses glyph/run centres rather
;; than ImDrawList::AddText's top-left. Unicode is iterated by codepoint
;; instead of the upstream byte indexing, to avoid splitting UTF-8 glyphs.
;; Glyph metrics and coverage are supplied by shared paint. The context
;; supplies packed ink; it has no separate ImGui style-alpha property.
module core.os.render.viewer.interface.toolkit.spinners.text(render)
use core
use core.math (abs,min,max,clamp,sin,cos)
use core.str as str
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

def f64 PI=3.141592653589793
def f64 TAU=6.283185307179586

fn _rgb(int r,int g,int b) int { r | (g<<8) | (b<<16) | (255<<24) }

fn _font(dict c) f64 { max(0.1,float(c.get("font_size",13.0))) }

;; [font size, measured width, line height]. This is the exact upstream
;; fit rule: shrink only when the complete text exceeds 2 * radius.
fn _fit(dict c,str s) list {
   mut f64 f=_font(c)
   def f64 limit=2.0*float(c["radius"])
   mut list m=sp.measure(c,s,f)
   if float(m[0])>limit && float(m[0])>0.0 {
      f=f*limit/float(m[0])
      m=sp.measure(c,s,f)
   }
   [f,float(m[0]),float(m[1])]
}

fn _width(dict c,str s,f64 f) f64 {
   if s=="" { return 0.0 }
   def list m=sp.measure(c,s,f)
   float(m[0])
}

fn _phase(dict c,dict o,f64 speed) f64 {
   float(c["time"])*sp.num(o,"speed",speed)
}

fn _unit(dict c,dict o,f64 speed) f64 { sp.mod(_phase(c,o,speed),1.0) }

fn _ramp(f64 t,f64 a,f64 b) f64 { clamp((t-a)/(b-a),0.0,1.0) }

fn _triangle(f64 t) f64 { t<0.5 ? t*2.0 : 2.0-t*2.0 }

fn _outcubic(f64 t) f64 {
   def f64 v=t-1.0
   v*v*v+1.0
}

fn _inoutquad(f64 t) f64 {
   t<0.5 ? 2.0*t*t : -1.0+(4.0-2.0*t)*t
}

fn _sign(int i) f64 { (i & 1)!=0 ? -1.0 : 1.0 }

fn _full_clip(dict c,f64 w,f64 h) { sp.clip(c,[-w*0.5,-h*0.5,w,h]) }

;; Convert upstream text substring offsets into centred glyph positions.
;; Each row is [glyph, centre_x, advance]. Do not re-centre a partial run.
fn _glyphs(dict c,list chars,f64 f,f64 w) list {
   mut list out=[]
   mut f64 x=-w*0.5
   for raw in chars {
      def str ch=to_str(raw)
      def list m=sp.measure(c,ch,f)
      def f64 cw=float(m[0])
      out=out.append([ch,x+cw*0.5,cw])
      x+=cw
   }
   out
}

fn _sub(list chars,int start,int stop) str {
   mut str s=""
   mut int i=max(0,start)
   while i<min(stop,chars.len) {
      s=s+to_str(chars[i])
      i+=1
   }
   s
}

fn _palette(int ink) list {
   [ink,_rgb(138,155,15),_rgb(192,41,66),_rgb(0,160,176)]
}

;; Add a whole run within a rectangular sub-region. Use positive-area
;; clips only (at keyframe boundaries an empty interval draws nothing).
fn _slice(dict c,str s,f64 f,int ink,f64 l,f64 top,f64 r,f64 bottom,f64 dx=0.0,f64 dy=0.0,f64 sy=1.0) {
   if r<=l || bottom<=top { return }
   sp.clip(c,[l,top,r-l,bottom-top])
   sp.text(c,dx,dy,s,f,ink,0.0,1.0,sy)
   sp.unclip(c)
}

;; 1. Triangle-wave fade (CSS alternate, full cycle spans two units).
fn _fade(dict c,dict o,str s,list m,int ink) {
   def f64 t=sp.mod(_phase(c,o,1.0),2.0)
   sp.text(c,0.0,0.0,s,float(m[0]),sp.fade(ink,abs(1.0-t)))
}

;; 2. Original per-glyph hue shimmer: nominal text metrics position the
;; glyphs, while fsize independently controls RenderChar's drawing size.
fn _fading(dict c,dict o,str s,int ink) {
   def int stop=str.find(s,"##")
   def str run=stop>=0 ? str.str_slice(s,0,stop) : s
   def list chars=sp.chars(run)
   def int n=chars.len
   if n<=0 { return }
   def f64 nominal=_font(c),f=max(0.1,sp.num(o,"fsize",nominal))
   def list m=sp.measure(c,run,nominal),hsv=sp.rgb_hsv(ink)
   def f64 phase=sp.mod(_phase(c,o,2.8),TAU)
   mut f64 x=-float(m[0])*0.5
   mut int i=0
   for raw in chars {
      def str ch=to_str(raw)
      def list drawn=sp.measure(c,ch,f),advance=sp.measure(c,ch,nominal)
      def f64 u=float(i)/float(n),alpha=clamp(sin(-phase+u*PI*0.5),0.0,1.0)
      def int color=sp.hsv(sp.fract(float(hsv[0])+u),float(hsv[1]),float(hsv[2]),alpha)
      sp.text(c,x+float(drawn[0])*0.5,-float(m[1])*0.5+float(drawn[1])*0.5,ch,f,color)
      x+=float(advance[0])
      i+=1
   }
}

;; 3. Continuous left-to-right underline.
fn _underline(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 thickness=max(0.0,sp.num(o,"thickness",3.0)),t=_unit(c,o,0.5)
   def f64 y=h*0.5+thickness
   sp.text(c,0.0,0.0,s,f,ink)
   if t>0.0 { sp.rect(c,-w*0.5,y,-w*0.5+w*t,y+thickness,ink) }
}

;; 4. Discrete sequential underline dashes; each fills 80% of its cell.
fn _underline_dots(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def int n=sp.count(o,"dashes",6,1,128)
   def f64 thickness=max(0.0,sp.num(o,"thickness",3.0)),t=_unit(c,o,0.5)
   def int shown=min(n,int(t*float(n))+1)
   def f64 period=w/float(n),y=h*0.5+thickness
   sp.text(c,0.0,0.0,s,f,ink)
   mut int i=0
   while i<shown {
      def f64 x=-w*0.5+float(i)*period
      sp.rect(c,x,y,x+period*0.8,y+thickness,ink)
      i+=1
   }
}

;; 5. Typing: tail<=0 types the entire string; stable full-string left edge.
fn _typing(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len,tail=int(sp.num(o,"tail",3.0))
   if n<=0 { return }
   def int ntail=tail<=0 ? n : min(tail,n)
   def int step=min(ntail,int(_unit(c,o,1.0)*float(ntail+1)))
   def int shown=n-ntail+step
   if shown>0 {
      def str sub=_sub(chars,0,shown)
      def f64 f=float(m[0]),sw=_width(c,sub,f)
      sp.text(c,-float(m[1])*0.5+sw*0.5,0.0,sub,f,ink)
   }
}

;; 6. Marquee with a one-character gap between the two wrapping copies.
fn _scroll(dict c,dict o,str s,list m,int ink) {
   def int n=sp.chars(s).len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 wrap=w+w/float(n),shift=_unit(c,o,0.5)*wrap
   _full_clip(c,w,h)
   sp.text(c,-shift,0.0,s,f,ink)
   sp.text(c,wrap-shift,0.0,s,f,ink)
   sp.unclip(c)
}

;; 7. Cumulative color fill or one-character moving highlight.
fn _color_fill(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1])
   def int step=min(n,int(_unit(c,o,0.5)*float(n+1)))
   def int bg=sp.ink(o,"bg",int(c["bg"])),mode=int(sp.num(o,"mode",0.0))
   if mode==0 {
      def str a=_sub(chars,0,step),b=_sub(chars,step,n)
      def f64 wa=_width(c,a,f),wb=_width(c,b,f)
      if a!="" { sp.text(c,-w*0.5+wa*0.5,0.0,a,f,ink) }
      if b!="" { sp.text(c,-w*0.5+wa+wb*0.5,0.0,b,f,bg) }
   } else {
      sp.text(c,0.0,0.0,s,f,bg)
      if step<n {
         def str pre=_sub(chars,0,step),ch=to_str(chars[step])
         def f64 x=-w*0.5+_width(c,pre,f)+_width(c,ch,f)*0.5
         sp.text(c,x,0.0,ch,f,ink)
      }
   }
}

;; 8. Four eased horizontal color transitions, with a wrap copy in base ink.
fn _scroll_colors(dict c,dict o,str s,list m,int ink) {
   def int n=sp.chars(s).len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 wrap=w+w/float(n),t=_unit(c,o,0.2)*4.0
   def int seg=min(3,int(t))
   def f64 shift=(float(seg)+_outcubic(t-float(seg)))*wrap
   def list pal=_palette(ink)
   _full_clip(c,w,h)
   mut int i=0
   while i<5 {
      sp.text(c,float(i)*wrap-shift,0.0,s,f,int(pal[i%4]))
      i+=1
   }
   sp.unclip(c)
}

;; 9. Pixel-accurate color wipe across a stationary run.
fn _color_cycle(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 t=_unit(c,o,0.2)*4.0
   def int seg=min(3,int(t))
   def list pal=_palette(ink)
   def f64 bx=-w*0.5+(1.0-_outcubic(t-float(seg)))*w
   _slice(c,s,f,int(pal[seg]),-w*0.5,-h*0.5,bx,h*0.5)
   _slice(c,s,f,int(pal[(seg+1)%4]),bx,-h*0.5,w*0.5,h*0.5)
}

;; 10. Neighboring letters bob vertically in antiphase.
fn _bounce(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 osc=sin(_phase(c,o,1.0)*TAU),amp=h*0.25
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      sp.text(c,float(g[1]),_sign(i)*amp*osc,to_str(g[0]),f,ink)
      i+=1
   }
}

;; 11. Opposite-moving top and bottom halves, optionally staggered.
fn _split(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,1.0)
   def int mode=int(sp.num(o,"mode",0.0))
   def f64 span=mode==0 ? 0.5 : 0.25
   def f64 delay=mode==0 ? 0.0 : 0.5
   def f64 st=_inoutquad(min(1.0,t/span))*w
   def f64 sb=_inoutquad(min(1.0,sp.mod(t+delay,1.0)/span))*w
   sp.clip(c,[-w*0.5,-h*0.5,w,h*0.5])
   sp.text(c,st,0.0,s,f,ink)
   sp.text(c,st-w,0.0,s,f,ink)
   sp.unclip(c)
   sp.clip(c,[-w*0.5,0.0,w,h*0.5])
   sp.text(c,-sb,0.0,s,f,ink)
   sp.text(c,w-sb,0.0,s,f,ink)
   sp.unclip(c)
}

;; 12. Fill underline for 80% of cycle, then retract while text wraps.
fn _underline_scroll(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 t=_unit(c,o,0.66),thickness=max(0.0,sp.num(o,"thickness",3.0))
   def f64 retract=t<0.8 ? 0.0 : (t-0.8)/0.2
   def f64 bar=t<0.8 ? t/0.8 : 1.0-retract
   def f64 shift=retract*w,y=h*0.5+thickness
   _full_clip(c,w,h)
   sp.text(c,-shift,0.0,s,f,ink)
   sp.text(c,w-shift,0.0,s,f,ink)
   sp.unclip(c)
   if bar>0.0 { sp.rect(c,-w*0.5,y,-w*0.5+w*bar,y+thickness,ink) }
}

;; 13. Opposite vertical rolls, one line-height, 80% travel and 20% hold.
fn _roll(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 roll=min(1.0,_unit(c,o,1.0)/0.8)
   _full_clip(c,w,h)
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      def f64 sign=_sign(i),x=float(g[1])
      sp.text(c,x,sign*roll*h,to_str(g[0]),f,ink)
      sp.text(c,x,sign*(roll-1.0)*h,to_str(g[0]),f,ink)
      i+=1
   }
   sp.unclip(c)
}

;; 14. Original 5 x 10 per-letter color table, linearly interpolated.
fn _colorful(dict c,dict o,str s,list m,int ink) {
   def list pal=[ink,_rgb(255,0,0),_rgb(0,128,0),_rgb(255,165,0),_rgb(255,255,0),
      _rgb(173,216,230),_rgb(128,128,128),_rgb(255,165,22),_rgb(99,255,244),_rgb(233,69,233)]
   def list keys=[
      [0,0,0,0,0,0,0,0,0,0],
      [0,0,1,0,7,8,0,0,2,0],
      [0,0,1,9,0,2,3,0,2,0],
      [0,5,0,9,0,2,0,4,7,1],
      [0,5,4,8,7,1,0,6,8,0]]
   def f64 f=float(m[0]),w=float(m[1]),t=_unit(c,o,0.5)*5.0
   def int seg=min(4,int(t))
   def list ka=keys[seg],kb=keys[(seg+1)%5]
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      mut int color=ink
      if i<10 { color=sp.mix(int(pal[int(ka[i])]),int(pal[int(kb[i])]),t-float(seg)) }
      sp.text(c,float(g[1]),0.0,to_str(g[0]),f,color)
      i+=1
   }
}

;; 15. Sequential vertical drop-in, reverse-order drop-out.
fn _cascade(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.5)
   def f64 step=0.4/float(n)
   _full_clip(c,w,h)
   mut int i=0
   for raw in _glyphs(c,chars,f,w) {
      def list g=raw
      def f64 in_s=float(i)*step,out_s=0.6+float(n-1-i)*step
      def f64 y=h*(_ramp(t,in_s,in_s+step)-1.0+_ramp(t,out_s,out_s+step))
      sp.text(c,float(g[1]),y,to_str(g[0]),f,ink)
      i+=1
   }
   sp.unclip(c)
}

;; 16. Sequential horizontal conveyor, exits left in the same order.
fn _conveyor(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.33)
   def f64 step=0.4/float(n)
   _full_clip(c,w,h)
   mut int i=0
   for raw in _glyphs(c,chars,f,w) {
      def list g=raw
      def f64 in_s=float(i)*step,out_s=0.6+float(i)*step
      def f64 dx=w*(1.0-_ramp(t,in_s,in_s+step)-_ramp(t,out_s,out_s+step))
      sp.text(c,float(g[1])+dx,0.0,to_str(g[0]),f,ink)
      i+=1
   }
   sp.unclip(c)
}

;; 17. Sequential alpha reveal, then sequential fade-out without movement.
fn _reveal(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),t=_unit(c,o,0.5)
   def f64 step=0.4/float(n)
   mut int i=0
   for raw in _glyphs(c,chars,f,w) {
      def list g=raw
      def f64 in_s=float(i)*step,out_s=0.6+float(i)*step
      def f64 a=_ramp(t,in_s,in_s+step)-_ramp(t,out_s,out_s+step)
      sp.text(c,float(g[1]),0.0,to_str(g[0]),f,sp.fade(ink,a))
      i+=1
   }
}

;; 18. Cyclic travelling triangular letter hop.
fn _wave(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.5)
   def f64 hw=1.0/float(n+1),amp=h*0.35
   mut int i=0
   for raw in _glyphs(c,chars,f,w) {
      def list g=raw
      def f64 d=abs(t-float(i+1)*hw)
      def f64 hop=max(0.0,1.0-min(d,1.0-d)/hw)*amp
      sp.text(c,float(g[1]),-hop,to_str(g[0]),f,ink)
      i+=1
   }
}

;; 19. Growing solid bar with inverted text inside the filled area.
fn _sweep(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 l=-w*0.5,top=-h*0.5,b=l+w*_unit(c,o,0.5)
   def int bg=sp.ink(o,"bg",int(c["bg"]))
   if b>l { sp.rect(c,l,top,b,h*0.5,ink) }
   _slice(c,s,f,bg,l,top,b,h*0.5)
   _slice(c,s,f,ink,b,top,w*0.5,h*0.5)
}

;; 20. Inverting vertical shine band, 28% of the text width.
fn _shine(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.5)
   def f64 l=-w*0.5,top=-h*0.5,halfw=w*0.14
   def f64 bc=l-halfw+t*(w+2.0*halfw)
   def f64 x0=max(l,bc-halfw),x1=min(w*0.5,bc+halfw)
   def int bg=sp.ink(o,"bg",int(c["bg"]))
   _slice(c,s,f,ink,l,top,w*0.5,h*0.5)
   if x1>x0 {
      sp.rect(c,x0,top,x1,h*0.5,ink)
      _slice(c,s,f,bg,x0,top,x1,h*0.5)
   }
}

;; 21. Seamless scrolling word plus a full-width counter-moving inversion band.
fn _scroll_sweep(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.5)
   def f64 shift=t*w,bl=w*0.5-t*2.0*w
   def f64 x0=max(-w*0.5,bl),x1=min(w*0.5,bl+w)
   def int bg=sp.ink(o,"bg",int(c["bg"]))
   _full_clip(c,w,h)
   sp.text(c,-shift,0.0,s,f,ink)
   sp.text(c,w-shift,0.0,s,f,ink)
   sp.unclip(c)
   if x1>x0 {
      sp.rect(c,x0,-h*0.5,x1,h*0.5,ink)
      sp.clip(c,[x0,-h*0.5,x1-x0,h])
      sp.text(c,-shift,0.0,s,f,bg)
      sp.text(c,w-shift,0.0,s,f,bg)
      sp.unclip(c)
   }
}

;; 22. Ping-pong radial spotlight approximated per glyph, as upstream.
fn _spotlight(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2])
   def f64 bx=-w*0.5+_triangle(_unit(c,o,0.5))*w,r=max(0.001,h*0.8)
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      def f64 x=float(g[1]),b=clamp(1.0-abs(x-bx)/r,0.0,1.0)
      sp.text(c,x,0.0,to_str(g[0]),f,sp.fade(ink,0.2+0.8*b))
   }
}

;; 23. Eight authored jitter offsets; mode 0 snaps, mode 1 interpolates.
fn _shake(dict c,dict o,str s,list m,int ink) {
   def list offsets=[[10.0,0.0],[4.0,-4.0],[2.0,8.0],[12.0,-6.0],
      [0.0,12.0],[-8.0,-4.0],[-12.0,6.0],[6.0,0.0]]
   def f64 f=float(m[0]),k=f/30.0,t=_unit(c,o,1.0)*8.0
   def int seg=min(7,int(t))
   def list cur=offsets[seg],nxt=offsets[(seg+1)%8]
   mut f64 x=float(cur[0]),y=float(cur[1])
   if int(sp.num(o,"mode",0.0))!=0 {
      x=sp.lerp(x,float(nxt[0]),t-float(seg))
      y=sp.lerp(y,float(nxt[1]),t-float(seg))
   }
   sp.text(c,x*k,y*k,s,f,ink)
}

;; 24. Flat X and Y flip followed by negative scale; no invented perspective.
fn _flip(dict c,dict o,str s,list m,int ink) {
   def f64 t=_unit(c,o,0.5),ax=_ramp(t,0.10,0.30)*PI,ay=_ramp(t,0.36,0.63)*PI
   def f64 scale=1.0-2.0*_ramp(t,0.69,0.90)
   sp.text(c,0.0,0.0,s,float(m[0]),ink,0.0,cos(ay)*scale,cos(ax)*scale)
}

;; 25. Independently rotating two substrings, delayed by half a cycle.
fn _spin(dict c,dict o,str s,list m,int ink) {
   def list chars=sp.chars(s)
   def int n=chars.len,half=int(n/2)
   def str a=_sub(chars,0,half),b=_sub(chars,half,n)
   def f64 f=float(m[0]),w=float(m[1]),t=_unit(c,o,0.5)
   def f64 wa=_width(c,a,f),wb=_width(c,b,f)
   def f64 aa=TAU*min(1.0,t/0.5),ab=TAU*min(1.0,sp.mod(t+0.5,1.0)/0.5)
   if a!="" { sp.text(c,-w*0.5+wa*0.5,0.0,a,f,ink,aa) }
   if b!="" { sp.text(c,-w*0.5+wa+wb*0.5,0.0,b,f,ink,ab) }
}

;; 26. Z rotation, then Y and X flips. Mode 1 supplies the exact Z/Y/X
;; perspective transform to the shared text vertex renderer.
fn _tumble(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),t=_unit(c,o,0.5)
   def f64 rz=_ramp(t,0.10,0.30)*PI,ay=_ramp(t,0.36,0.63)*PI,ax=_ramp(t,0.69,0.90)*PI
   if int(sp.num(o,"mode",0.0))==0 {
      sp.text(c,0.0,0.0,s,f,ink,rz,cos(ay),cos(ax))
   } else {
      sp.text(c,0.0,0.0,s,f,ink,0.0,1.0,1.0,[0.0,0.0],[rz,ay,ax,f*10.0])
   }
}

;; 27. Alternating letters rotate in opposite directions around whole-run pivot.
fn _swirl(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),angle=TAU*min(1.0,_unit(c,o,0.5)/0.8)
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      sp.text(c,float(g[1]),0.0,to_str(g[0]),f,ink,_sign(i)*angle,1.0,1.0,[0.0,0.0])
      i+=1
   }
}

;; 28. Vertical continuous roll, odd columns half a cycle behind even columns.
fn _roll_wave(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),t=_unit(c,o,0.5)
   _full_clip(c,w,h)
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      def f64 x=float(g[1]),phase=(i & 1)!=0 ? sp.mod(t+0.5,1.0) : t
      def f64 y=phase*h
      sp.text(c,x,y,to_str(g[0]),f,ink)
      sp.text(c,x,y-h,to_str(g[0]),f,ink)
      i+=1
   }
   sp.unclip(c)
}

;; 29. Per-letter two-frequency continuous vibration.
fn _vibrate(dict c,dict o,str s,list m,int ink) {
   def f64 f=float(m[0]),w=float(m[1]),a=_phase(c,o,1.0),amp=f*0.12
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      def f64 ox=amp*sin(a*38.0+float(i)*1.7),oy=amp*sin(a*47.0+float(i)*2.9)
      sp.text(c,float(g[1])+ox,oy,to_str(g[0]),f,ink)
      i+=1
   }
}

;; 30. Three fixed RGB channels with the original independent offset phases.
fn _glitch(dict c,dict o,str s,list m) {
   def f64 f=float(m[0]),a=_phase(c,o,1.0),amp=f*0.06
   sp.text(c,amp*sin(a*55.0),amp*0.6*sin(a*61.0+1.0),s,f,_rgb(255,0,0))
   sp.text(c,amp*sin(a*55.0+2.1),amp*0.6*sin(a*61.0+3.2),s,f,_rgb(0,255,0))
   sp.text(c,amp*sin(a*55.0+4.2),amp*0.6*sin(a*61.0+5.3),s,f,_rgb(0,0,255))
}

;; 31. Upstream blur schedule and four offset halos (not real font blur).
fn _blur(dict c,dict o,str s,list m,int ink) {
   def list pulses=[[3,0.20,9.0],[7,0.25,7.0],[5,0.30,9.0],[9,0.35,7.0],[0,0.40,5.0],
      [5,0.45,7.0],[4,0.50,5.0],[6,0.55,8.0],[8,0.60,5.0],[1,0.65,7.0],[2,0.70,9.0]]
   def f64 f=float(m[0]),w=float(m[1]),k=f/30.0,t=_unit(c,o,1.0)
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      def str ch=to_str(g[0])
      def f64 x=float(g[1])
      mut f64 bl=0.0
      for rawp in pulses {
         def list p=rawp
         if int(p[0])==i {
            def f64 d=abs(t-float(p[1]))
            if d<0.05 { bl=max(bl,(1.0-d/0.05)*float(p[2])) }
         }
      }
      if bl>0.05 {
         def f64 r=bl*0.4*k
         def int halo=sp.fade(ink,0.30)
         sp.text(c,x+r,0.0,ch,f,halo)
         sp.text(c,x-r,0.0,ch,f,halo)
         sp.text(c,x,r,ch,f,halo)
         sp.text(c,x,-r,ch,f,halo)
         sp.text(c,x,0.0,ch,f,sp.fade(ink,1.0-0.5*min(1.0,bl/9.0)))
      } else { sp.text(c,x,0.0,ch,f,ink) }
      i+=1
   }
}

;; 32. Original dropout masks; preserve glyph positions, including spaces.
fn _dropout(dict c,dict o,str s,list m,int ink) {
   def list masks=[0,4,16,1,2,64,8,384,9,2,80]
   def f64 f=float(m[0]),w=float(m[1]),t=_unit(c,o,1.0)
   def int mask=(t>=0.20 && t<0.75) ? int(masks[min(10,int((t-0.20)/0.05))]) : 0
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      if i>=10 || ((mask>>i)&1)==0 { sp.text(c,float(g[1]),0.0,to_str(g[0]),f,ink) }
      i+=1
   }
}

;; 33. Scanning horizontal or vertical slice displaced at high frequency.
fn _scanline(dict c,dict o,str s,list m,int ink) {
   def int n=sp.chars(s).len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),k=f/30.0
   def f64 a=_phase(c,o,1.0),t=sp.mod(a,1.0)*5.0
   def int seg=min(4,int(t))
   def f64 u=t-float(seg),disp=3.0*k*sin(a*60.0)
   def f64 l=-w*0.5,r=w*0.5,top=-h*0.5,bottom=h*0.5
   if int(sp.num(o,"mode",0.0))==0 {
      def list ys=[20.0*k,8.0*k,h,3.0*k,15.0*k,0.0]
      def f64 bh=5.0*k,by=clamp(sp.lerp(float(ys[seg]),float(ys[seg+1]),u),0.0,max(0.0,h-bh))
      def f64 lo=top+by,hi=lo+bh
      _slice(c,s,f,ink,l,top,r,lo)
      _slice(c,s,f,ink,l,hi,r,bottom)
      _slice(c,s,f,ink,l,lo,r,hi,disp,0.0)
   } else {
      def f64 ch=w/float(n),bw=1.5*ch
      def list xs=[0.0,0.5*ch,w,4.5*ch,6.5*ch,2.5*ch]
      def f64 bx=clamp(sp.lerp(float(xs[seg]),float(xs[seg+1]),u),0.0,max(0.0,w-bw))
      def f64 lo=l+bx,hi=lo+bw
      _slice(c,s,f,ink,l,top,lo,bottom)
      _slice(c,s,f,ink,hi,top,r,bottom)
      _slice(c,s,f,ink,lo,top,hi,bottom,0.0,disp)
   }
}

;; 34. Authored horizontal scan schedule; scale Y only inside the 2ch slice.
fn _squash(dict c,dict o,str s,list m,int ink) {
   def int n=sp.chars(s).len
   if n<=0 { return }
   def f64 f=float(m[0]),w=float(m[1]),h=float(m[2]),ch=w/float(n)
   def list xs=[ch,w,4.0*ch,8.0*ch,2.0*ch,w,0.0,6.0*ch,3.0*ch]
   def f64 t=_unit(c,o,1.0)*8.0,bw=2.0*ch
   def int seg=min(7,int(t))
   def f64 bx=clamp(sp.lerp(float(xs[seg]),float(xs[seg+1]),t-float(seg)),0.0,max(0.0,w-bw))
   def f64 l=-w*0.5,r=w*0.5,top=-h*0.5,bottom=h*0.5
   def f64 lo=l+bx,hi=lo+bw
   _slice(c,s,f,ink,l,top,lo,bottom)
   _slice(c,s,f,ink,hi,top,r,bottom)
   _slice(c,s,f,ink,lo,top,hi,bottom,0.0,0.0,0.5)
}

;; 35. Fixed six authored scrambles. The upstream signature has no text option.
fn _scramble(dict c,dict o,int ink) {
   def list lines=["Loading...","godnLai...","oiaglni...","Liongad...","gindola...","naloidg..."]
   def int idx=min(5,int(_unit(c,o,1.0)*6.0))
   def str s=to_str(lines[idx])
   sp.text(c,0.0,0.0,s,float(_fit(c,s)[0]),ink)
}

;; 36. Ping-pong encode/decode, fixed ASCII symbol palette and 255-char bound.
fn _decode(dict c,dict o,str s,int ink) {
   def list chars=sp.chars(s),sym=sp.chars("#@%&$*?+=~")
   def int n=chars.len
   if n<=0 { return }
   def int k=min(n,int(_triangle(_unit(c,o,0.5))*float(n+1)))
   mut str buf=""
   mut int i=0
   while i<min(n,255) {
      buf=buf+to_str(i<k ? sym[i%sym.len] : chars[i])
      i+=1
   }
   sp.text(c,0.0,0.0,buf,float(_fit(c,buf)[0]),ink)
}

;; 37. Scattered per-letter vanishing times, with synchronous final re-entry.
fn _vanish(dict c,dict o,str s,list m,int ink) {
   def list vt=[0.27,0.72,0.09,0.90,0.54,0.36,0.18,0.81,0.45,0.63]
   def f64 f=float(m[0]),w=float(m[1]),k=f/30.0,t=_unit(c,o,0.5)
   mut int i=0
   for raw in _glyphs(c,sp.chars(s),f,w) {
      def list g=raw
      mut f64 y=0.0,a=1.0
      if t>=0.90 {
         def f64 rp=(t-0.90)/0.10
         y=-20.0*k*(1.0-rp)
         a=rp
      } else {
         def f64 tv=i<10 ? float(vt[i]) : 1.0
         def f64 p=_ramp(t,tv-0.09,tv)
         y=-20.0*k*p
         a=1.0-p
      }
      if a>0.001 { sp.text(c,float(g[1]),y,to_str(g[0]),f,sp.fade(ink,a)) }
      i+=1
   }
}

fn render(str name,dict c,dict o) bool {
   ;; Resolve exact names before measuring, including intentionally blank text.
   if !["SpinnerTextFading","SpinnerTextScramble","SpinnerTextDecode",
      "SpinnerTextFade","SpinnerTextUnderline","SpinnerTextUnderlineDots",
      "SpinnerTextTyping","SpinnerTextScroll","SpinnerTextColorFill","SpinnerTextScrollColors",
      "SpinnerTextColorCycle","SpinnerTextBounce","SpinnerTextSplit","SpinnerTextUnderlineScroll",
      "SpinnerTextRoll","SpinnerTextColorful","SpinnerTextCascade","SpinnerTextConveyor",
      "SpinnerTextReveal","SpinnerTextWave","SpinnerTextSweep","SpinnerTextShine",
      "SpinnerTextScrollSweep","SpinnerTextSpotlight","SpinnerTextShake","SpinnerTextFlip",
      "SpinnerTextSpin","SpinnerTextTumble","SpinnerTextSwirl","SpinnerTextRollWave",
      "SpinnerTextVibrate","SpinnerTextGlitch","SpinnerTextBlur","SpinnerTextDropout",
      "SpinnerTextScanline","SpinnerTextSquash","SpinnerTextVanish"].contains(name) { return false }
   def int ink=int(c["color"])
   def str s=to_str(o.get("text","Loading..."))
   if name=="SpinnerTextFading" { _fading(c,o,s,ink) return true }
   if name=="SpinnerTextScramble" { _scramble(c,o,ink) return true }
   if name=="SpinnerTextDecode" { _decode(c,o,s,ink) return true }
   if s=="" { return true }
   def list m=_fit(c,s)
   if float(m[0])<=0.0 || float(m[1])<=0.0 || float(m[2])<=0.0 { return true }
   if name=="SpinnerTextFade" { _fade(c,o,s,m,ink) }
   elif name=="SpinnerTextUnderline" { _underline(c,o,s,m,ink) }
   elif name=="SpinnerTextUnderlineDots" { _underline_dots(c,o,s,m,ink) }
   elif name=="SpinnerTextTyping" { _typing(c,o,s,m,ink) }
   elif name=="SpinnerTextScroll" { _scroll(c,o,s,m,ink) }
   elif name=="SpinnerTextColorFill" { _color_fill(c,o,s,m,ink) }
   elif name=="SpinnerTextScrollColors" { _scroll_colors(c,o,s,m,ink) }
   elif name=="SpinnerTextColorCycle" { _color_cycle(c,o,s,m,ink) }
   elif name=="SpinnerTextBounce" { _bounce(c,o,s,m,ink) }
   elif name=="SpinnerTextSplit" { _split(c,o,s,m,ink) }
   elif name=="SpinnerTextUnderlineScroll" { _underline_scroll(c,o,s,m,ink) }
   elif name=="SpinnerTextRoll" { _roll(c,o,s,m,ink) }
   elif name=="SpinnerTextColorful" { _colorful(c,o,s,m,ink) }
   elif name=="SpinnerTextCascade" { _cascade(c,o,s,m,ink) }
   elif name=="SpinnerTextConveyor" { _conveyor(c,o,s,m,ink) }
   elif name=="SpinnerTextReveal" { _reveal(c,o,s,m,ink) }
   elif name=="SpinnerTextWave" { _wave(c,o,s,m,ink) }
   elif name=="SpinnerTextSweep" { _sweep(c,o,s,m,ink) }
   elif name=="SpinnerTextShine" { _shine(c,o,s,m,ink) }
   elif name=="SpinnerTextScrollSweep" { _scroll_sweep(c,o,s,m,ink) }
   elif name=="SpinnerTextSpotlight" { _spotlight(c,o,s,m,ink) }
   elif name=="SpinnerTextShake" { _shake(c,o,s,m,ink) }
   elif name=="SpinnerTextFlip" { _flip(c,o,s,m,ink) }
   elif name=="SpinnerTextSpin" { _spin(c,o,s,m,ink) }
   elif name=="SpinnerTextTumble" { _tumble(c,o,s,m,ink) }
   elif name=="SpinnerTextSwirl" { _swirl(c,o,s,m,ink) }
   elif name=="SpinnerTextRollWave" { _roll_wave(c,o,s,m,ink) }
   elif name=="SpinnerTextVibrate" { _vibrate(c,o,s,m,ink) }
   elif name=="SpinnerTextGlitch" { _glitch(c,o,s,m) }
   elif name=="SpinnerTextBlur" { _blur(c,o,s,m,ink) }
   elif name=="SpinnerTextDropout" { _dropout(c,o,s,m,ink) }
   elif name=="SpinnerTextScanline" { _scanline(c,o,s,m,ink) }
   elif name=="SpinnerTextSquash" { _squash(c,o,s,m,ink) }
   elif name=="SpinnerTextVanish" { _vanish(c,o,s,m,ink) }
   return true
}
