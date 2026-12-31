;; Weapon, movement and impact sounds of the practice range. Everything is
;; synthesized once when the range loads, so no file is read and no clip is
;; built during play.
module core.os.sound.game.foley(prepare,update,close,render,release)
use core
use core.math (abs,exp,sqrt,floor,min,max)
use core.os.sound.buses as buses
use core.os.sound.backend as audio
use core.os.sound.game.synth as synth
use core.os.sound.game.acoustics as acoustics
use core.common as cmn

mut dict _foley_bank={}
mut bool _foley_tried=false
mut int _foley_roll=7
mut f64 _foley_gain=1.0

;; The rushing-air loop, started the first time something moves fast.
mut any _foley_gale=0
mut bool _foley_gale_tried=false

;; Water loops: below the surface and round the shoulders.
mut any _foley_deep=0
mut any _foley_lap=0
mut bool _foley_wet=false
mut any _radio=0
mut dict _last_take={}

fn render() dict {
   "Build the clips without opening a device."
   {"shots":[[synth.shot(0,0),synth.shot(0,1),synth.shot(0,2)],[synth.shot(1,0),synth.shot(1,1),synth.shot(1,2)],[synth.shot(2,0),synth.shot(2,1)],[synth.shot(3,0),synth.shot(3,1)]],
      "out":[synth.service(0,41),synth.service(0,141)],"in":[synth.service(1,43),synth.service(1,143)],
      "bolt":[synth.service(2,47),synth.service(2,147)],"radio":synth.habitat("radio",801),
      "rubble":[synth.footstep("gravel",2),synth.footstep("gravel",4)],"dry":synth.service(3,53),
      "steel":synth.plate(554.0,0.66,59),"dirt":synth.thud(120.0,2600.0,38.0,0.20,61),
      "brass":[synth.casing(0),synth.casing(1),synth.casing(2)],"hit":synth.marker(71),
      "palm":synth.thud(88.0,900.0,34.0,0.18,73),"cloth":synth.swish(0.30,350.0,1500.0,79),"spring":synth.spring(),"rush":synth.swish(0.50,260.0,1100.0,83),
      "push":synth.thud(92.0,1400.0,30.0,0.16,89),"flap":synth.swish(0.22,480.0,2100.0,97),"boom":[synth.boom(0),synth.boom(1)],
      "clunk":[synth.clunk(0),synth.clunk(1),synth.clunk(2)],"crate":[synth.crate(0),synth.crate(1)],"whoosh":synth.whoosh(0.30,101),"chime":synth.chime(103),
      "ak":[synth.shot(4,0),synth.shot(4,1),synth.shot(4,2)],"hushed":[synth.hushed(0,0),synth.hushed(0,1),synth.hushed(0,2)],"hushed_rifle":[synth.hushed(1,0),synth.hushed(1,1),synth.hushed(1,2)],
      "tail":[synth.tail(0),synth.tail(1),synth.tail(2)],"rocket":synth.rocket(),"splash":[synth.splash(0),synth.splash(1),synth.splash(2)],
      "zap":[synth.zap(0),synth.zap(1)],"scrape":synth.scrape(),"servo":synth.servo(),"beat":synth.beat(),"gale":synth.gale(107),"click":synth.click(0),"refuse":synth.click(1),
      "plunge":[synth.swim(0,0),synth.swim(0,1)],"surface":[synth.swim(1,0),synth.swim(1,1)],"stroke":[synth.swim(2,0),synth.swim(2,1),synth.swim(2,2),synth.swim(2,3)],
      "pull":[synth.swim(3,0),synth.swim(3,1),synth.swim(3,2),synth.swim(3,3)],"wade":[synth.swim(4,0),synth.swim(4,1),synth.swim(4,2)],
      "deep":synth.deep(8201),"lap":synth.lap(8203),"gasp":synth.breath(0)}
}

