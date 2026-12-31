;; Every number of a car that can be turned while driving it: the rows of the
;; Handling panel, what each stood at when the car was fetched, and the small
;; file that remembers the ones moved away from there. Physics reads its own
;; slots; the camera and the sound read `feel`.
module core.os.render.viewer.play.museum.cartune(ROWS,capture,value,nudge,back,back_all,changed,share,shown,feel,save,tick)
use core
use core.str as str
use core.common as cmn
use core.os (file_read)
use core.os.path as path
use core.math (abs)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render.viewer.base.shared.sessionfile as sessionfile

;; [name, slot, least, most, step, kind, section, what it does]. Kinds: "x"
;; a share of the car's own figure, "%" a plain share, "cm", "on" a switch,
;; "feel" a share that belongs to the driver and not to the car.
;; Built on first use: the slots come from other modules, which are not ready
;; while this one loads.
mut list _rows=[]

fn ROWS() list {
   if _rows.len==0 { _rows=[
         ["Springs",spec.SPRING,0.4,2.5,0.05,"x","Suspension","Stiffer springs lean and dive less and ride rougher."],
         ["Bump damping",spec.DAMP_IN,0.2,3.0,0.05,"x","Suspension","How hard a wheel is held on its way up."],
         ["Rebound damping",spec.DAMP_OUT,0.2,3.0,0.05,"x","Suspension","How hard a wheel is held on its way down."],
         ["Bump stops",spec.STOP_RATE,0.2,3.0,0.1,"x","Suspension","The rubber that takes the last of a landing."],
         ["Front bar",spec.ROLL_F,0.0,3.0,0.05,"x","Suspension","More holds the nose flat and makes it push wide."],
         ["Rear bar",spec.ROLL_R,0.0,3.0,0.05,"x","Suspension","More holds the tail flat and lets it step out."],
         ["Ride height",car.TUNE+4,-0.10,0.08,0.01,"cm","Suspension","How far the body sits above its usual height."],
         ["Grip",car.TUNE,0.4,1.8,0.05,"%","Tyres","Every tyre, on every surface."],
         ["Side grip",spec.LATERAL,0.5,1.6,0.05,"x","Tyres","Cornering against pulling and stopping."],
         ["Slip angle",spec.PEAK_SIDE,0.5,2.5,0.05,"x","Tyres","How far a tyre can point off before it lets go. More is gentler."],
         ["Wheelspin",spec.PEAK_LONG,0.5,2.5,0.05,"x","Tyres","How much spin a tyre takes before it lets go."],
         ["Tyre response",spec.RELAXATION,0.2,3.0,0.1,"x","Tyres","Road a tyre rolls before it answers. Less is sharper."],
         ["Load feel",spec.SENSITIVITY,0.0,3.0,0.1,"x","Tyres","How much grip a heavily loaded tyre gives up."],
         ["Steering lock",spec.STEER_LOCK,0.5,1.6,0.05,"x","Steering","How far the front wheels turn."],
         ["Steering speed",car.TUNE+6,0.3,2.5,0.05,"%","Steering","How quickly the wheel follows the keys or the stick."],
         ["High speed calm",spec.STEER_FALLOFF,0.0,4.0,0.1,"x","Steering","How much lock is taken away as the car goes faster."],
         ["Countersteer",spec.COUNTER,0.0,2.0,0.05,"x","Steering","How far the wheels turn into a slide by themselves."],
         ["Drift help",car.TUNE+5,0.0,2.0,0.05,"%","Steering","How firmly a handbrake slide is held at the angle you steer."],
         ["Power",car.TUNE+1,0.3,2.5,0.05,"%","Engine","Everything the engine gives."],
         ["Boost",car.SETUP,0.0,2.0,0.05,"%","Engine","Turbo pressure, where there is a turbo."],
         ["Spool",car.SETUP+1,0.3,3.0,0.1,"%","Engine","How quickly the turbo wakes up."],
         ["Engine braking",spec.ENGINE_DRAG,0.0,3.0,0.1,"x","Engine","How hard the engine holds back off the throttle."],
         ["Flywheel",spec.ENGINE_I,0.4,3.0,0.1,"x","Engine","A lighter one revs up and dies away faster."],
         ["Gearing",spec.FINAL_DRIVE,0.5,1.8,0.02,"x","Gearbox","Shorter pulls harder, longer goes faster."],
         ["Shift time",spec.SHIFT_TIME,0.2,3.0,0.1,"x","Gearbox","How long a gear change lasts."],
         ["Automatic",car.TUNE+3,0.0,1.0,1.0,"on","Gearbox","Off leaves every change to Z and X."],
         ["Front drive",spec.FRONT_SHARE,0.0,1.0,0.05,"%","Gearbox","Share of the drive that goes to the front wheels."],
         ["Diff lock",spec.VISCOSITY,0.0,4.0,0.1,"x","Gearbox","How firmly the two wheels of an axle turn together."],
         ["Brakes",car.SETUP+3,0.3,2.5,0.05,"%","Brakes","How hard the pedal bites."],
         ["Front brake",spec.BIAS,0.30,0.90,0.01,"%","Brakes","Share of the braking done in front."],
         ["Handbrake",spec.HANDBRAKE,0.2,3.0,0.05,"x","Brakes","How hard it holds the rear wheels."],
         ["ABS",spec.ABS_ON,0.0,1.0,1.0,"on","Aids","Keeps the wheels turning under braking."],
         ["Traction control",spec.TCS_ON,0.0,1.0,1.0,"on","Aids","Eases the throttle when the driven wheels spin."],
         ["Stability control",spec.ESC_ON,0.0,1.0,1.0,"on","Aids","Brakes single wheels to stop a spin."],
         ["Auto countersteer",car.TUNE+2,0.0,1.0,1.0,"on","Aids","Turns the wheels into a slide."],
         ["Weight",spec.MASS,0.6,1.8,0.05,"x","Body","Heavier rolls and dives more and stops later."],
         ["Downforce",spec.DOWNFORCE,0.0,6.0,0.2,"x","Body","Grip that grows with speed."],
         ["Air drag",spec.CD,0.2,3.0,0.1,"x","Body","Less raises the top speed."],
         ["Air control",car.TUNE+7,0.0,2.0,0.05,"%","Body","Steer to roll. Hold handbrake to yaw. Change pedal pressure to pitch."],
         ["Camera distance",0,0.5,2.0,0.05,"feel","Camera","How far the chase camera stays behind."],
         ["Camera height",1,0.2,2.5,0.05,"feel","Camera","How high it looks from."],
         ["Camera speed",2,0.3,2.5,0.05,"feel","Camera","How quickly it swings round behind the car."],
         ["Speed view",3,0.0,2.5,0.1,"feel","Camera","How much the view widens with speed and nitro."],
         ["Camera shake",4,0.0,2.5,0.1,"feel","Camera","Landings, blows and rough ground."],
         ["Engine sound",5,0.0,2.0,0.05,"feel","Sound","Engine and exhaust."],
         ["Tyre sound",6,0.0,2.0,0.05,"feel","Sound","Squeal, gravel and road noise."],
         ["Wind sound",7,0.0,2.0,0.05,"feel","Sound","Rush of air at speed."]] }
   _rows
}

