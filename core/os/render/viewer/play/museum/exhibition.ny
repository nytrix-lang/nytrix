;; The public gallery is authored in final plaza coordinates. Only the
;; sample rigs and their close-up cameras use the local bench frame.
module core.os.render.viewer.play.museum.exhibition(PITCH,wing,bench_z,caption,label,install)
use core
use core.math (abs,max)
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.graphics.geometry.lettering as lettering

def f64 PITCH=17.85
def list _wings=[
   ["A","Surface","Orientation","kit_run"],["B","Texture","Alpha sorting","kit_run"],
   ["C","Optics","Dispersion","kit_vault"],["D","Microstructure","Coatings","kit_vault"],
   ["E","Spectrum","Film thickness","kit_climb"],["F","Kinetics","Pendulum wave","kit_climb"]]

fn wing(int bay) list { _wings[bay] }

fn bench_z(int row,f64 aisle) f64 { -4.97-float(row)*aisle }

fn _item(dict r,str name,str form,str mat,list xyz,list scale,bool solid=false) {
   def list items=r["objects"]
   r["objects"]=items.append({"name":name,"primitive":form,"material":mat,"translation":xyz,"scale":scale,
         "extras":solid ? {"physics":"static","shape":"box"} : {"collide":false}})
}

fn label(dict r,str text,list pos,f64 height,bool reverse=false,f64 width=0.0) {
   ;; Geometry cache keys include depth. A small printed caption can share
   ;; its wording with free-standing type without losing the latter's sides.
   def str name="Sign / "+text
   def str key=height<=0.20 ? "Sign / Print / "+text : name
   def geo=r["geometry"]
   if !geo.contains(key) { geo[key]=lettering.sign(text,height<=0.20) }
   mut f64 unit=height/6.0
   if width>0.0 {
      def list ps=geo[key].get("positions",[])
      mut f64 half=0.0
      mut int i=0
      while i<ps.len { half=max(half,abs(float(ps[i]))) i+=3 }
      if half>0.0 && 2.0*half*unit>width { unit=width/(2.0*half) }
   }
   _item(r,name,key,"letter",pos,[unit,unit,unit])
   if reverse { r["objects"][r["objects"].len-1]["rotation"]=[0.0,1.0,0.0,0.0] }
}

fn caption(dict r,int bay,int row,f64 z) {
   def w=wing(bay)
   def str key="Wing "+w[0]
   def str text=w[0]+to_str(row+1)+"   "+w[row+1]
   for side in [1.0,-1.0] {
      def f64 front=z-0.18+0.80*side
      _item(r,key+(side>0.0 ? " / Caption" : " / Return index"),"box","dark",[0.0,0.51,front],[3.32,0.35,0.035])
      label(r,text,[0.0,0.425,front+side*0.022],0.17,side<0.0,3.04)
   }
}

fn _screens(dict r,f64 back) {
   for bay in range(_wings.len) {
      def w=wing(bay)
      def str key="Wing "+w[0]
      def bool far=bay%2==0
      def f64 x=float(1-(bay>>1))*PITCH,z=far ? back+0.115 : 5.95
      def f64 face=far ? -1.0 : 1.0,h=far ? 3.88 : 2.70
      _item(r,key+" / Wall","box","concrete",[x,plan.PAD_TOP+h*0.5,z],[5.96,h,0.23],true)
      def f64 y=far ? 3.55 : 2.50
      _item(r,key+" / Frieze","box","dark",[x,y,z+face*0.145],[5.66,far ? 0.72 : 0.54,0.06])
      label(r,w[0]+"  "+w[1],[x,y-0.16,z+face*0.18],0.32,far,5.1)
      _item(r,"Gallery / Wing band","box",w[3],[x,plan.PAD_TOP+h-0.036,z],[5.98,0.072,0.25])
      if far { continue }
      ;; The near study is the first row a visitor reaches from the entry.
      def mate=wing(bay-1)
      _item(r,"Gallery / Index","box","dark",[x,1.49,z-0.15],[5.70,2.24,0.07])
      for row in range(2) {
         def entry=row==0 ? w : mate
         def f64 line=1.98-float(row)*0.98
         _item(r,"Gallery / Index tile","box",entry[3],[x+2.17,line,z-0.20],[0.94,0.88,0.03])
         label(r,entry[0],[x+2.17,line-0.28,z-0.219],0.56,true)
         r["objects"][r["objects"].len-1]["material"]="ink"
         label(r,entry[1],[x-0.53,line-0.14,z-0.192],0.34,true,3.96)
      }
   }
}