fn prepare() {
   "Build every clip while the range loads without opening the audio device early."
   if _foley_tried || os()=="web" { return }
   _foley_tried=true
   _foley_bank=render()
}

fn _vary() f64 {
   _foley_roll=(_foley_roll*1103515245+12345)&0x7fffffff
   float((_foley_roll>>9)&0xfff)/4095.0
}

;; At the ear, through the room (acoustics.ny); the plain mixer if the
;; spatial path is unavailable.
fn _local(any clip,f64 gain,f64 pitch=1.0,f64 pan=0.0,f64 send=0.6) {
   if !acoustics.play_local(clip,gain*_foley_gain,pitch,pan,send) { audio.play(clip,pitch,gain*_foley_gain,false,pan) }
}

;; A clip by name; one of its takes when it has several.
fn _take(str name) any {
   if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] play",name) }
   def group=_foley_bank[name]
   if !is_list(group[0]) { return group }
   mut int index=int(_vary()*(float(group.len)-0.01))
   if index==int(_last_take.get(name,-1)) { index=(index+1)%group.len }
   _last_take[name]=index
   group[index]
}

fn _play(str name,f64 gain,f64 pitch=1.0,f64 pan=0.0) { _local(_take(name),gain,pitch,pan) }

;; True when a counter went up since the last frame. A counter that falls
;; (a respawn, another scene) is only remembered.
fn _rose(dict heard,str key,int now) bool {
   def int was=int(heard.get(key,now))
   heard[key]=now
   now>was
}

;; +1 when a flag turned on this frame, -1 when it turned off.
fn _turned(dict heard,str key,bool now) int {
   def bool was=heard.get(key,now)
   heard[key]=now
   now==was ? 0 : (now ? 1 : -1)
}

;; At a world point: occlusion, air, head cues and the room.
fn _at(any clip,list p,f64 gain,f64 pitch=1.0,f64 radius=0.25,f64 near=3.0) {
   if !acoustics.play(clip,p,gain*_foley_gain,pitch,radius,1.0,false,near) { audio.play(clip,pitch,gain*_foley_gain,false,0.0) }
}

