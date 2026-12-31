;; Seekable vector presentations. Times are seconds, coordinates are SVG pixels.
module core.os.render.viewer.film.presentation(scene,play,stagger,pause,progress,ease,keyframes,mix,group,camera,escape,label,picture,dot,trace,bezier,measure,point,segment,morph,project,ribbon,frame,slide_dir,frames_dir,write_frame)
use core
use core.common as cm
use core.math (sqrt,cos,sin,min,max)
use core.os (file_write,file_remove,run)
use core.os.fs as fs
use core.os.render.viewer.interface.toolkit.anim as curves
use core.str (str_replace,join,startswith,endswith,pad_start)

fn scene() dict { {"duration":0.0,"tracks":{}} }

fn play(dict scene,list actions) {
   "Play [name,seconds,ease,delay] actions in parallel. The next group starts after the last finishes."
   def tracks=scene["tracks"]
   def f64 start=float(scene["duration"])
   for action in actions {
      assert(action.len>=2 && action.len<=4,"expected name and duration")
      def str key=action[0],curve=action.len>2 ? action[2] : "smooth"
      def f64 duration=float(action[1]),delay=action.len>3 ? float(action[3]) : 0.0
      assert(duration>0.0 && delay>=0.0 && !tracks.contains(key),"invalid or duplicate cue")
      _=ease(curve,0.0)
      tracks[key]=[start+delay,duration,curve]
      if start+delay+duration>float(scene["duration"]) { scene["duration"]=start+delay+duration }
   }
}

fn pause(dict scene,f64 seconds) {
   assert(seconds>=0.0,"negative pause")
   scene["duration"]=float(scene["duration"])+seconds
}

fn progress(dict scene,str key,f64 time) f64 {
   "Sample any cue independently of frame rate, including backwards seeks."
   def cue=scene["tracks"][key]
   def f64 u=(time-float(cue[0]))/float(cue[1])
   ease(cue[2],u)
}

fn stagger(dict scene,list actions,f64 gap) {
   "Play a delayed group without changing the caller's action list."
   assert(gap>=0.0,"negative stagger")
   mut list cues=[]
   for i in range(actions.len) {
      def row=actions[i]
      cues=cues.append([row[0],row[1],row.get(2,"smooth"),float(row.get(3,0.0))+gap*float(i)])
   }
   play(scene,cues)
}

fn _unit(f64 x) f64 { min(1.0,max(0.0,x)) }

fn ease(str curve,f64 u) f64 {
   "Time is clamped, output can overshoot for back and elastic."
   def f64 t=_unit(u)
   if curve=="smooth" { return t*t*(3.0-2.0*t) }
   if curve=="there_back" { return 16.0*t*t*(1.0-t)*(1.0-t) }
   if curve=="in" { return t*t*t }
   if curve=="out" { return 1.0-(1.0-t)*(1.0-t)*(1.0-t) }
   if curve=="hold" { return t<1.0 ? 0.0 : 1.0 }
   assert(["linear","quad","in-quad","in-out-quad","cubic","in-cubic","in-out-cubic","quint","expo","in-out-expo","back","elastic","bounce"].contains(curve),"unknown easing")
   curves.ease(curve,t)
}

fn keyframes(list keys,f64 time) f64 {
   "Each key holds time, value and optional outgoing easing. Sample in either direction."
   assert(keys.len>0,"empty track")
   if time<=float(keys[0][0]) { return float(keys[0][1]) }
   for i in range(1,keys.len) {
      def a=keys[i-1],b=keys[i]
      def f64 span=float(b[0])-float(a[0])
      assert(span>0.0,"key times must increase")
      if time<float(b[0]) {
         return mix(float(a[1]),float(b[1]),ease(a.get(2,"smooth"),(time-float(a[0]))/span))
      }
   }
   float(keys[keys.len-1][1])
}

fn bezier(list a,list b,list c,list d,int steps=48) list {
   "Sample a cubic Bézier segment including both end points."
   assert(steps>0 && steps<=65536,"invalid curve resolution")
   mut list points=[]
   for i in range(steps+1) {
      def f64 t=float(i)/float(steps),u=1.0-t
      mut list p=[]
      for k in range(2) {
         p=p.append(u*u*u*float(a[k])+3.0*u*u*t*float(b[k])+3.0*u*t*t*float(c[k])+t*t*t*float(d[k]))
      }
      points=points.append(p)
   }
   points
}

