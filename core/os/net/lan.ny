;; Latest-state datagrams for trusted LAN games. No background threads.
module core.os.net.lan(host,client,mesh,lobby,announce,poll,send,broadcast,close)
use core
use core.os.net.socket as net
use core.os.clock (monotonic_ns)
use core.str (startswith,_substr,split)

fn host(int port=0,str ip="127.0.0.1",int limit=8) dict {
   "Listen on a local IPv4 interface. Empty result on failure. The caller owns close."
   if limit<1 || limit>64 { return {} }
   def fd=net.udp_bind(ip,port)
   if fd<0 { return {} }
   def bound=net.socket_bound_port(fd)
   if bound<1 { _=net.close_socket(fd) return {} }
   {"fd":fd,"port":bound,"limit":limit,"peers":[],"server":true,"next":1}
}

fn _peer(str ip,int port,int id,int now) dict {
   {"ip":ip,"port":port,"id":id,"seen":now,"out":0,"in":0}
}

fn mesh(int port,list endpoints,str ip="127.0.0.1") dict {
   "Bind one symmetric UDP peer and pin the allowed [IPv4, port] destinations in list order."
   if endpoints.len<1 || endpoints.len>16 { return {} }
   mut peers=[]
   for endpoint in endpoints {
      if !is_list(endpoint) || endpoint.len!=2 || !is_str(endpoint[0]) || !is_int(endpoint[1]) { return {} }
      def str addr=endpoint[0]
      def int remote=endpoint[1]
      if remote<1 || remote>65535 || net.ipv4_parse(addr)==0 || net.ipv4_format(net.ipv4_parse(addr))!=addr ||
      (ip==addr && port==remote) { return {} }
      for p in peers { if p["ip"]==addr && p["port"]==remote { return {} } }
      peers=peers.append(_peer(addr,remote,peers.len+1,monotonic_ns()))
   }
   def s=host(port,ip,peers.len)
   if !s.contains("fd") { return {} }
   s["server"]=false s["peers"]=peers
   s
}

fn lobby(int port,str ip,str name,list server=[]) dict {
   "Trusted private LAN only. Empty server opens a rendezvous host. Otherwise pin the host and accept its room roster."
   if name.len<1 || name.len>24 || split(name," ").len!=1 || (server.len!=0 && server.len!=2) { return {} }
   def socket=server.len==0 ? host(port,ip,8) : mesh(port,[server],ip)
   if !socket.contains("fd") { return {} }
   socket["server"]=false socket["limit"]=8
   socket["lobby"]="NYL1 "+name
   socket["hosting"]=server.len==0 socket["refresh"]=0
   socket
}

fn announce(dict s,int now) {
   if !s.contains("lobby") || now<int(s["refresh"]) || int(s["fd"])<0 { return }
   s["refresh"]=now+1000000000
   def peers=s["peers"]
   if !s["hosting"] {
      def host=peers[0]
      _=net.udp_sendto(s["fd"],host["ip"],host["port"],s["lobby"])
      return
   }
   for dst in peers {
      if now-int(dst["seen"])>3000000000 { continue }
      for src in peers {
         if dst["id"]==src["id"] || now-int(src["seen"])>3000000000 { continue }
         _=net.udp_sendto(s["fd"],dst["ip"],dst["port"],s["lobby"]+" "+src["ip"]+" "+to_str(src["port"]))
      }
   }
}

fn _discover(dict s,dict packet,int now) {
   if packet["data"].len>56 || s["peers"].len>=8 { return }
   mut str ip=packet["ip"]
   mut int port=packet["port"]
   def peers=s["peers"]
   if s["hosting"] {
      if !eq(packet["data"],s["lobby"]) { return }
   } else {
      if !eq(ip,peers[0]["ip"]) || port!=peers[0]["port"] || !startswith(packet["data"],s["lobby"]+" ") { return }
      def words=split(packet["data"]," ")
      if words.len!=4 || words[3].len>5 { return }
      ip=words[2] port=words[3].atoi()
      if to_str(port)!=words[3] { return }
   }
   if port<1 || port>65535 || net.ipv4_parse(ip)==0 || net.ipv4_format(net.ipv4_parse(ip))!=ip { return }
   def octets=split(ip,".")
   if octets.len!=4 { return }
   def int a=octets[0].atoi(),b=octets[1].atoi()
   if a!=127 && a!=10 && !(a==192 && b==168) && !(a==172 && b>=16 && b<=31) { return }
   for peer in peers { if eq(peer["ip"],ip) && peer["port"]==port { return } }
   s["peers"]=peers.append(_peer(ip,port,peers.len+1,now))
   s["refresh"]=0
}

