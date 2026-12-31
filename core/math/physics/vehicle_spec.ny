;; SI parameters. File decoding and validation stay outside the fixed-step loop.
module core.math.physics.vehicle_spec *
use core
use core.os (file_read,path_resolve_repo_asset)
use core.math.parse.data.json (json_try_decode_bounded)
use core.math.physics.bvh (write_f,read_f)

def int START=480
def int BODY=600
def int BALLS=14
def int MASS=480
def int HEIGHT=481
def int WHEEL_R=482
def int WHEEL_W=483
def int BASE_F=484
def int BASE_R=485
def int TRACK_F=486
def int TRACK_R=487
def int TRAVEL=488
def int SPRING=489
def int DAMP_IN=490
def int DAMP_OUT=491
def int RUBBER=492
def int ROLL_F=493
def int ROLL_R=494
def int REST_LEN=495
def int RISE=496
def int IX=497
def int IY=498
def int IZ=499
def int STOP_RATE=500
def int GRIP=501
def int PEAK_LONG=502
def int PEAK_SIDE=503
def int WHEEL_I=504
def int SHAPE_B=505
def int SHAPE_C=506
def int RELAXATION=507
def int LATERAL=508
def int SENSITIVITY=509
def int HANDBRAKE=510
def int IDLE=511
def int REDLINE=512
def int ENGINE_I=513
def int FINAL_DRIVE=514
def int EFFICIENCY=515
def int REVERSE=516
def int SHIFT_TIME=517
def int CLUTCH=518
def int ENGINE_DRAG=519
def int ENGINE_VISCOUS=520
def int BOOST_PA=521
def int SPOOL=522
def int FRONT_SHARE=523
def int DIFF=524
def int VISCOSITY=525
def int CENTER=526
def int BRAKES=527
def int BIAS=528
def int STEER_LOCK=529
def int STEER_RATE=530
def int STEER_FALLOFF=531
def int ABS_ON=532
def int TCS_ON=533
def int ESC_ON=534
def int COUNTER=535
def int ABS_SLIP=536
def int TCS_SLIP=537
def int ESC_YAW=538
def int AREA=539
def int CD=540
def int DOWNFORCE=541
def int AERO_FRONT=542
def int DISPLACEMENT=543
def int WATER_DRAG=544
def int DRY_TIME=545
def int METAL=546
def int IMPACT_LIMIT=547
def int VERTICAL_RATE=548
def int BUMP_KNEE=549
def int MOTORCYCLE=550
def int CRAWLER=551
def list fields=["mass", "com_height", "radius", "width", "front", "rear", "half_track_f", "half_track_r", "travel", "spring", "bump_damping", "rebound_damping", "stop_fraction", "roll_f", "roll_r", "rest", "roll_center", "ix", "iy", "iz", "stop_rate", "grip", "peak_long", "peak_side", "wheel_i", "shape_b", "shape_c", "relaxation", "lateral", "sensitivity", "handbrake", "idle", "redline", "engine_i", "final_drive", "efficiency", "reverse", "shift_time", "clutch", "engine_drag", "engine_viscous", "boost_pa", "spool", "front_share", "diff", "viscosity", "center", "brakes", "bias", "steer_lock", "steer_rate", "steer_falloff", "abs_on", "tcs_on", "esc_on", "counter", "abs_slip", "tcs_slip", "esc_yaw", "area", "cd", "downforce", "aero_front", "displacement", "water_drag", "dry_time", "metal", "impact_limit", "vertical_rate", "bump_knee"]

fn source(str file) str {
   match file_read(path_resolve_repo_asset(file)) {
      ok(text) -> { if text.len<=65536 { return text } }
      err(e) -> { _=e }
   }
   ""
}

fn parse(str text) dict {
   if text.len==0 || text.len>65536 { return {} }
   def result=json_try_decode_bounded(text,8)
   if result.get("ok",false) && is_dict(result.get("value",nil)) { return result["value"] }
   {}
}

fn load(str file) dict { parse(source(file)) }

fn numeric(any x) bool { (is_float(x) || is_int(x)) && float(x)> -1e8 && float(x)<1e8 }