fn measure(list points) dict {
   "Index a polyline once, then use point or segment for constant-speed movement."
   assert(points.len>0,"empty path")
   mut list lengths=[0.0]
   mut f64 distance=0.0
   for i in range(1,points.len) {
      def f64 dx=float(points[i][0])-float(points[i-1][0]),dy=float(points[i][1])-float(points[i-1][1])
      distance+=sqrt(dx*dx+dy*dy)
      lengths=lengths.append(distance)
   }
   {"points":points,"lengths":lengths,"length":distance}
}

fn _edge(dict path,f64 u) int {
   def lengths=path["lengths"]
   def f64 distance=_unit(u)*float(path["length"])
   mut int lo=0,hi=lengths.len-1
   while hi-lo>1 {
      def int mid=(lo+hi)>>1
      if float(lengths[mid])<=distance { lo=mid } else { hi=mid }
   }
   lo
}

fn point(dict path,f64 u) list {
   def points=path["points"],lengths=path["lengths"]
   if u<=0.0 || float(path["length"])==0.0 { return points[0] }
   if u>=1.0 { return points[points.len-1] }
   def int i=_edge(path,u)
   def f64 t=(u*float(path["length"])-float(lengths[i]))/(float(lengths[i+1])-float(lengths[i]))
   def a=points[i],b=points[i+1]
   [mix(float(a[0]),float(b[0]),t),mix(float(a[1]),float(b[1]),t)]
}

fn segment(dict path,f64 start,f64 stop) list {
   "Cut out an exact distance interval, useful for a moving trail."
   if stop<=start || stop<=0.0 || start>=1.0 || float(path["length"])<=0.0 { return [] }
   mut list out=[point(path,start)]
   for i in range(_edge(path,start)+1,_edge(path,stop)+1) {
      if float(path["lengths"][i])<stop*float(path["length"]) { out=out.append(path["points"][i]) }
   }
   out.append(point(path,stop))
}

fn morph(dict from,dict to,f64 t,int steps=96) list {
   "Match different point counts by distance. Align the starts of closed paths before morphing."
   assert(steps>0 && steps<=65536,"invalid morph resolution")
   mut list out=[]
   for i in range(steps+1) {
      def f64 u=float(i)/float(steps)
      def a=point(from,u),b=point(to,u)
      out=out.append([mix(float(a[0]),float(b[0]),t),mix(float(a[1]),float(b[1]),t)])
   }
   out
}

fn project(list points,f64 yaw,f64 pitch,f64 distance,f64 focal) list {
   "Project XYZ points through an orbit camera. Angles in radians, focal length in pixels."
   def f64 c=cos(yaw),s=sin(yaw),u=cos(pitch),v=sin(pitch)
   mut list out=[]
   for p in points {
      def f64 x=c*float(p[0])+s*float(p[2]),z=c*float(p[2])-s*float(p[0]),y=float(p[1])
      def f64 depth=distance-z*u-y*v
      assert(depth>0.00001,"move the camera outside the projected geometry")
      out=out.append([focal*x/depth,focal*(z*v-y*u)/depth,depth])
   }
   out
}

fn ribbon(list projected,list colors,f64 near,f64 far,f64 width,f64 reveal=1.0,str edge="#0a1429") str {
   "Draw a projected 3D stroke from back to front. The first color is furthest away."
   assert(near>0.0 && far>near && colors.len>0 && width>0.0,"invalid ribbon")
   if projected.len<2 || reveal<=0.0 { return "" }
   def int end=int(_unit(reveal)*float(projected.len-1))
   if end==0 { return "" }
   mut list bands=[]
   for i in range(end) {
      def f64 depth=float(projected[i][2])
      bands=bands.append(min(colors.len-1,int(_unit((far-depth)/(far-near))*float(colors.len))))
   }
   ;; Outline once so round line caps never punch holes at depth changes.
   mut list out=[trace(slice(projected,0,end+1),1.0,edge,width*1.48)]
   for layer in range(colors.len) {
      mut int start= -1
      for i in range(end+1) {
         if i<end && bands[i]==layer {
            if start<0 { start=i }
         } elif start>=0 {
            def f64 size=width*(0.8+0.4*float(layer)/float(max(1,colors.len-1)))
            out=out.append(trace(slice(projected,start,i+1),1.0,colors[layer],size))
            start= -1
         }
      }
   }
   join(out,"")
}