fn _weapon(dict d,dict heard,f64 bounce) {
   def int held=int(d.get("held",-1)),shots=int(d.get("shots",0))
   def eye=d.get("eye",[0.0,0.0,0.0])
   if shots>int(heard.get("shots",shots)) && held>=0 && (held<4 || held==5) {
      def bool ak=held==5
      def f64 noise=float(d.get("shot_noise",0.0))
      ;; The shot fills whatever room the shooter stands in. A suppressor
      ;; has its own report; other muzzle parts only change the level.
      if noise< -0.6 { _local(_take(held==0 ? "hushed" : "hushed_rifle"),held==0 ? 0.30 : 0.34,0.97+0.06*_vary(),0.03,0.5) }
      else {
         def takes=ak ? _foley_bank["ak"] : _foley_bank["shots"][held]
         def f64 level=(ak ? 0.36 : (held==1 ? 0.32 : (held==0 ? 0.44 : 0.52)))*(1.0+0.45*noise)
         if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] play shot",held) }
         _local(takes[shots%takes.len],level,0.97+0.06*_vary(),0.03,1.0)
         ;; Open ground answers late and softly; a room already rings.
         def f64 open=1.0-2.5*float(acoustics.room()[3])
         if open>0.05 { _local(_take("tail"),0.20*level*open,0.92+0.12*_vary(),0.4*_vary()-0.2,0.2) }
      }
      ;; The last quarter of the magazine is heard: the action rattles
      ;; louder and higher as it empties.
      def tool=d["tools"][held]
      def f64 left=float(tool["rounds"]),full=float(tool.get("capacity",0))
      if full>4.0 && left<=0.25*full { _play("dry",0.05+0.09*(1.0-4.0*left/full),1.25+0.35*(1.0-4.0*left/full)) }
      ;; Pellets land together. One voice stands for the pattern.
      mut bool steel=false,wall=false
      for hit in d.get("impacts",[]) {
         def str material=hit.get("surface","stone")
         def bool metal=hit["steel"] || material=="metal"
         if (metal && steel) || (!metal && wall) { continue }
         def n=hit.get("n",[]),dir=hit.get("dir",[])
         mut f64 strength=1.0
         if n.len==3 && dir.len==3 {
            def f64 incidence=abs(float(n[0])*dir[0]+float(n[1])*dir[1]+float(n[2])*dir[2])
            strength=0.58+0.42*(incidence>1.0 ? 1.0 : incidence)
         }
         if metal {
            steel=true
            _at(_foley_bank["steel"],hit["p"],(hit["steel"] ? 0.32 : 0.21)*strength,0.94+0.14*_vary()+0.35*(1.0-strength))
         } else {
            wall=true
            if material=="wood" { _at(_foley_bank["palm"],hit["p"],0.27*strength,1.35+0.22*_vary()) }
            else { _at(_foley_bank["dirt"],hit["p"],0.26*strength,(material=="soil" ? 0.68 : 0.94)+0.16*_vary()) }
         }
      }
   }
   heard["shots"]=shots
   def int score=int(d.get("score",0))
   if score>int(heard.get("score",score)) { _play("hit",0.17,1.0+0.04*_vary()) }
   heard["score"]=score
   def int swings=int(d.get("swings",0)),warp=int(d.get("warp",0)),carry=int(d.get("carry",0))
   if swings!=int(heard.get("swings",0)) {
      _play("whoosh",0.16,0.92+0.14*_vary())
      if d.get("contact_sound",false) { _play("palm",0.19,0.84+0.09*_vary()) }
   }
   ;; Katana: a thin, high whistle for the cut (lower and longer for a
   ;; heavy one) and a bright steel bite where it lands.
   def int blades=int(d.get("blades",0)),bites=int(d.get("blade_hits",0))
   if blades!=int(heard.get("blades",0)) {
      def f64 hh=float(d.get("blade_heavy",0.0))
      _play("whoosh",0.20+0.06*hh,1.38-0.22*hh+0.10*_vary())
      _play("flap",0.07,1.55+0.12*_vary())
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] blade",blades,"heavy",hh) }
   }
   if bites!=int(heard.get("blade_hits",0)) {
      _play("steel",0.14,1.70+0.12*_vary())
      _play("palm",0.15,0.92+0.08*_vary())
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] blade bite",bites) }
   }
   heard["blades"]=blades heard["blade_hits"]=bites
   if warp!=int(heard.get("warp",0)) { _play("rush",0.19,0.76) _play("spring",0.08,0.82) }
   if carry!=int(heard.get("carry",0)) { _play("spring",0.09,carry>0 ? 1.35 : 0.85) }
   heard["swings"]=swings heard["warp"]=warp heard["carry"]=carry
   ;; A barrel going off carries across the whole range: a gentler fall
   ;; with distance than small sounds, and its side follows the blast.
   def int booms=int(d.get("booms",0))
   if booms!=int(heard.get("booms",booms)) {
      def at=d.get("boom_at",eye)
      def takes=_foley_bank["boom"]
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] boom at",at) }
      ;; A blast is a big source: wide (half of it still heard round a
      ;; corner edge) and loud out to 12 m before it falls off.
      _at(takes[booms%takes.len],at,0.66,0.95+0.08*_vary(),1.2,12.0)
   }
   heard["booms"]=booms
   ;; Magazine out, magazine in, bolt home: where the hands do it.
   for cue in d.get("cues",[]) {
      ;; The AK-12's steel magazine rocks out and in: heavier and lower.
      def f64 heavy=(held==5 ? 0.84 : 1.0)*(0.97+0.06*_vary())
      if cue=="out" { _play("out",0.22,heavy,-0.08) _play("cloth",0.08,1.05,-0.1) }
      elif cue=="in" { _play("in",held==5 ? 0.34 : 0.29,heavy,-0.05) _play("palm",0.07,1.3) }
      elif cue=="grab" { _play("palm",0.10,1.45,0.08) }
      elif cue=="bolt" { _play("bolt",held==5 ? 0.32 : 0.24,heavy*(held==0 ? 1.12 : 0.92),held==5 ? 0.12 : 0.05) }
   }
   ;; Whatever fell or was thrown, by how hard it landed.
   ;; One dominant collision per material per tick. Stacks of crates
   ;; settling together should not saturate the mixer.
   ;; Suppress initial scene-settling knocks right after map entry.
   if int(heard.get("_settle",0))>=45 {
      def loudest={}
      for knock in d.get("loose",{}).get("knocks",[]) {
         def key=knock[0]
         if float(knock[1])>float(loudest.get(key,0.55)) { loudest[key]=knock[1] }
      }
      for key in dict_keys(loudest) {
         def knock=[key,loudest.get(key)]
         def str kind=to_str(knock[0])
         def f64 hard=float(knock[1])<6.0 ? float(knock[1]) : 6.0
         if kind=="target" { _play("steel",0.035*hard,0.62+0.08*_vary()) _play("dirt",0.03*hard,0.7) }
         elif kind=="barrel" { _play("steel",0.022*hard,0.42+0.06*_vary()) _play("clunk",0.05*hard,0.66+0.1*_vary()) }
         elif kind=="tool" { _play("clunk",0.05*hard,0.90+0.16*_vary()) }
         else { _play("crate",0.045*hard,0.90+0.18*_vary()) }
      }
   }
   if held!=int(heard.get("held",held)) {
      _play("cloth",0.16,1.15)
      if held>=0 { _play("bolt",0.10,1.25) }
   }
   heard["held"]=held
   ;; A pull on an empty magazine clicks before the reload begins.
   if held>=0 && int(d["tools"][held]["rounds"])==0 && int(heard.get("rounds",1))>0 { _play("dry",0.12) }
   heard["rounds"]=held>=0 ? int(d["tools"][held]["rounds"]) : 1
   if bounce>=0.0 {
      ;; Loudness follows the strike; each hop is softer and a little higher.
      def f64 strike=bounce
      def takes=_foley_bank["brass"]
      _local(takes[int(_vary()*2.99)],0.010+0.020*(strike<4.0 ? strike : 4.0),0.86+0.20*_vary()+(strike<1.2 ? 0.10 : 0.0),0.22,0.3)
   }
}