fn _entry(dict r) {
   ;; Mount each directory on the actual back of its workshop screen.
   def panels=r["objects"]
   for o in panels {
      def str name=o["name"]
      mut int i= -1
      if name=="Surface / Backdrop" { i=0 }
      elif name=="Motion / Backdrop" { i=1 }
      elif name=="Contacts / Backdrop" { i=2 }
      if i<0 { continue }
      def p=o["translation"],s=o["scale"]
      def f64 x=p[0],z=float(p[2])-float(s[2])*0.5-0.036,w=float(s[0])-0.44
      _item(r,"Entrance / Directory","box","dark",[x,2.14,z],[w,2.76,0.06])
      _item(r,"Entrance / Colour rail","box",wing(2*i)[3],[x,3.45,z-0.052],[w,0.14,0.024])
      label(r,["Study wings","Render tests","Contact lab"][i],[x,2.38,z-0.04],0.55,true,w-0.42)
      label(r,["A B    Surface and texture","Stand on a floor pad","Stacks and impacts"][i],[x,1.64,z-0.04],0.29,true,w-0.5)
      label(r,["C D    Optics and coatings","Step off to compare","Drops and rebounds"][i],[x,1.12,z-0.04],0.25,true,w-0.5)
      if i==0 { label(r,"E F    Spectrum and motion",[x,0.84,z-0.04],0.19,true,w-0.5) }
   }
}

fn _floor_label(dict r,str words,f64 x,f64 y,f64 z,f64 cap,f64 width) {
   label(r,words,[x,y,z-cap*0.5],cap,false,width)
   def o=r["objects"][r["objects"].len-1]
   o["rotation"]=[0.0,0.7071067812,0.7071067812,0.0]
   o["material"]="ink"
}

fn _guides(dict r) {
   def f64 mid=PITCH*0.5,edge=1.65,y=plan.PAD_TOP+0.008
   for z in [20.4,23.8] {
      for run in [[-23.7,-mid-edge],[-mid+edge,mid-edge],[mid+edge,25.2]] {
         def f64 a=run[0],b=run[1]
         _item(r,"Gallery / Avenue","box","kit_b",[(a+b)*0.5,y,z],[b-a,0.008,0.075])
      }
   }
   for side in [-1.0,1.0] {
      for offset in [-edge,edge] {
         def f64 x=mid*side+offset
         for run in [[-2.8,20.36],[23.84,40.5]] {
            def f64 a=run[0],b=run[1]
            _item(r,"Gallery / Aisle","box","kit_b",[x,y,(a+b)*0.5],[0.075,0.008,b-a])
         }
         ;; Short coloured inlays mark the turns into each pair of bays.
         def int pair=side*offset>0.0 ? (side>0.0 ? 0 : 2) : 1
         for z in [5.95,15.33,32.67,39.6] {
            _item(r,"Gallery / Turn","box",wing(2*pair)[3],[x+offset*0.20,y,z],[0.56,0.008,0.18])
         }
      }
   }
}

