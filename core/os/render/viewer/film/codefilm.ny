;; Prepare once per source revision. Frames are sampled independently so a
;; presenter can seek backwards or render the shots out of order.
module core.os.render.viewer.film.codefilm(prepare,draw,study,lower_third)
use core
use core.math (abs,min,max)
use core.str (split,join,str_slice,str_replace,utf8_len)
use core.math.parse.syntax as syntax
use core.os.render.viewer.film.presentation as anim

def str MONO="ProFontWindows, JetBrainsMono Nerd Font, monospace"
def list INK=["#bca2ff","#86dafa","#a1e3be","#ffbc84","#91a3ba","#72ebdb","#a0b6d2",
   "#bac8d9","#e9effa","#ffc598","#c8aeff","#dae7fb","#91d8fc","#94d4ed"]

fn prepare(str source,str filename="scene.ny",list palette=INK) dict {
   "Use the editor lexer on the complete source so multiline strings stay intact."
   def text=str_replace(str_replace(source,"\r\n","\n"),"\t","    ")
   mut list tokens=syntax.tokenize_auto(text,filename,[])
   if tokens.len==0 { tokens=[[14,0,text.len]] }
   mut list rows=[],parts=[],groups=[],widths=[],columns=[]
   mut int longest=0,count=0
   for token in tokens {
      def int start=token[1],size=token[2]
      def color=anim.escape(palette.get(token[0],"#e9effa"))
      def lines=split(str_slice(text,start,start+size),"\n")
      for i in range(lines.len) {
         if i>0 {
            rows=rows.append(join(parts,""))
            groups=groups.append(parts)
            widths=widths.append(columns)
            longest=max(longest,count)
            parts=[] columns=[] count=0
         }
         if lines[i].len>0 {
            def int n=utf8_len(lines[i])
            columns=columns.append(n)
            count+=n
            parts=parts.append("<tspan fill='"+color+"'>"+anim.escape(lines[i])+"</tspan>")
         }
      }
   }
   rows=rows.append(join(parts,""))
   {"file":filename,"rows":rows,"tokens":groups.append(parts),"widths":widths.append(columns),"longest":max(longest,count)}
}

fn _text(str row,f64 x,int size) str {
   if row=="" { return "" }
   "<text xml:space='preserve' x='"+to_str(x)+"' y='0' font-family='"+MONO+"' font-weight='500' font-size='"+to_str(size)+"'>"+row+"</text>"
}

;; The shared prefix stays in place. Move the suffix only by the change
;; in advance width, even when the replacement has a different length.
fn _revision(dict before,dict after,int i,f64 t,int size,f64 gutter) str {
   def a=before.get("tokens",[]).get(i,[]),b=after.get("tokens",[]).get(i,[])
   def widths=before.get("widths",[]).get(i,[]),next=after.get("widths",[]).get(i,[])
   mut int prefix=0,suffix=0
   def int n=min(a.len,b.len)
   while prefix<n && a[prefix]==b[prefix] { prefix+=1 }
   while suffix<n-prefix && a[a.len-suffix-1]==b[b.len-suffix-1] { suffix+=1 }
   def f64 cell=float(size)*0.60
   mut f64 start=gutter,advance=0.0
   for j in range(prefix) { start+=float(widths[j])*cell }
   for j in range(prefix,a.len-suffix) { advance+=float(widths[j])*cell*(1.0-t) }
   for j in range(prefix,b.len-suffix) { advance+=float(next[j])*cell*t }
   def old=_text(join(slice(a,prefix,a.len-suffix),""),start,size)
   def fresh=_text(join(slice(b,prefix,b.len-suffix),""),start,size)
   def f64 lift=float(size)*0.60
   _text(join(slice(a,0,prefix),""),gutter,size)+
   anim.group(old,0.0,-lift*t,1.0,0.0,1.0-t)+
   anim.group(fresh,0.0,lift*(1.0-t),1.0,0.0,t)+
   _text(join(slice(a,a.len-suffix,a.len),""),start+advance,size)
}