fn _body(dict b,dict heard) {
   def bool hook=b.get("hook",false)
   if hook!=heard.get("hook",false) {
      if hook { _play("spring",0.23,1.22) _play("rush",0.15,1.15) }
      else { _play("bolt",0.14,1.35) }
      heard["hook"]=hook
   }
   def bool air=!b["ground"],roll=float(b["roll"])>0.0,climb=float(b["mantle"])>0.0
   ;; Jump: the shoe pushes off the floor, then the clothes catch the air.
   if air && !b.get("swimming",false) && b["launched"] && !heard.get("air",false) {
      _play("push",0.15,0.92+0.12*_vary())
      _play("flap",0.06,0.95+0.15*_vary())
   }
   if roll && !heard.get("roll",false) { _play("rush",0.20,0.92+0.1*_vary()) _play("palm",0.13) }
   if climb && !heard.get("climb",false) { _play("palm",0.18,1.05) _play("cloth",0.085,0.85) }
   def bool scramble=float(b.get("scramble",0.0))>0.4
   def int beat=climb || !air ? -1 : scramble ? int(float(b.get("scramble_time",0.0))*5.4) :
   abs(float(b.get("wall",0.0)))>0.1 ? int(float(b.get("wall_cycle",0.0))*2.0) : -1
   if beat>=0 && beat!=int(heard.get("wall_beat",-1)) {
      _play("push",0.092,1.12+0.08*_vary(),scramble ? 0.0 : float(b["wall"])*0.25)
   }
   heard["wall_beat"]=beat
   heard["air"]=air heard["roll"]=roll heard["climb"]=climb
}

