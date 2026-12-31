;; A real loopback outage with the same two pinned endpoints. Both edits
;; must be replayed once, in order, while race state uses the latest pose.
use core
use core.os.net.lan as lan
use core.os.net.presence as net

fn pump(dict a,dict b,int zone) {
   a["next"]=0
   net.tick(a,zone,[0.0,1.0,0.0],0.0,0.05)
   net.tick(b,zone,[0.0,1.0,0.0],0.0,0.05,10)
}

fn rejoin(int zone,str first,str second) {
   def a=lan.host(),b=lan.host()
   assert(a.len>0 && b.len>0,"loopback sockets")
   def one=a["port"],two=b["port"]
   lan.close(a) lan.close(b)
   def left=net.open(one,[["127.0.0.1",two]]),right=net.open(two,[["127.0.0.1",one]])
   pump(left,right,zone) pump(right,left,zone)
   net.close(right)
   def peer=left["remote"][0]
   peer["stamp"]= -2000000000
   left["socket"]["peers"][0]["seen"]= -2000000000
   net.tick(left,zone,[0.0,1.0,0.0],0.0,0.05)
   assert(net.peers(left,zone).len==0,"absent pose hidden")
   assert(net.enqueue(left,zone,first)==1 && net.enqueue(left,zone,second)==1,"queue while disconnected")
   def fresh=net.open(two,[["127.0.0.1",one]])
   net.publish(left,3,1,7,800,1020,true)
   for i in range(6) { pump(fresh,left,zone) pump(left,fresh,zone) }
   def other=fresh["remote"][0]
   assert(net.consume(other)==first && net.consume(other)==second && net.consume(other)=="","ordered exactly once")
   assert(peer["outbox"].len==0 && other["game"]==[3,1,7,800,1020,1],"acknowledged and latest race")
   net.close(left) net.close(fresh)
}

rejoin(2,"1 20000 30000 4000","4 20000 30000 4000")
rejoin(3,"1 0 2 1 4 5 6 4 6 6","2 0 3 1 4 5 6 4 6 6")
print("REJOIN-OK")