fn dot(list p,f64 radius,str color) str {
   "<circle cx='"+to_str(p[0])+"' cy='"+to_str(p[1])+"' r='"+to_str(max(0.0,radius))+"' fill='"+escape(color)+"'/>"
}

fn camera(str content,list center,f64 zoom=1.0,f64 angle=0.0,int width=1280,int height=720) str {
   "Move the chosen world point to the viewport centre."
   group(group(content,-float(center[0]),-float(center[1])),float(width)*0.5,float(height)*0.5,zoom,-angle)
}

fn mix(f64 a,f64 b,f64 t) f64 { a+(b-a)*t }

fn escape(str value) str {
   str_replace(str_replace(str_replace(str_replace(str_replace(value,"&","&amp;"),"<","&lt;"),">","&gt;"),"'","&apos;"),"\"","&quot;")
}

fn group(str content,f64 x=0.0,f64 y=0.0,f64 scale=1.0,f64 angle=0.0,f64 opacity=1.0) str {
   "Transform a group around its local origin. Rotation uses degrees."
   "<g transform='translate("+to_str(x)+" "+to_str(y)+") rotate("+to_str(angle)+") scale("+to_str(scale)+")' opacity='"+to_str(_unit(opacity))+"'>"+content+"</g>"
}

fn label(str text,f64 x,f64 y,int size,str color="#ffffff",int weight=600,str font="Sora") str {
   "<text x='"+to_str(x)+"' y='"+to_str(y)+"' font-size='"+to_str(size)+"' font-family='"+escape(font)+"' font-weight='"+to_str(weight)+"' fill='"+escape(color)+"'>"+escape(text)+"</text>"
}

fn picture(str path,f64 x,f64 y,f64 w,f64 h) str {
   "<image xlink:href='"+escape(path)+"' x='"+to_str(x)+"' y='"+to_str(y)+"' width='"+to_str(w)+"' height='"+to_str(h)+"' preserveAspectRatio='xMidYMid slice'/>"
}

fn trace(list points,f64 fraction,str color="#67ede1",f64 width=3.0) str {
   "Reveal a polyline by arc length. Works for sampled curves, axes and handwriting."
   if fraction<=0.0 || points.len<2 { return "" }
   mut list coords=[]
   for p in points {
      coords=coords.append(to_str(p[0])+","+to_str(p[1]))
   }
   def f64 distance=fraction>=1.0 ? 0.0 : float(measure(points)["length"])
   def str dash=fraction>=1.0 ? "" : " stroke-dasharray='"+to_str(distance*fraction)+" "+to_str(distance+1.0)+"'"
   "<polyline points='"+join(coords," ")+"' fill='none' stroke='"+escape(color)+"' stroke-width='"+to_str(width)+"' stroke-linejoin='round' stroke-linecap='round'"+dash+"/>"
}

fn frame(str content,int width=1280,int height=720,str background="#090e1b") str {
   "<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='"+to_str(width)+"' height='"+to_str(height)+"' viewBox='0 0 "+to_str(width)+" "+to_str(height)+"'><rect width='100%' height='100%' fill='"+escape(background)+"'/>"+content+"</svg>"
}

fn slide_dir(str name) str {
   "Default output directory for one presentation sequence; NY_SLIDES overrides it."
   def raw=cm.env_trim("NY_SLIDES")
   raw.len>0 ? raw : "build/presentation/"+name
}

fn frames_dir(str dir) str {
   "Create an output directory and clear its stale frame*.svg files."
   assert(run("mkdir",["-p",dir])==0,"create "+dir)
   for entry in fs.list_dir(dir) {
      def str file=to_str(entry)
      if startswith(file,"frame") && endswith(file,".svg") { _=file_remove(dir+"/"+file) }
   }
   dir
}

fn write_frame(str dir,int index,str svg) str {
   def str path=dir+"/frame"+pad_start(to_str(index),4,"0")+".svg"
   assert(unwrap(file_write(path,svg))==svg.len,"write "+path)
   path
}