fn _station(dict r,str name,f64 x,str band) {
   _item(r,"Gallery / "+name+" / Bench","box","stone",[x,0.48,0.0],[4.58,0.76,1.24],true)
   _item(r,"Gallery / Fascia","box","dark",[x,0.51,-0.632],[4.36,0.52,0.04])
   _item(r,"Gallery / Sample rail","box",band,[x,0.88,0.0],[4.64,0.04,1.32])
   _item(r,"Gallery / Sample bed","box","dark",[x,0.94,0.0],[4.72,0.08,1.36],true)
   label(r,name,[x,0.345,-0.66],0.21,true,4.0)
   def list views=r["cameras"]
   r["cameras"]=views.append({"name":"Render lab / "+name,"eye":[x,2.05,-4.6],"target":[x,1.24,0.0],"fov":42.0})
}

fn _samples(dict r) {
   ;; Constant lighting and dimensions isolate a single material variable.
   def studies=plan.render_studies()
   for i in range(4) {
      def row=studies[i]
      _station(r,row[1],float(row[2][0]),["kit_climb","kit_run","kit_vault","kit_run"][i])
   }
   ;; These are momentary switches. Crossing the aisle does not change
   ;; the picture. Each pad is inset toward its matching fascia.
   for plate in plan.inspection_pads() {
      def f64 x=plate[0],z=plate[1]
      _item(r,"Gallery / Test pad","box","dark",[x,0.118,z],[1.84,0.036,1.14])
      _item(r,"Gallery / Test inlay","box","cove",[x,0.14,z],[1.72,0.016,1.02])
      _floor_label(r,plate[2],x,0.154,z,0.18,1.52)
   }
   def f64 emit_x=studies[0][2][0],satin_x=studies[1][2][0],glass_x=studies[2][2][0]
   _item(r,"Gallery / Contrast screen","box","dark",[studies[3][2][0],1.91,0.585],[4.62,1.86,0.12],true)
   _item(r,"Gallery / Canopy rim","box","kit_run",[studies[3][2][0],2.87,0.585],[4.64,0.06,0.14])
   for i in range(5) {
      def f64 t=float(i)*0.25,dx=(2.0-float(i))*0.88
      def str key="Satin "+to_str(i)
      r["materials"][key]={"name":key,"pbrMetallicRoughness":{"metallicFactor":0.92,"roughnessFactor":0.04+0.92*t,"baseColorFactor":[0.83,0.47,0.19,1.0]}}
      _item(r,"Gallery / Satin","sphere",key,[satin_x+dx,1.36,0.0],[0.76,0.76,0.76])
      def str lamp="Radiance "+to_str(i)
      def f64 power=0.125*float(1<<i)
      r["materials"][lamp]={"name":lamp,"pbrMetallicRoughness":{"baseColorFactor":[0.04,0.08,0.12,1.0],"roughnessFactor":0.34},
         "emissiveFactor":[0.12,0.66,1.0],"extensions":{"KHR_materials_emissive_strength":{"emissiveStrength":power}}}
      _item(r,"Gallery / Light well","box","dark",[emit_x+dx,1.58,0.14],[0.76,1.20,0.44])
      _item(r,"Gallery / Emission","box",lamp,[emit_x+dx,1.58,-0.105],[0.56,0.98,0.06])
      def str pane="Filter "+to_str(i)
      r["materials"][pane]={"name":pane,"alphaMode":"BLEND","doubleSided":true,
         "pbrMetallicRoughness":{"metallicFactor":0.0,"roughnessFactor":0.16,"baseColorFactor":[0.08+0.86*t,0.64-0.38*t,0.95-0.80*t,0.46]}}
      _item(r,"Gallery / Filter","box",pane,[glass_x+dx*0.83,1.59,0.40-0.20*float(i)],[1.30,1.22,0.055])
      _item(r,"Gallery / Filter foot","box","bronze",[glass_x+dx*0.83,1.02,0.40-0.20*float(i)],[1.34,0.12,0.12])
   }
   for i in range(3) {
      def f64 x=float(studies[3][2][0])+float(1-i)*1.35
      _item(r,"Gallery / Alloy","sphere",["chrome","copper","bronze"][i],[x,1.45,0.0],[0.94,0.94,0.94])
      label(r,["Chrome","Copper","Bronze"][i],[x,0.606,-0.66],0.105,true,1.18)
   }
}

