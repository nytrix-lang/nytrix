;; Direct LAN presence for the Museum. No socket or microphone by default.
module core.os.render.viewer.play.museum.coop(start,update,draw,hud,panel,close)
use core
use core.common as cmn
use core.math.physics.rival as rival
use core.math (sin,cos,abs)
use core.os.render.viewer.engine.world.ground.sculpt as sculpt
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.graphics.voxel.stamps as stamps
use core.os.net.presence as net
use core.os.sound.game.intercom as voice
use core.os.render as gfx
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.interface.toolkit.gui as gui

mut dict room={}
mut dict mic={}
mut bool enabled=false
mut bool speaking=false
mut bool _building=false
mut bool _ghosts=false
mut int _track= -1
mut int _ticks= -1
mut str fault=""

fn close() {
   if room.len>0 {
      for peer in room["remote"] { rival.release(peer.get("rival",0)) }
      voice.close(mic,room)
      net.close(room)
   }
   room={} mic={} speaking=false enabled=false fault=""
}

fn start() {
   close()
   def str raw=cmn.env_trim("NY_LAN_PEERS")
   def str lobby=cmn.env_trim("NY_LAN_LOBBY")
   if raw=="" && lobby=="" { return }
   def int port=cmn.env_int_clamped("NY_LAN_PORT",0,0,65535)
   def str bind=cmn.env_trim("NY_LAN_BIND")
   fault="Check NY_LAN_PORT and NY_LAN_PEERS"
   if port==0 || raw.len>512 { return }
   mut endpoints=[]
   for token in raw.split(",") {
      if raw=="" { break }
      def pair=token.split(":")
      if pair.len!=2 || pair[1].len>5 || to_str(pair[1].atoi())!=pair[1] { return }
      endpoints=endpoints.append([pair[0],pair[1].atoi()])
   }
   def str ip=bind=="" ? "127.0.0.1" : bind
   if lobby!="" {
      if endpoints.len>1 { fault="Set only the lobby host in NY_LAN_PEERS" return }
      room=net.lobby(port,ip,lobby,endpoints.len==0 ? [] : endpoints[0])
   } else { room=net.open(port,endpoints,ip) }
   if room.len==0 { fault="Could not open LAN session" return }
   _ghosts=cmn.env_truthy("NY_LAN_GHOSTS")
   _building=cmn.env_truthy("NY_LAN_BUILD")
   enabled=cmn.env_truthy("NY_LAN_VOICE")
   fault=""
}

fn _zone(str spec) int {
   spec==route.lab ? 1 : (spec==route.park ? 2 : (spec==route.quarry ? 3 : 0))
}

fn _send_stroke(dict state,int zone) {
   def row=state["lan_stroke"]
   state.remove("lan_stroke")
   def aim=row[1]
   if zone==2 && aim.get("sculpt",false) {
      _=net.enqueue(room,zone,to_str(row[0])+" "+to_str(int(1000.0*float(aim["point"][0])))+" "+to_str(int(1000.0*float(aim["point"][2])))+" "+to_str(int(1000.0*float(aim["radius"]))))
   } elif zone==3 && aim.get("world",false) {
      mut str data=to_str(row[0])+" "+to_str(row[2])+" "+to_str(row[3])+" "+to_str(row[4])
      for point in [aim["cell"],aim["next"]] { for value in point { data+=" "+to_str(value) } }
      _=net.enqueue(room,zone,data)
   }
}

fn _apply_stroke(dict state,dict b,int zone,str stroke) bool {
   if !_building || stroke=="" || (zone!=2 && zone!=3) { return false }
   def fields=stroke.split(" ")
   if fields.len!=(zone==2 ? 4 : 10) { return false }
   mut list n=[]
   for token in fields {
      if token.len<1 || token.len>9 { return false }
      def int a=token.atoi()
      if to_str(a)!=token { return false }
      n=n.append(a)
   }
   def int action=int(n[0])
   if action!=1 && action!=2 && !(action==4 && zone==2) { return false }
   if zone==2 {
      if n[3]<100 || n[3]>16000 { return false }
      def target={"sculpt":true,"point":[float(n[1])*0.001,0.0,float(n[2])*0.001],"radius":float(n[3])*0.001}
      if !sculpt.apply(state.get("tree",0),target,action==4 ? 0.0 : (action==1 ? -0.55 : 0.55)) { return false }
      _=sculpt.carry(state["tree"],b)
      return true
   }
   if n[1]<0 || n[1]>=stamps.tools.len || n[2]<1 || n[2]>255 || n[3]<1 || n[3]>3 { return false }
   ;; Recast a short ray onto the exact shared face. Only the terrain
   ;; brush can authorize and commit an edit on this machine.
   def hit=[n[4],n[5],n[6]],next=[n[7],n[8],n[9]]
   def origin=[0.0,0.0,0.0],dir=[0.0,0.0,0.0]
   mut f64 distance=0.0
   for i in range(3) {
      def f64 delta=float(hit[i])-float(next[i])
      distance+=abs(delta)
      dir[i]=delta
      origin[i]=0.5*(float(next[i])+0.5)+(i==1 ? terrain.SEA : 0.0)
      if abs(float(origin[i]))>500000.0 { return false }
   }
   if distance!=1.0 { return false }
   def aim=terrain.aim(origin,dir,0.49)
   if aim.get("cell",[])!=hit || aim.get("next",[])!=next { return false }
   terrain.brush(stamps.tools[int(n[1])],action==2,int(n[2]),b,int(n[3]))
}

