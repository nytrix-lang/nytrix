;; Opt-in, direct presence and voice for small trusted LAN sessions.
;; The game owns its simulation. A remote pose has no authority over it.
module core.os.net.presence(open,lobby,close,tick,peers,mute,talk,listen,spatial,publish,enqueue,consume)
use core
use core.os.net.lan as lan
use core.os.clock (monotonic_ns)
use core.math (exp,sqrt,cos,sin,abs)
use core.str (startswith,_substr)

fn open(int port,list endpoints,str ip="127.0.0.1") dict {
   _room(lan.mesh(port,endpoints,ip))
}

fn lobby(int port,str ip,str name,list server=[]) dict {
   _room(lan.lobby(port,ip,name,server))
}

fn _peer(int id) dict {
   {"id":id,"stamp":0,"zone":-1,"p":[],"target":[],"voice":[],"mute":false,"game":[],"outbox":[],"accepted":0,"inbox":[]}
}

fn _room(dict socket) dict {
   if !socket.contains("fd") { return {} }
   mut remote=[]
   for peer in socket["peers"] {
      remote=remote.append(_peer(peer["id"]))
   }
   {"socket":socket,"remote":remote,"next":0,"zone":-1,"game":[],"serial":0}
}

fn close(dict room) {
   if room.contains("socket") { lan.close(room["socket"]) room["remote"]=[] }
}

fn mute(dict room,int id,bool value=true) {
   for p in room.get("remote",[]) {
      if p["id"]==id { p["mute"]=value p["voice"]=[] }
   }
}

fn talk(dict room,bool held,str pcm) int {
   "One 20 ms frame of signed little-endian 16 kHz mono PCM. Never queue unsent speech."
   if !held || pcm.len!=640 || !room.contains("socket") { return 0 }
   mut int sent=0
   def int now=monotonic_ns()
   for p in room["remote"] {
      if p["zone"]==room["zone"] && p["zone"]>=0 && now-int(p["stamp"])<1500000000 {
         if lan.send(room["socket"],p["id"],"V"+pcm) { sent+=1 }
      }
   }
   sent
}

fn listen(dict peer) str {
   "Pull one received frame. An empty string indicates silence."
   def queue=peer.get("voice",[])
   if queue.len==0 || peer.get("mute",false) { return "" }
   def first=queue[0]
   mut left=[]
   for i in range(1,queue.len) { left=left.append(queue[i]) }
   peer["voice"]=left
   first
}

fn publish(dict room,int puzzles,int track,int sector,int ticks,int best,bool driving) {
   "Small current-state extension, repeated with every pose."
   if !room.contains("socket") { return }
   if room["game"].len==0 { room["game"]=[0,0,0,0,0,0] }
   def fields=room["game"]
   fields[0]=puzzles fields[1]=track fields[2]=sector
   fields[3]=ticks fields[4]=best fields[5]=driving ? 1 : 0
}

fn enqueue(dict room,int zone,str stroke) int {
   "Queue up to 32 ordered strokes per known peer, including a temporary same-zone outage."
   if stroke.len<1 || stroke.len>240 || room.get("zone",-1)!=zone { return 0 }
   def int stamp=monotonic_ns()
   def int seq=stamp>int(room["serial"]) ? stamp : int(room["serial"])+1
   room["serial"]=seq
   mut int sent=0
   for p in room["remote"] {
      if p["zone"]!=zone || p["outbox"].len>=32 { continue }
      p["outbox"]=p["outbox"].append([seq,"E "+to_str(zone)+" "+to_str(seq)+" "+stroke])
      sent+=1
   }
   sent
}

fn consume(dict peer) str {
   def list queue=peer.get("inbox",[])
   if queue.len==0 { return "" }
   peer["inbox"]=slice(queue,1,queue.len)
   queue[0]
}

fn _control(dict room,dict p,str data,int zone) {
   if p["zone"]!=zone || data.len>280 { return }
   def words=data.split(" ")
   if words.len<3 || words[1]!=to_str(zone) || words[2].len>18 { return }
   def int seq=words[2].atoi()
   if seq<=0 || to_str(seq)!=words[2] { return }
   if words[0]=="A" {
      def q=p["outbox"]
      if q.len>0 && int(q[0][0])==seq { p["outbox"]=slice(q,1,q.len) }
   } elif words[0]=="E" && words.len>=4 {
      if seq>int(p["accepted"]) {
         if p["inbox"].len>=32 { return }
         p["inbox"]=p["inbox"].append(_substr(data,4+words[1].len+words[2].len,data.len))
         p["accepted"]=seq
      }
      _=lan.send(room["socket"],int(p["id"]),"A "+words[1]+" "+words[2])
   }
}