;; Live benches on the spawn crosswalk. The same geometry is present in
;; both the procedural and baked Lab. Moving samples use the play pass.
fn _live_bay(dict r,int i) {
   def f64 x=plan.live_x(i),z=plan.LIVE_Z
   def str title=plan.live_studies()[i][1],accent=["kit_run","kit_vault","kit_climb"][i]
   def str number="0"+to_str(i+1)
   def str action=["Splash","Gust","Comb"][i]
   def str note=["Waves and buoyancy","Pinned fabric and contact","Strands and scalp contact"][i]
   _item(r,"Dynamics / "+title,"box","mineral",[x,0.36,z],[3.68,0.72,1.88],true)
   _item(r,"Gallery / Dynamics / Trim","box",accent,[x,0.73,z],[3.76,0.06,1.94])
   _item(r,"Gallery / Dynamics / Plinth","box","dark",[x,0.79,z],[3.82,0.08,1.98])
   _item(r,"Dynamics / Back","box","dark",[x,1.68,z+1.04],[3.82,3.36,0.12],true)
   _item(r,"Gallery / Dynamics / Cornice","box",accent,[x,3.36,z+1.04],[3.86,0.085,0.16])
   _item(r,"Gallery / Dynamics / Light","box","cove",[x,2.88,z+0.97],[3.46,0.034,0.02])
   label(r,number+"   "+title,[x,3.005,z+0.966],0.23,true,3.44)
   label(r,number+"   "+title,[x,1.92,z+1.108],0.25,false,3.40)
   label(r,note,[x,1.46,z+1.108],0.15,false,3.40)
   _item(r,"Gallery / Dynamics / Controls","box","dark",[x,0.38,z-0.954],[3.48,0.56,0.04])
   label(r,note,[x,0.43,z-0.981],0.145,true,3.18)
   _item(r,"Gallery / Dynamics / Threshold","box",accent,[x,0.01,z-3.10],[3.82,0.017,0.073])
   for edge in [-1.0,1.0] {
      _item(r,"Gallery / Dynamics / Lane","box",accent,[x+1.88*float(edge),0.01,z-2.04],[0.06,0.017,2.02])
   }
   for side in [1.0,-1.0] {
      def f64 dx=0.84*float(side)
      _item(r,"Gallery / Dynamics / Switch","box","dark",[x+dx,0.025,z-2.25],[1.32,0.05,0.96])
      _item(r,"Gallery / Dynamics / Inlay","box",side>0.0 ? accent : "cove",[x+dx,0.055,z-2.25],[1.21,0.015,0.85])
      label(r,side>0.0 ? action : "Inspect",[x+dx,0.175,z-0.981],0.12,true,1.22)
      _floor_label(r,side>0.0 ? action : "Inspect",x+dx,0.069,z-2.25,0.14,1.10)
   }
   if i==0 {
      for side in [-1.0,1.0] {
         _item(r,"Gallery / Tank / Rail","box","chrome",[x+1.535*float(side),0.97,z],[0.07,0.30,1.58])
         _item(r,"Tank / Pane","box","glass",[x,0.972,z+0.77*float(side)],[3.02,0.29,0.028])
         _item(r,"Gallery / Tank / Lip","box","chrome",[x,1.124,z+0.77*float(side)],[3.12,0.018,0.04])
      }
      for j in range(13) {
         _item(r,"Gallery / Tank / Ruler","box","cove",[x+0.25*float(j-6),0.91,z-0.79],[0.014,j%4==0 ? 0.13 : 0.065,0.01])
      }
   } elif i==1 {
      _item(r,"Gallery / Textile / Rail","box","chrome",[x,2.72,z],[2.99,0.045,0.05])
      for j in range(5) {
         _item(r,"Gallery / Textile / Clip","box","bronze",[x+0.60*float(j-2),2.68,z],[0.082,0.14,0.10])
      }
      for side in [-1.0,1.0] {
         _item(r,"Gallery / Textile / Support","box","bronze",[x+1.45*float(side),1.78,z],[0.044,1.9,0.044])
      }
   } else {
      _item(r,"Gallery / Hair / Foot","cylinder","bronze",[x,0.87,z],[0.85,0.09,0.85])
      _item(r,"Gallery / Hair / Neck","cylinder","mineral",[x,1.32,z],[0.32,0.92,0.32])
      ;; Solid core of the bust; its face and hair are drawn by live.ny.
      _item(r,"Gallery / Hair / Head","sphere","stone",[x,2.05,z],[0.68,0.70,0.68])
   }
   def list views=r["cameras"]
   r["cameras"]=views.append({"name":"Dynamics / "+title,"eye":[x,2.18,z-4.1],"target":[x,i==0 ? 1.06 : 1.79,z],"fov":46.0})
}