;; Launchers, tools, sentries, doors, blocks and the menus around them.
fn _gear(dict d,dict b,dict heard) {
   if _rose(heard,"launches",int(d.get("launches",0))) { _play("rocket",0.40,0.96+0.08*_vary()) }
   if _rose(heard,"stun_pops",int(d.get("stun_pops",0))) {
      def at=d.get("stun_at",[0.0,0.0,0.0])
      _at(_take("zap"),at,0.62,0.92+0.1*_vary(),0.6,8.0)
      _at(_take("boom"),at,0.34,1.55,0.6,8.0)
   }
   if _rose(heard,"smoke_pops",int(d.get("smoke_pops",0))) {
      def at=d.get("smoke_at",[0.0,0.0,0.0])
      _at(_take("boom"),at,0.12,1.9,0.6,8.0)
      _at(_take("whoosh"),at,0.55,0.46,0.6,10.0)
   }
   ;; Pulling the pin.
   if _turned(heard,"cook",d.contains("cook"))>0 { _play("dry",0.18,1.45) _play("spring",0.05,1.7) }
   if _turned(heard,"punt_held",d.get("punt_held",false))>0 { _play("servo",0.11,1.45) }
   if _rose(heard,"punts",int(d.get("punts",0))) {
      def f64 power=min(1.0,0.45+0.55*float(d.get("punt_power",1.0))/4.0)
      _play("whoosh",0.26*power,0.62) _play("boom",0.13*power,1.75)
   }
   if _rose(heard,"sentry_fired",int(d.get("sentry_fired",0))) && d.contains("sentry_at") {
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] play sentry") }
      def takes=_foley_bank["shots"][1]
      _at(takes[int(_vary()*2.99)],d["sentry_at"],0.42,1.10+0.08*_vary(),0.3,6.0)
   }
   if _rose(heard,"sentries_down",int(d.get("sentries_down",0))) { _play("zap",0.24,0.62) _play("clunk",0.26,0.60) _play("servo",0.14,0.55) }
   if _rose(heard,"control_clicks",int(d.get("control_clicks",0))) { _play("click",0.24,0.98+0.05*_vary()) }
   if _rose(heard,"fits",int(d.get("fits",0))) {
      if d.get("fit_ok",true) { _play("bolt",0.15,1.22) _play("clunk",0.07,1.5) } else { _play("refuse",0.20) }
   }
   if _turned(heard,"ap",d.get("ap",false))!=0 { _play("in",0.13,1.35) _play("click",0.10,0.8) }
   if _rose(heard,"mine_edits",int(d.get("mine_edits",0))) {
      if d.get("mine_placed",false) { _play("crate",0.20,1.18+0.1*_vary()) _play("push",0.10,0.9) }
      else {
         _play("dirt",0.15,0.82+0.1*_vary())
         _play("rubble",0.18,0.66+0.26*_vary(),0.3*_vary()-0.15)
      }
   }
   ;; A powered door is heard starting and shutting.
   def list doors=d.get("door_open",[]),was=heard.get("doors",[])
   mut list now=[]
   for i in range(doors.len) {
      def f64 x=float(doors[i]),y=i<was.len ? float(was[i]) : x
      now=now.append(x)
      if y<0.001 && x>=0.001 { _play("servo",0.20,1.0) }
      elif y>0.999 && x<=0.999 { _play("servo",0.17,0.86) }
      elif y>=0.001 && x<0.001 { _play("clunk",0.16,0.62) }
   }
   heard["doors"]=now
   if _turned(heard,"shocked",d.get("shocked",false))>0 { _play("zap",0.34,1.0) }
   if _turned(heard,"burn",float(d.get("burn",0.0))>0.0)>0 { _play("rush",0.16,1.55) }
   ;; Rewards: a short high tick for XP, the chime a fifth up for a level.
   def f64 level=float(d.get("level_up",0.0))
   if level>float(heard.get("level_up",level)) { _play("chime",0.16,1.335) }
   heard["level_up"]=level
   if _rose(heard,"xp",int(d.get("xp",0))) { _play("hit",0.06,1.25) }
   if _turned(heard,"sighted",int(d["held"])>=0 && float(b.get("aim",0.0))>0.5)!=0 { _play("cloth",0.055,1.35) if heard["sighted"] { _play("dry",0.030,0.75) } }
}