fn update(any scene,bool held,f64 dt,f64 volume) {
   if room.len==0 { return }
   if !is_dict(scene) || !scene.get("play_view",false) {
      voice.silence(mic) speaking=false
      return
   }
   def b=scene.get("physics",{}).get("player",{})
   if !b.contains("x") { voice.silence(mic) speaking=false return }
   def pos=[b["x"],b["y"],b["z"]]
   def int zone=_zone(scene.get("procedural_spec",""))
   def state=scene["physics"]
   def bool driving=zone==1 && state.get("driving",false)
   def f64 yaw=driving ? float(state.get("race_yaw",0.0)) : float(b.get("yaw",0.0))
   state["lan_active"]=true
   state["lan_build"]=_building
   if state.contains("lan_stroke") { _send_stroke(state,zone) }
   net.publish(room,0,int(state.get("race_track",0)),int(state.get("race_sector",0)),int(state.get("race_ticks",0)),int(state.get("race_best",0)),driving)
   net.tick(room,zone,pos,yaw,dt)
   _track=int(state.get("race_track",0))
   _ticks=driving && int(state.get("race_sector",0))>0 ? int(state.get("race_ticks",0)) : -1
   for peer in room["remote"] {
      def game=peer["game"]
      if _ghosts {
         if zone!=1 || peer["zone"]!=1 || game.len!=6 || game[5]!=1 {
            rival.cancel(peer.get("rival",0))
         } elif peer["stamp"]!=peer.get("sampled",0) {
            if !peer.contains("rival") { peer["rival"]=rival.create() peer["ghost"]=[0.0,0.0,0.0,0.0] }
            peer["sampled"]=peer["stamp"]
            rival.observe(peer["rival"],int(game[1]),int(game[2]),int(game[3]),int(game[4]),peer["target"])
         }
      }
      if peer["zone"]!=zone { continue }
      def str stroke=net.consume(peer)
      if stroke!="" && _building && !_apply_stroke(state,b,zone,stroke) { fault="Shared edit blocked locally" }
   }
   if enabled {
      _=voice.capture(mic,room,held && zone>0)
      speaking=bool(mic.get("input",0))
      voice.playback(room,zone,pos,yaw,volume)
   }
}

fn draw(str spec,list world) {
   if room.len==0 { return }
   gfx.set_model_matrix(world)
   gfx.set_unlit(true)
   for peer in net.peers(room,_zone(spec)) {
      if _ghosts && _ticks>=0 && peer.get("rival",0) && rival.sample(peer["rival"],_track,_ticks,peer["ghost"]) {
         def run=peer["ghost"]
         def f64 gx=float(run[0]),gy=float(run[1]),gz=float(run[2]),yaw=float(run[3])*0.01745329252
         def f64 sx=sin(yaw),cz=cos(yaw)
         def ink=[0.85,0.45,0.96]
         for side in [-0.88,0.88] {
            def f64 rx=gx+float(side)*cz,rz=gz+float(side)*sx
            solid.line([rx-1.9*sx,gy,rz+1.9*cz],[rx+1.9*sx,gy,rz-1.9*cz],ink,0.035)
            solid.line([gx+2.2*sx,gy,gz-2.2*cz],[rx+1.9*sx,gy,rz-1.9*cz],ink,0.035)
         }
      }
      def p=peer["p"]
      def f64 x=float(p[0]),y=float(p[1]),z=float(p[2]),a=float(p[3])*0.01745329252
      def f=[sin(a),0.0,-cos(a)],r=[cos(a),0.0,sin(a)],u=[0.0,1.0,0.0]
      def tint=int(peer["id"])%2==1 ? [0.20,0.83,0.94] : [1.0,0.56,0.19]
      def game=peer["game"]
      if game.len==6 && game[5]==1 {
         solid.box([x,y,z],r,u,f,1.82,0.58,4.0,tint)
         solid.box([x,y+0.48,z],r,u,f,1.50,0.40,2.1,[0.10,0.18,0.24])
         continue
      }
      solid.box([x,y+1.12,z],r,u,f,0.49,0.68,0.31,tint)
      solid.box([x,y+1.64,z],r,u,f,0.34,0.34,0.34,tint)
      solid.box([x+0.17*f[0],y+1.65,z+0.17*f[2]],r,u,f,0.30,0.11,0.04,[0.09,0.13,0.21])
      for s in [-0.13,0.13] {
         solid.box([x+s*r[0],y+0.4,z+s*r[2]],r,u,f,0.20,0.78,0.26,[0.22,0.29,0.39])
      }
   }
   solid.flush()
}

fn hud(any font) {
   if room.len==0 && fault=="" { return }
   mut str label=fault
   if room.len>0 {
      def int here=net.peers(room,room["zone"]).len
      label="LAN  "+to_str(here)+" nearby"+(fault=="" ? "" : "   "+fault)
      if enabled {
         label+=mic.get("blocked",false) ? "   Mic unavailable" : (speaking ? "   Mic live" : "   Hold I to talk")
      }
   }
   _=gfx.draw_text(font,label,18.0,58.0,speaking ? [1.0,0.65,0.24,1.0] : [0.65,0.94,1.0,1.0])
}

fn panel() {
   if room.len==0 { return }
   if room["socket"].contains("lobby") { gui.text(room["socket"]["hosting"] ? "Hosting LAN lobby" : "LAN lobby") }
   for p in room["remote"] {
      def str id=to_str(p["id"])
      gui.text("Peer "+id+(p["zone"]<0 ? "   offline" : "   online"))
      def race=p["game"]
      if p["zone"]==1 && race.len==6 && race[5]==1 {
         gui.text("Sector "+to_str(race[2])+"/12    Best "+to_str(int(race[4])/24)+" tenths")
      }
      if enabled {
         gui.same_line()
         if gui.button("peer_mute_"+id,p["mute"] ? "Unmute" : "Mute") { net.mute(room,p["id"],!p["mute"]) }
      }
   }
}
