use core
use core.os.net.lan as lan
use core.os.net.presence as game
use core.os.net.socket as net
use core.str (repeat)

def s=lan.host(0,"127.0.0.1",2)
assert(s.contains("fd"),"loopback server")
def a=lan.client("127.0.0.1",s["port"]),b=lan.client("127.0.0.1",s["port"])
assert(lan.send(a,1,"left") && lan.send(b,1,"right"),"two inputs")
def inputs=lan.poll(s,8,200)
assert(inputs.len==2 && inputs[0]["peer"]!=inputs[1]["peer"],"different peers")
assert(lan.broadcast(s,"tick 1")==2,"fan out state")
for peer in [a,b] {
   def events=lan.poll(peer,1,200)
   assert(events.len==1 && events[0]["data"]=="tick 1","one snapshot")
}

for wire in ["NY1 1 stale","NY1 xyz bad",repeat("x",1300)] {
   _=net.udp_sendto(a["fd"],"127.0.0.1",s["port"],wire)
}

assert(lan.poll(s,4,200).len==0 && !lan.send(a,1,repeat("x",1185)),"drop stale and oversized")
assert(lan.send(a,1,"new") && lan.poll(s,1,200)[0]["sequence"]==2,"survives malformed packets")
def c=lan.client("127.0.0.1",s["port"])
assert(lan.send(c,1,"join") && lan.poll(s,1,200).len==0,"full host")
s["peers"][0]["seen"]= -31000000000
assert(lan.poll(s).len==0 && s["peers"].len==1,"idle peer expiry")
assert(lan.send(c,1,"join") && lan.poll(s,1,200)[0]["peer"]==3,"fresh id on rejoin")
for peer in [a,b,c,s] {
   lan.close(peer) lan.close(peer)
   assert(lan.poll(peer).len==0 && !lan.send(peer,1,"closed"),"closed endpoint")
}

def ip="127.0.0.1"
assert(lan.mesh(0,[[ip,10],[ip,10]]).len==0,"reject duplicate peers")
def first=lan.host(),second=lan.host()
def one=first["port"],two=second["port"]
lan.close(first) lan.close(second)
def left=game.open(one,[[ip,two]]),right=game.open(two,[[ip,one]])
assert(left.len>0 && right.len>0,"direct peers")
def x=[0.0,0.0,0.0],y=[2.5,0.0,-0.5]
game.tick(left,1,x,0.0,0.016)
game.tick(right,1,y,90.0,0.016,100)
game.tick(left,1,x,0.0,0.016,100)
def other=game.peers(right,1)[0]
assert(game.peers(left,1)[0]["p"]==[2.5,0.0,-0.5,90.0] && game.peers(right,2).len==0,"same world")
def frame=repeat("\x00A\x00B",160)
assert(game.talk(left,false,frame)==0 && game.talk(left,true,"bad")==0,"push to talk gate")
assert(game.talk(left,true,frame)==1,"voice sent")
game.tick(right,1,y,90.0,0.016,100)
assert(game.listen(other)==frame && game.listen(other)=="","binary voice delivered once")
for j in range(8) { _=game.talk(left,true,frame) }
game.tick(right,1,y,90.0,0.016,100)
assert(other["voice"].len==5,"bounded jitter queue")
game.mute(right,1)
_=game.talk(left,true,frame)
game.tick(right,1,y,90.0,0.016,100)
assert(game.listen(other)=="","mute clears pending voice")
game.tick(left,2,x,0.0,0.016)
assert(game.talk(left,true,frame)==0,"zone change stops voice")
assert(game.spatial(x,0.0,y)[1]>0.9 && game.spatial(x,0.0,y,1.0)[0]==0.0,"proximity and pan")
game.close(left) game.close(right)
print("LAN-GAME-OK")