fn client(str ip,int port) dict {
   "Local endpoint pinned to a single host. Send input to peer 1."
   mesh(0,[[ip,port]],"0.0.0.0")
}

fn close(dict s) {
   def int fd=int(s.get("fd",-1))
   if fd>=0 {
      s["fd"]= -1
      s["peers"]=[]
      _=net.close_socket(fd)
   }
}

fn _send(int fd,dict p,str data) bool {
   if data.len==0 || data.len>1184 { return false }
   def int seq=int(p["out"])+1
   def str wire="NY1 "+to_str(seq)+" "+data
   if net.udp_sendto(fd,p["ip"],p["port"],wire)!=wire.len { return false }
   p["out"]=seq
   true
}

fn send(dict s,int id,str data) bool {
   "Send one complete input or state sample to a known endpoint."
   for p in s.get("peers",[]) {
      if p["id"]==id { return _send(s["fd"],p,data) }
   }
   false
}

fn broadcast(dict s,str data) int {
   mut n=0
   for p in s.get("peers",[]) { if _send(s["fd"],p,data) { n+=1 } }
   n
}

fn _accept(dict s,dict packet,int now) dict {
   def str wire=packet["data"]
   if wire.len<7 || wire.len>1200 || !startswith(wire,"NY1 ") { return {} }
   mut int at=4,seq=0
   while at<wire.len && load8(wire,at)!=32 {
      def int digit=load8(wire,at)-48
      if digit<0 || digit>9 || at>=15 { return {} }
      seq=seq*10+digit
      at+=1
   }
   if seq==0 || at+1>=wire.len || wire.len-at-1>1184 { return {} }
   def ip=packet["ip"],port=packet["port"]
   mut peers=s["peers"]
   mut dict peer={}
   for p in peers {
      if p["ip"]==ip && p["port"]==port { peer=p break }
   }
   if !peer.contains("id") {
      if !s["server"] || peers.len>=s["limit"] { return {} }
      peer=_peer(ip,port,s["next"],now)
      s["next"]=int(s["next"])+1
      s["peers"]=peers.append(peer)
   }
   ;; A pinned endpoint can restart with its counter back at one.
   ;; Permit a new presence stream only after the old lease has expired.
   if seq<=int(peer["in"]) {
      if s["server"] || now-int(peer["seen"])<1500000000 ||
      !startswith(_substr(wire,at+1,wire.len),"P ") { return {} }
   }
   peer["in"]=seq peer["seen"]=now
   {"peer":peer["id"],"sequence":seq,"data":_substr(wire,at+1,wire.len)}
}

fn poll(dict s,int budget=16,int wait_ms=0) list {
   "Drain at most 64 datagrams per tick. The optional wait applies only to the first read."
   def int fd=int(s.get("fd",-1))
   if fd<0 || budget<1 || wait_ms<0 || wait_ms>1000 { return [] }
   def int now=monotonic_ns()
   if s["server"] {
      def peers=s["peers"]
      mut i=peers.len
      while i>0 {
         i-=1
         if now-int(peers[i]["seen"])>30000000000 {
            peers[i]=peers[peers.len-1]
            _=peers.pop()
         }
      }
   }
   mut events=[]
   for i in range(min(64,budget)) {
      def packet=net.udp_recvfrom_info(fd,1201,i==0 ? wait_ms : 0)
      if !packet["ok"] { break }
      if s.contains("lobby") && startswith(packet["data"],"NYL1 ") { _discover(s,packet,now) continue }
      def event=_accept(s,packet,now)
      if event.contains("peer") { events=events.append(event) }
   }
   events
}