;; Damage, the shield and the pulse of someone close to going down.
fn _vitals(dict v,dict heard,f64 dt) {
   def f64 hurt=float(v.get("hurt",0.0)),shield=float(v.get("shield",1.0)),health=float(v.get("health",1.0)),air=float(v.get("air",1.0))
   def f64 armour=float(heard.get("shield",shield))
   if hurt>float(heard.get("hurt",hurt))+0.10 {
      _play("palm",0.26,0.66+0.08*_vary())
      if armour>0.0 { _play("zap",0.09,1.45) } else { _play("push",0.18,0.62) }
   }
   if armour>0.0 && shield<=0.0 { _play("zap",0.26,0.70) }
   if armour<1.0 && shield>=1.0 { _play("chime",0.05,1.5) }
   heard["hurt"]=hurt heard["shield"]=shield
   if _turned(heard,"out",v.get("out",false))>0 { _play("rush",0.24,0.50) _play("palm",0.22,0.52) }
   def f64 worst=min(health/0.35,air/0.25)
   if worst<1.0 && !v.get("out",false) {
      def f64 wait=float(heard.get("pulse",0.0))-dt
      if wait<=0.0 { _play("beat",0.16+0.20*(1.0-worst)) heard["pulse"]=0.62+0.38*worst } else { heard["pulse"]=wait }
   }
}

fn _hold(any v,f64 pitch,f64 gain,f64 rate,f64 dt) {
   if !is_list(v) { return }
   def f64 k=1.0-exp(-rate*dt)
   v[2]=float(v[2])+(pitch-float(v[2]))*k
   v[3]=float(v[3])+(gain*_foley_gain-float(v[3]))*k
}

fn _water(dict b,dict heard,f64 depth,f64 pace,f64 vy,f64 dt) {
   def bool under=float(b.get("ear_depth",depth-1.64))>0.025,afloat=float(b.get("swim",0.0))>0.4 || b.get("swimming",false)
   def int wet=_turned(heard,"wet",depth>0.45),dive=_turned(heard,"under",under)
   ;; How hard it is hit: a step in makes a wash, a fall makes a plunge.
   if wet>0 {
      def f64 hard=min(1.0,abs(vy)/11.0)
      if hard>0.28 { _play("plunge",0.16+0.34*hard,1.10-0.18*hard) } else { _play("wade",0.10+0.20*hard,0.95+0.1*_vary()) }
   } elif wet<0 { _play("wade",0.12,1.05+0.1*_vary()) _play("surface",0.05,1.2) }
   ;; Through the surface: bubbles going down, water running off coming up,
   ;; and a gasp after a long stay.
   if dive>0 { heard["held_breath"]=0.0 if wet<=0 { _play("pull",0.22,0.82) } }
   elif dive<0 && depth>0.45 {
      _play("surface",0.17,0.95+0.1*_vary())
      def f64 held=float(heard.get("held_breath",0.0))
      if held>5.0 { _play("gasp",0.10+0.10*min(1.0,held/20.0),0.96+0.08*_vary()) }
   }
   if under { heard["held_breath"]=float(heard.get("held_breath",0.0))+dt }
   ;; Each arm on its own side, deeper and slower below.
   if _rose(heard,"strokes",int(b.get("strokes",0))) {
      def f64 side=int(b.get("strokes",0))%2==0 ? -0.35 : 0.35,effort=min(1.0,0.45+0.22*pace)
      _play(under ? "pull" : "stroke",(under ? 0.20 : 0.13)*effort,0.92+0.16*_vary(),side)
   }
   ;; Wading: a wash with every stride once the water is over the shins.
   if depth>0.40 && !afloat && b["ground"] && pace>0.4 {
      def f64 run=float(heard.get("wade",0.0))+pace*dt
      if run>0.95 { heard["wade"]=0.0 _play("wade",0.055+0.022*min(3.0,pace),0.92+0.18*_vary(),_vary()<0.5 ? -0.12 : 0.12) } else { heard["wade"]=run }
   }
   if (under || afloat) && !_foley_wet {
      _foley_wet=true
      _foley_deep=audio.play(_take("deep"),1.0,0.0,true,0.0,buses.DIVE) _foley_lap=audio.play(_take("lap"),1.0,0.0,true)
   }
   if _foley_wet {
      _hold(_foley_deep,0.92+0.05*min(2.0,pace),under ? 0.105 : 0.0,under ? 5.0 : 9.0,dt)
      _hold(_foley_lap,0.95+0.06*min(2.5,pace),!under && afloat ? 0.050+0.020*min(2.5,pace) : 0.0,5.0,dt)
   }
}