def int FEELS=8
mut list _feel=[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0]
mut list _base=[]

;; What the file holds, by "car.setting", for every car and not just this one.
mut dict _kept={}
mut bool _read=false
mut str _car=""
mut f64 _due=0.0

fn feel(int i) f64 { "A setting of the camera (0 distance, 1 height, 2 speed, 3 view, 4 shake) or the sound (5 engine, 6 tyres, 7 wind)." float(_feel[i]) }

fn value(ptr v,int i) f64 {
   def r=ROWS()[i]
   r[5]=="feel" ? float(_feel[int(r[1])]) : read_f(v,int(r[1]))
}

fn _write(ptr v,int i,f64 x) {
   def r=ROWS()[i]
   if r[5]=="feel" { _feel[int(r[1])]=x } else { write_f(v,int(r[1]),x) }
}

fn _unit(int i) f64 { ROWS()[i][5]=="x" ? float(_base[i]) : 1.0 }

fn _set(ptr v,int i,f64 x) { def r=ROWS()[i] _write(v,i,_unit(i)*low(float(r[3]),high(float(r[2]),x))) }

fn share(ptr v,int i) f64 {
   "Where a setting stands between its least and most."
   def r=ROWS()[i]
   def f64 u=_unit(i),x=u==0.0 ? 1.0 : value(v,i)/u
   low(1.0,high(0.0,(x-float(r[2]))/(float(r[3])-float(r[2]))))
}

