;; Persistent native plug-in settings. Validation never opens a binary.
module core.os.sound.daw.plugin.config(valid,limit)
use core

def int limit=8
def int max_points=128

fn _automation(any data) bool {
   if !is_dict(data) { return false }
   if data.len==0 { return true }
   def id=data.get("id")
   def points=data.get("points")
   if !is_int(id) || id<0 || id>=4294967295 ||
   !is_list(points) || points.len<1 || points.len>max_points { return false }
   mut f64 previous= -1.0
   for point in points {
      if !is_list(point) || point.len!=2 ||
      !(is_int(point[0]) || is_float(point[0])) || !(is_int(point[1]) || is_float(point[1])) { return false }
      def f64 time=float(point[0])
      def f64 value=float(point[1])
      if (previous<0.0 && time!=0.0) || !(time>=0.0 && time<=600.0 && time>previous) || !(value>= -1.0e12 && value<=1.0e12) { return false }
      previous=time
   }
   true
}

fn valid(any settings) bool {
   if !is_list(settings) || settings.len>limit { return false }
   mut int i=0
   mut int destination=-1
   mut int prior=0
   mut int run=0
   mut int used=0
   for entry in settings {
      if !is_dict(entry) { return false }
      def file=entry.get("file")
      def id=entry.get("id")
      def state=entry.get("state","")
      def track=entry.get("track",-1)
      def lane=entry.get("effect_track",-1)
      def wet=entry.get("wet",1.0)
      def group=entry.get("parallel",0)
      if !is_str(file) || !is_str(id) || !is_str(state) ||
      file.len==0 || file.len>4096 || id.len==0 || id.len>512 || state.len>4096 ||
      !is_int(track) || track< -1 || track>=6 || (i>0 && track>=0) ||
      !is_int(lane) || lane< -1 || lane>=6 || (lane>=0 && track>=0) ||
      !is_int(group) || group<0 || group>limit || (group>0 && track>=0) ||
      !(is_int(wet) || is_float(wet)) || !(float(wet)>=0.0 && float(wet)<=1.0) { return false }
      if !endswith(file,".clap") && !(endswith(file,".vst3") && id.len==32 && state=="" && track== -1 && lane== -1) { return false }
      def automation=entry.get("automation",{})
      if !_automation(automation) || (track>=0 && automation.len>0) { return false }
      if group>0 && group==prior && lane!=destination { return false }
      if group!=prior {
         if prior>0 && run<2 { return false }
         if group>0 {
            if (used&(1<<group))!=0 { return false }
            used=used|(1<<group)
         }
         prior=group
         destination=lane
         run=0
      }
      run+=1
      i+=1
   }
   prior==0 || run>=2
}