;; Ladders, ropes, wires, water and the air going past.
fn _travel(dict b,dict heard,f64 dt) {
   def f64 vx=float(b.get("vx",0.0)),vy=float(b.get("vy",0.0)),vz=float(b.get("vz",0.0))
   def bool ground=b["ground"],glide=b.get("gliding",false),zip=b.get("on_zip",false),rope=b.get("on_rope",false),ladder=b.get("on_ladder",false)
   def f64 depth=float(b.get("water_depth",0.0))
   if _rose(heard,"dashes",int(b.get("dashes",0))) { _play("whoosh",0.20,0.78+0.08*_vary()) _play("push",0.13,0.85) }
   if _turned(heard,"sliding",float(b.get("slide",0.0))>0.0 && ground)>0 { _play("scrape",0.21,0.94+0.12*_vary()) _play("cloth",0.08,0.8) }
   if _turned(heard,"flipping",float(b.get("flip",0.0))>0.0)>0 { _play("whoosh",0.12,0.86) _play("flap",0.09,0.9) }
   _water(b,heard,depth,sqrt(vx*vx+vz*vz),vy,dt)
   if _turned(heard,"ladder",ladder)>0 { _play("clunk",0.12,1.15) }
   def int rung=ladder ? 4096+int(floor(float(b.get("ladder_phase",0.0))/0.32)) : -1
   if rung>=0 && rung!=int(heard.get("rung",rung)) { _play("clunk",0.075,1.30+0.14*_vary(),(rung&1)==0 ? 0.12 : -0.12) }
   heard["rung"]=rung
   if _turned(heard,"rope",rope)>0 { _play("palm",0.16,1.2) _play("cloth",0.10,0.8) }
   if rope {
      def f64 run=float(heard.get("rope_run",0.0))+abs(float(b.get("rope_climb",0.0)))*dt
      if run>0.42 { heard["rope_run"]=0.0 _play("cloth",0.09,0.95+0.15*_vary()) _play("palm",0.06,1.5) } else { heard["rope_run"]=run }
   }
   def int wire=_turned(heard,"zip",zip)
   if wire>0 { _play("bolt",0.18,1.3) _play("spring",0.13,1.5) } elif wire<0 { _play("bolt",0.12,1.5) _play("flap",0.08) }
   def int wing=_turned(heard,"glide",glide)
   if wing>0 { _play("flap",0.30,0.55) _play("whoosh",0.16,0.60) } elif wing<0 { _play("flap",0.18,0.75) }
   ;; A long drop ends in a body, not only a shoe.
   def f64 fall=ground || depth>0.45 || glide || rope || ladder || zip ? 0.0 : max(float(heard.get("fall",0.0)),-vy)
   if ground && float(heard.get("fall",0.0))>7.5 {
      def f64 hard=min(1.0,(float(heard["fall"])-7.5)/9.0)
      _play("palm",0.15+0.20*hard,0.70-0.14*hard) _play("dirt",0.08+0.14*hard,0.66)
   }
   heard["fall"]=fall
   ;; The rush of air: silent below 8 m/s, full at 34.
   def f64 speed=sqrt(vx*vx+vy*vy+vz*vz)
   def f64 rush=depth<0.45 && (glide || zip || !ground) ? min(1.0,max(0.0,(speed-8.0)/26.0)) : 0.0
   if rush>0.02 && !_foley_gale_tried { _foley_gale_tried=true _foley_gale=audio.play(_take("gale"),0.8,0.0,true) }
   if is_list(_foley_gale) {
      def v=_foley_gale
      def f64 k=1.0-exp(-4.0*dt)
      v[2]=float(v[2])+(0.72+0.38*rush-float(v[2]))*k
      v[3]=float(v[3])+(0.082*rush*rush*_foley_gain-float(v[3]))*k
   }
}