fn changed(ptr v,int i) bool { i<_base.len && abs(value(v,i)-float(_base[i]))>0.0005*high(1.0,abs(float(_base[i]))) }

fn shown(ptr v,int i) str {
   def str kind=to_str(ROWS()[i][5])
   def f64 x=value(v,i)
   if kind=="on" { return x>0.5 ? "On" : "Off" }
   if kind=="cm" { def f64 c= -100.0*x return (c>0.4 ? "+" : "")+to_str(int(c+(c<0.0 ? -0.5 : 0.5)))+" cm" }
   def f64 u=_unit(i)
   if u==0.0 { return "None" }
   to_str(int(100.0*x/u+0.5))+"%"
}

fn _key(int i) str {
   (ROWS()[i][5]=="feel" ? "driver" : _car)+"."+str.replace(str.lower(to_str(ROWS()[i][0]))," ","_")
}

fn _note(ptr v,int i) {
   def str at=_key(i)
   if changed(v,i) { _kept[at]=value(v,i)/(_unit(i)==0.0 ? 1.0 : _unit(i)) } elif _kept.contains(at) { _kept=dict_drop(_kept,at) }
   _due=0.8
}

fn dict_drop(dict d,str gone) dict {
   mut dict out={}
   for k in d.keys() { if k!=gone { out[k]=d[k] } }
   out
}

fn nudge(ptr v,int i,int way) {
   "One step up or down."
   def r=ROWS()[i]
   def f64 u=_unit(i)
   if u==0.0 { return }
   ;; Whole steps from zero, so 100% can always be found again. A switch
   ;; that a timer uses for more than on and off counts as on.
   def f64 step=float(r[4]),x=r[5]=="on" ? (value(v,i)>0.5 ? 1.0 : 0.0) : value(v,i)/u
   def f64 lower=x/step
   def int n=int(lower+(lower<0.0 ? -0.5 : 0.5))+(r[5]=="cm" ? -way : way)
   _set(v,i,float(n)*step)
   car.wake(v) _note(v,i)
}

fn back(ptr v,int i) { "Return one setting to what the car came with." _write(v,i,float(_base[i])) car.wake(v) _note(v,i) }

fn back_all(ptr v) { "Return every setting." for i in range(ROWS().len) { if changed(v,i) { back(v,i) } } }

fn _file() str {
   def str forced=cmn.env_trim("NY_CAR_FILE")
   if forced!="" { return forced }
   cmn.env_trim("NY_SAVE")=="0" ? "" : path.config_dir()+"/nytrix/car-setup.txt"
}

fn _load() {
   _read=true
   def str at=_file()
   if at=="" { return }
   match file_read(at) {
      ok(data) -> {
         for line in str.split(to_str(data),"\n") {
            def l=str.strip(to_str(line))
            def int eq=str.find(l,"=")
            if eq<=0 || l.len>80 { continue }
            _kept[l[0:eq]]=str.atof(l[eq+1:l.len])
         }
      }
      err(_) -> { }
   }
}

fn capture(ptr v,str name) {
   "A car was fetched: remember what it came with, then put back what was changed on it before."
   if !_read { _load() }
   _car=name _base=[]
   for i in range(ROWS().len) { _base=_base.append(ROWS()[i][5]=="feel" || int(ROWS()[i][1])==car.TUNE+3 ? 1.0 : value(v,i)) }
   for i in range(ROWS().len) {
      def str at=_key(i)
      if _kept.contains(at) { _set(v,i,float(_kept[at])) }
   }
}

fn save() {
   "Write the settings that differ from the cars' own."
   _due=0.0
   def str at=_file()
   if at=="" { return }
   mut str text=""
   for k in _kept.keys() { text=text+to_str(k)+"="+to_str(float(_kept[k]))+"\n" }
   _=sessionfile.write_text(at,text)
}

fn tick(f64 dt) { "Save a moment after the last change." if _due>0.0 { _due=_due-dt if _due<=0.0 { save() } } }