fn _basics_walk(dict r) {
   ;; Flush, non-colliding inlays. Leave the gantry approach and both
   ;; switches clear. Each branch carries its own bench colour.
   def f64 z=plan.LIVE_Z-4.45,end=plan.live_x(2)+2.15
   _item(r,"Basics / Walk","box","dark",[(end+1.6)*0.5,0.002,z],[end-1.6,0.010,2.38])
   for i in range(3) {
      def f64 x=plan.live_x(i)
      def str hue=["kit_run","kit_vault","kit_climb"][i]
      _item(r,"Basics / Edge","box",hue,[x,0.017,z-1.10],[4.32,0.009,0.055])
      for j in range(4) {
         _item(r,"Basics / Guide","box",hue,[x+1.62-float(j)*1.08,0.017,z+1.10],[0.84,0.009,0.055])
      }
      for k in range(3) {
         for side in [-1.0,1.0] {
            _item(r,"Basics / Chevron","box",hue,[x+0.12*float(side),0.017,z-0.42+float(k)*0.34],[0.34,0.009,0.065])
            def arrow=r["objects"][r["objects"].len-1]
            arrow["rotation"]=[0.0,0.38268343*float(side),0.0,0.92387953]
         }
      }
      _item(r,"Basics / Step light","box","cove",[x,0.84,plan.LIVE_Z-0.994],[2.98,0.018,0.02])
   }
   def views=r["cameras"]
   r["cameras"]=views.append({"name":"Lab / Basics walk","eye":[2.2,2.45,z-1.1],"target":[11.0,1.45,plan.LIVE_Z],"fov":66.0})
}

fn install(dict r,f64 back) {
   _screens(r,back)
   _entry(r)
   _guides(r)
   _samples(r)
   for i in range(3) { _live_bay(r,i) }
   _basics_walk(r)
   ;; Add a second line to the four existing campus signs.
   for marker in plan.markers() {
      def f64 x=marker[2],z=marker[3]
      def str line=marker[0]=="basics" ? "East    Live simulations and pool" :
      (marker[0]=="gallery" ? "South    Six wings and four tests" :
         (marker[0]=="training" ? "Range    Yard    Vault" :
            "Four rows and particle bays"))
      def f64 y=marker[0]=="basics" ? 1.50 : 1.60
      for side in [-1.0,1.0] {
         label(r,line,[x+0.40*float(side),y-0.405,z+0.072*float(side)],0.104,float(side)<0.0,3.18)
      }
   }
   def list views=r["cameras"]
   r["cameras"]=views.append({"name":"Lab / Crosswalk","eye":[7.5,8.0,-32.0],"target":[7.5,1.0,-20.3],"fov":53.0})
}