fn update(dict body,dict d,dict heard,int sprung,f64 bounce,f64 gain,dict vitals={},f64 dt=0.0) {
   "Play what changed on this character since the last frame."
   if _foley_bank.len==0 || !body.contains("steps") { return }
   _foley_gain=gain
   def bool radio=bool(d.get("radio_on",false))
   if radio && !_radio { _radio=audio.play(_foley_bank["radio"],1.0,0.0,true) }
   if _radio { _hold(_radio,1.0,radio ? 0.026 : 0.0,15.0,dt) }
   heard["_settle"]=int(heard.get("_settle",0))+1
   _body(body,heard)
   _travel(body,heard,dt)
   if vitals.len>0 { _vitals(vitals,heard,dt) }
   if sprung!=int(heard.get("sprung",sprung)) { _play("spring",0.22,0.97+0.06*_vary()) }
   heard["sprung"]=sprung
   if d.len>0 {
      _weapon(d,heard,bounce)
      _gear(d,body,heard)
      ;; A pickup chimes; a new checkpoint chimes a fourth lower.
      def int picked=int(d.get("picked",0)),post=int(d.get("checkpoint",-1))
      if picked!=int(heard.get("picked",picked)) { _play("chime",0.15,post!=int(heard.get("post",post)) ? 0.75 : 1.0) }
      heard["picked"]=picked heard["post"]=post
      ;; A crate's latch clunks open and its reward chimes; a locked door
      ;; rattles once per approach.
      def int opened=int(d.get("crates_opened",0)),rattles=int(d.get("door_rattles",0))
      if opened!=int(heard.get("opened",opened)) {
         _play("bolt",0.36,0.62+0.05*_vary())
         _play("chime",0.13,1.12)
         if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] crate",opened) }
      }
      if rattles!=int(heard.get("rattles",rattles)) {
         _play("dry",0.30,0.55+0.05*_vary())
         _play("push",0.20,0.70)
         if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] locked door",rattles) }
      }
      heard["opened"]=opened heard["rattles"]=rattles
   }
}

fn release(dict bank) {
   "Release every clip in a rendered bank after playback has stopped."
   for name in dict_keys(bank) {
      def list group=bank[name]
      if name=="shots" { for takes in group { for clip in takes { synth.release(clip) } } }
      elif is_list(group[0]) { for clip in group { synth.release(clip) } }
      else { synth.release(group) }
   }
}

fn close() {
   release(_foley_bank)
   _foley_bank={} _last_take={} _radio=0
   _foley_gale=0 _foley_gale_tried=false _foley_deep=0 _foley_lap=0 _foley_wet=false
   _foley_tried=false _foley_roll=7
}