fn _receive(dict p,str data,int now,int zone) {
   if data.len==641 && load8(data,0)==86 {
      if p["mute"] || int(p["zone"])!=zone || now-int(p["stamp"])>=1500000000 { return }
      if p["voice"].len>=5 { _=listen(p) }
      p["voice"]=p["voice"].append(_substr(data,1,641))
      return
   }
   if data.len>132 || !startswith(data,"P ") { return }
   def words=data.split(" ")
   if words.len!=6 && words.len!=12 { return }
   mut list game=[]
   if words.len==12 {
      def bounds=[7,65535,12,10000000,10000000,1]
      for i in range(6) {
         def str token=words[6+i]
         if token.len<1 || token.len>8 { return }
         def int n=token.atoi()
         if n<0 || n>int(bounds[i]) || to_str(n)!=token { return }
         game=game.append(n)
      }
   }
   mut coords=[]
   for i in range(1,6) {
      def str t=words[i]
      if t.len<1 || t.len>9 { return }
      def int value=t.atoi()
      if to_str(value)!=t { return }
      coords=coords.append(float(value)*0.001)
   }
   def int dest=words[1].atoi()
   if dest<0 || dest>65535 || abs(float(coords[4]))>360.0 { return }
   def aim=[coords[1],coords[2],coords[3],coords[4]]
   if dest!=p["zone"] || now-int(p["stamp"])>=1500000000 {
      p["p"]=aim.clone() p["voice"]=[]
      if dest!=p["zone"] { p["outbox"]=[] p["inbox"]=[] }
   }
   p["game"]=game
   p["stamp"]=now p["zone"]=dest p["target"]=aim
}

fn tick(dict room,int zone,list pos,f64 yaw,f64 dt,int wait_ms=0) {
   "Publish at 20 Hz and interpolate remote players every local frame. Yaw is in degrees."
   if !room.contains("socket") || zone<0 || zone>65535 || pos.len!=3 { return }
   def socket=room["socket"]
   def int now=monotonic_ns()
   if now>=room["next"] || zone!=room["zone"] {
      if zone!=room["zone"] { for p in room["remote"] { p["voice"]=[] p["inbox"]=[] p["outbox"]=[] } }
      room["zone"]=zone room["next"]=now+50000000
      mut str data="P "+to_str(zone)
      for v in pos { data+=" "+to_str(int(float(v)*1000.0)) }
      data+=" "+to_str(int(yaw*1000.0)%360000)
      for value in room["game"] { data+=" "+to_str(value) }
      _=lan.broadcast(socket,data)
      for p in room["remote"] {
         if p["zone"]==zone && p["p"].len==4 && p["outbox"].len>0 { _=lan.send(socket,int(p["id"]),p["outbox"][0][1]) }
      }
   }
   lan.announce(socket,now)
   def events=lan.poll(socket,64,wait_ms)
   while room["remote"].len<socket["peers"].len {
      room["remote"]=room["remote"].append(_peer(room["remote"].len+1))
   }
   for event in events {
      def int index=int(event["peer"])-1
      if index>=0 && index<room["remote"].len {
         def p=room["remote"][index]
         def str data=event["data"]
         if startswith(data,"E ") || startswith(data,"A ") { _control(room,p,data,zone) }
         else { _receive(p,data,now,zone) }
      }
   }
   def f64 k=dt>0.0 ? 1.0-exp(-18.0*dt) : 0.0
   for p in room["remote"] {
      if p["p"].len!=4 { continue }
      if now-int(p["stamp"])>=1500000000 {
         ;; Hide stale poses but retain the last zone and edit queues.
         ;; A fresh pose from a different zone discards them above.
         p["p"]=[] p["voice"]=[]
         continue
      }
      def a=p["p"],b=p["target"]
      for i in range(4) {
         mut f64 delta=float(b[i])-float(a[i])
         if i==3 {
            while delta>180.0 { delta-=360.0 }
            while delta< -180.0 { delta+=360.0 }
         }
         a[i]=float(a[i])+k*delta
      }
   }
}

fn peers(dict room,int zone) list {
   mut out=[]
   for p in room.get("remote",[]) {
      if p["zone"]==zone && p["p"].len==4 { out=out.append(p) }
   }
   out
}

fn spatial(list listener,f64 yaw,list speaker,f64 range_m=24.0) list {
   "Gain and stereo pan for a nearby talker."
   def f64 x=float(speaker[0])-listener[0],y=float(speaker[1])-listener[1],z=float(speaker[2])-listener[2]
   def f64 d=sqrt(x*x+y*y+z*z)
   if d>=range_m { return [0.0,0.0] }
   def f64 k=1.0-d/range_m,a=yaw*0.01745329252,h=sqrt(x*x+z*z)
   [k*k,h>0.001 ? (x*cos(a)+z*sin(a))/h : 0.0]
}