fn draw(dict block,f64 focus= -1.0,f64 reveal=1.0,int size=22,f64 width=560.0,bool numbers=true,dict revision={},f64 edit=0.0) str {
   "Local origin at the top left. Focus is a continuous zero-based line index. Negative disables it."
   def list rows=block["rows"]
   def f64 step=float(size)*1.62,gutter=numbers ? float(size)*2.65 : 0.0
   def after=revision.get("rows",rows)
   def int count=max(rows.len,after.len)
   def f64 longest=float(max(block.get("longest",0),revision.get("longest",0)))
   def f64 fit=min(1.0,width/max(1.0,gutter+float(size)*(0.61*longest+0.5)))
   def f64 active=focus>=0.0 && focus<float(count) ? anim.ease("smooth",reveal*2.0) : 0.0
   def f64 progress=anim.ease("smooth",edit)
   mut list layers=[]
   if active>0.0 {
      def marker="<rect width='"+to_str(width/fit)+"' height='"+to_str(step)+"' rx='0' fill='#201b30'/>"+
      "<rect width='3' height='"+to_str(step)+"' rx='1.5' fill='#b6a0ff'/>"
      layers=layers.append(anim.group(marker,0.0,step*focus,1.0,0.0,active))
   }
   for i in range(count) {
      def f64 t=anim.ease("out",reveal*(2.5+float(count)*0.45)-0.45*float(i))
      if t<=0.0 { continue }
      def f64 weight=active*max(0.0,1.0-abs(float(i)-focus))
      def number=numbers ? anim.label(to_str(i+1),float(size)*0.57,0.0,int(float(size)*0.74),weight>0.5 ? "#c9bbff" : "#85818e",400,MONO) : ""
      def old=rows.get(i,""),next=after.get(i,"")
      def line=old!=next && progress>0.0 && progress<1.0 ? _revision(block,revision,i,progress,size,gutter) : _text(progress>=1.0 ? next : old,gutter,size)
      layers=layers.append(anim.group(number+line,12.0*(1.0-t),step*(float(i)+0.71),1.0,0.0,t*(1.0-0.18*(active-weight))))
   }
   anim.group(join(layers,""),0.0,0.0,fit)
}

fn study(str number,str title,str detail,str body,str model,f64 reveal) str {
   "A shared 1280 by 720 geometry plate. Body coordinates start at the left of the sample."
   def str ink="#b6a0ff",ui=MONO
   def str field="<rect width='1280' height='720' fill='#000000'/><path fill='#0b0b0d' d='M64 254H548L568 274V548H64Z'/>"
   def str badge="<path fill='#b6a0ff' d='M64 74l12-18h12L76 74zm17 0 12-18h11L92 74Z'/>"+
   anim.label("NYTRIX  /  "+number,121,72,17,ink,600,MONO)
   def str copy=anim.label(title,62,165,50,"#f5f5f6",700,ui)+anim.label(detail,65,211,24,"#c6c6ca",450,MONO)
   field+badge+anim.group(copy+body,0,14.0*(1.0-reveal),1,0,reveal)+model
}

fn lower_third(str title,str detail,f64 u,f64 left) str {
   "Caption a 1440 × 720 plate inside the visible area of the wide docs edit."
   def f64 enter=anim.ease("out",u/0.32),fade=anim.ease("smooth",left/0.28)
   ;; Feather around the type. Leave the runner, sky and far edge clear.
   def str backdrop="<defs><radialGradient id='shade' gradientUnits='userSpaceOnUse' cx='0' cy='0' r='1' gradientTransform='translate(245 640) scale(820 245)'>"+
   "<stop stop-opacity='.88'/><stop offset='.46' stop-opacity='.78'/><stop offset='.77' stop-opacity='.29'/><stop offset='1' stop-opacity='0'/></radialGradient></defs>"+
   "<rect y='390' width='1080' height='330' fill='url(#shade)'/>"
   def str rule="<rect x='77' y='499' width='"+to_str(52.0*enter)+"' height='4' rx='2' fill='#bca2ff'/>"
   def str heading=anim.label(title,74,558,44,"#ffffff",700,MONO)
   def str line=anim.label(detail,76,601,28,"#eeecf5",400,MONO)
   def f64 follow=anim.ease("out",(u-0.06)/0.31)
   def str copy=anim.group(heading,0,9.0*(1.0-enter))+anim.group(line,0,8.0*(1.0-follow),1,0,follow)
   return anim.group(backdrop+rule+copy,0,0,1,0,enter*fade)
}