;; Index by material ID. Entries are grip, peak width, rolling resistance,
;; damping factor and yielding depth in metres.
def int SURFACE=656
def list materials=["asphalt","wet","gravel","dirt","mud","snow","ice","grass","sand"]

fn surface(ptr v,int w) int {
   def int n=int(read_f(v,w+29))
   SURFACE+5*(n>=0 && n<9 ? n : 0)
}

def int GEARS=702
def int CURVE=716
def f64 RPM=9.549296585513721

fn valid(dict data) bool {
   for key in fields {
      def x=data.get(key,nil)
      if !numeric(x) { return false }
      if key=="rear" { if float(x)>=0.0 { return false } }
      elif float(x)<0.0 { return false }
   }
   for key in ["vertical_rate","bump_knee","idle","engine_i","shift_time","final_drive","steer_lock","area","dry_time","impact_limit","peak_long", "peak_side", "wheel_i", "relaxation", "lateral","mass","com_height","radius","width","front","half_track_f","half_track_r","spring","rest","ix","iy","iz"] {
      if float(data[key])<0.001 { return false }
   }
   if float(data["rest"])>=float(data["travel"]) || float(data["stop_fraction"])>=1.0 { return false }
   def f64 x=float(data["ix"]),y=float(data["iy"]),z=float(data["iz"])
   if x+y<=z || x+z<=y || y+z<=x { return false }
   for key in ["aero_front","front_share","efficiency","bias","abs_on","tcs_on","esc_on"] {
      if float(data[key])>1.0 { return false }
   }
   if float(data["idle"])>=float(data["redline"]) || float(data["diff"])>2.0 { return false }
   if float(data["diff"])!=float(int(data["diff"])) || float(data["steer_lock"])>=1.55 || float(data["sensitivity"])>1.0 { return false }
   def ratios=data.get("ratios",nil),curve=data.get("torque_nm",nil)
   if !is_list(ratios) || ratios.len<1 || ratios.len>12 || !is_list(curve) || curve.len<2 || curve.len>40 { return false }
   for n in ratios { if !numeric(n) || float(n)<=0.0 { return false } }
   mut f64 last= -1.0
   for pair in curve {
      if !is_list(pair) || pair.len!=2 || !numeric(pair[0]) || !numeric(pair[1]) || float(pair[0])<=last { return false }
      last=float(pair[0])
   }
   def table=data.get("surfaces",nil)
   if !is_dict(table) { return false }
   for key in materials {
      def row=table.get(key,nil)
      if !is_list(row) || row.len!=5 { return false }
      for n in row { if !numeric(n) || float(n)<0.0 { return false } }
      if float(row[1])<0.01 { return false }
   }
   def shape=data.get("body",[])
   if !is_list(shape) || shape.len!=BALLS { return false }
   for ball in shape {
      if !is_list(ball) || ball.len!=4 { return false }
      for n in ball { if !numeric(n) { return false } }
      if float(ball[3])<=0.0 { return false }
   }
   true
}

fn apply(ptr v,dict data) bool {
   if !v || !valid(data) { return false }
   def bool moto=data.get("exterior",false)=="moto"
   write_f(v,MOTORCYCLE,moto ? 1.0 : 0.0)
   def bool truck=data.get("exterior",false)=="crawler"
   write_f(v,CRAWLER,truck ? 1.0 : 0.0)
   mut int slot=START
   for key in fields { write_f(v,slot,float(data.get(key,0.0))) slot+=1 }
   write_f(v,IDLE,read_f(v,IDLE)/RPM) write_f(v,REDLINE,read_f(v,REDLINE)/RPM)
   slot=GEARS
   write_f(v,slot,float(data["ratios"].len))
   for n in data["ratios"] { slot+=1 write_f(v,slot,float(n)) }
   slot=CURVE
   write_f(v,slot,float(data["torque_nm"].len))
   for pair in data["torque_nm"] {
      write_f(v,slot+1,float(pair[0])/RPM) write_f(v,slot+2,float(pair[1])) slot+=2
   }
   slot=SURFACE
   for key in materials {
      for n in data["surfaces"].get(key,[]) { write_f(v,slot,float(n)) slot+=1 }
   }
   for i in range(BALLS) {
      for j in range(4) { write_f(v,BODY+4*i+j,float(data["body"][i][j])) }
   }
   true
}
