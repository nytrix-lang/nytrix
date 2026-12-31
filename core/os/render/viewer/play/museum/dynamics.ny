;; Local-space, fixed-rate Museum experiments. One lifecycle per Lab visit,
;; independent of the frame renderer. Only the nearby benches advance.
module core.os.render.viewer.play.museum.dynamics(advance,release,strike,trigger,reset,step_once,inspect,active,visible,show,debug,paused,pause,auto_drive,automatic,strength,tune,data,clock,reading,steps,ball,COLS,ROWS,LOCKS,KNOTS)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.physics.soft as xp
use core.math.physics.wavetank as tank
use core.os.render.viewer.engine.world.exhibits.plan as plan

def int COLS=17
def int ROWS=12
def int LOCKS=40
def int KNOTS=10
mut ptr _water=0,_cloth=0,_hair=0

;; When each bench was last on show, by _clock seconds. One behind a wall or
;; behind the player rests; nothing is drawn of it, so nobody sees it stop.
mut f64 _clock=0.0
mut list _shown=[-1.0,-1.0,-1.0]
mut int _near= -1,_pad=0,_visible=0,_ticks=0,_debug=0
mut bool _pause=false,_auto=true
mut f64 _left=0.0,_power=1.0,_gust=0.0,_comb=0.0,_ball=0.0,_peak=0.0,_sway=0.0

fn _sheet() ptr {
   def ptr p=xp.create(COLS*ROWS,4*COLS*ROWS)
   if !p { return 0 }
   mut int i=0
   while i<COLS*ROWS {
      def int col=i%COLS,row=i/COLS
      _=xp.node(p,i,0.15*float(col-8),2.68-0.155*float(row),0.045*sin(float(col)*1.57),(i<COLS && col%4==0) ? 0.0 : 1.0)
      if col>0 { _=xp.link(p,i-1,i,0.000002) }
      if i>=COLS {
         _=xp.link(p,i-COLS,i,0.000002)
         if col>0 { _=xp.link(p,i-COLS-1,i,0.00006) }
         if col<COLS-1 { _=xp.link(p,i-COLS+1,i,0.00006) }
      }
      i+=1
   }
   p
}

fn _locks() ptr {
   def ptr p=xp.create(LOCKS*KNOTS,2*LOCKS*KNOTS)
   if !p { return 0 }
   ;; Part the hair above the temples. Preserve the part with two fixed
   ;; points per guide, then flex the rest against the rounded scalp.
   mut int i=0
   while i<LOCKS {
      def f64 a=0.16+2.15*float(i%20)/19.0,side=i<20 ? -1.0 : 1.0
      def f64 length=0.78+0.12*sin(2.2*float(i))+0.14*sin(a)
      mut int j=0
      while j<KNOTS {
         def f64 t=float(j)/float(KNOTS-1),arc=0.20+1.52*(t<0.44 ? t/0.44 : 1.0)
         def f64 radius=0.426*sin(arc)
         def int k=i*KNOTS+j
         _=xp.node(p,k,side*radius*sin(a),2.05+0.426*cos(arc)-length*(t>0.44 ? (t-0.44)/0.56 : 0.0),
            radius*cos(a),j<2 ? 0.0 : 1.0)
         if j>0 { _=xp.link(p,k-1,k,0.000002) }
         if j>1 { _=xp.link(p,k-2,k,0.00045) }
         j+=1
      }
      i+=1
   }
   p
}

fn release() {
   tank.release(_water) xp.release(_cloth) xp.release(_hair)
   _water=0 _cloth=0 _hair=0
   _near= -1 _pad=0 _visible=0 _ticks=0 _debug=0
   _clock=0.0 _shown=[-1.0,-1.0,-1.0]
   _left=0.0 _power=1.0 _gust=0.0 _comb=0.0 _ball=0.0 _peak=0.0 _sway=0.0
   _pause=false _auto=true
}

fn reset() {
   def int selected=_near,mask=_visible,dbg=_debug
   def bool hold=_pause,drive=_auto
   def f64 scale=_power
   release()
   _near=selected _visible=mask _debug=dbg _pause=hold _auto=drive _power=scale
   _prepare()
}

fn show(int i) { if i>=0 && i<3 { _shown[i]=_clock } }

fn _rests(int i) bool { def f64 at=float(_shown[i]) at>=0.0 && _clock-at>0.35 }

fn visible(int i) bool { i>=0 && i<3 && (_visible&(1<<i))!=0 }

fn data(int i) ptr { if i<0 || i>=3 { return 0 } i==0 ? _water : (i==1 ? _cloth : _hair) }

fn clock() f64 { float(_ticks)*tank.DT }

fn ball() f64 { _ball }

fn steps() int { _ticks }

fn active() int { _near }

fn debug(int i) bool { i>=0 && i<3 && (_debug&(1<<i))!=0 }

fn inspect(int i) { if i>=0 && i<3 { _debug=_debug^(1<<i) } }

fn paused() bool { _pause }

fn pause(bool on) { _pause=on }

fn automatic() bool { _auto }

fn auto_drive(bool on) { _auto=on }

fn strength() f64 { _power }

fn tune(f64 power) { if power>=0.1 && power<=2.0 { _power=power } }

fn reading(int i) f64 { i==0 ? tank.peak(_water) : (i==1 ? _peak : _sway) }

fn _prepare() {
   if (_visible&1)!=0 && !_water { _water=tank.create() }
   if (_visible&2)!=0 && !_cloth { _cloth=_sheet() }
   if (_visible&4)!=0 && !_hair { _hair=_locks() }
}

fn trigger(int i) {
   if !visible(i) { return }
   if i==0 { tank.splash(_water,6,6,1.92*_power) }
   elif i==1 { _gust=1.0 }
   elif i==2 { _comb=1.0 }
}

;; Use the resolved muzzle segment, ending at the first solid obstruction.
;; A pellet can excite only one bench. No second cast or random impulse.
fn strike(list start,list end) bool {
   if _pause || _near<0 || start.len<3 || end.len<3 { return false }
   def f64 x=float(start[0])-plan.live_x(_near),y=start[1],z=float(start[2])-plan.LIVE_Z
   def f64 dx=float(end[0])-float(start[0]),dy=float(end[1])-y,dz=float(end[2])-float(start[2])
   def f64 span=dx*dx+dy*dy+dz*dz
   if span<0.0001 { return false }
   if _near==0 {
      if !_water || dy>= -0.0001 { return false }
      def f64 t=(1.015-y)/dy
      def f64 u=x+t*dx,v=z+t*dz
      if t<0.0 || t>1.0 || abs(u)>1.50 || abs(v)>0.75 { return false }
      def int a=int(12.5+u/tank.DX),b=int(6.5+v/tank.DX)
      tank.splash(_water,a<2 ? 2 : (a>22 ? 22 : a),b<2 ? 2 : (b>10 ? 10 : b),1.2*_power)
      return true
   }
   def ptr p=data(_near)
   if !p { return false }
   def int n=_near==1 ? COLS*ROWS : LOCKS*KNOTS
   def f64 radius=_near==1 ? 0.145 : 0.112
   mut int j=0,best= -1
   mut f64 first=2.0
   while j<n {
      if (_near==1 && j>=COLS) || (_near==2 && j%KNOTS>=2) {
         def f64 a=xp.position(p,j,0)-x,b=xp.position(p,j,1)-y,c=xp.position(p,j,2)-z
         def f64 t=(a*dx+b*dy+c*dz)/span
         if t>0.0 && t<=1.0 && t<first {
            def f64 u=a-dx*t,v=b-dy*t,w=c-dz*t
            if u*u+v*v+w*w<radius*radius { first=t best=j }
         }
      }
      j+=1
   }
   if best<0 { return false }
   def f64 k=0.055*_power/sqrt(span)
   xp.move(p,best,k*dx,k*dy,k*dz)
   true
}

fn _tick() {
   if _water && (_visible&1)!=0 && !_rests(0) {
      if _auto && _ticks%210==0 { tank.splash(_water,_ticks%420==0 ? 5 : 19,6,1.55*_power) }
      tank.step(_water,0.36,0.095)
   }
   def f64 t=clock()
   if _cloth && (_visible&2)!=0 && !_rests(1) {
      def f64 air=_auto ? sin(t*2.7)+0.4*sin(t*4.4) : 0.0
      _ball=_auto ? 0.80*sin(t*1.6) : 0.0
      _=xp.step(_cloth,tank.DT,5,air,-9.81,(-2.2+air*2.8-23.0*_gust)*_power,0.834,_ball,1.65,0.16,0.39)
      _gust*=0.95
      _peak=0.0
      mut int j=COLS
      while j<COLS*ROWS {
         ;; Eddies run across and down the sheet, stronger toward the free
         ;; hem: folds travel instead of the whole cloth swinging as one.
         def f64 col=float(j%COLS),down=float(j/COLS)/float(ROWS-1)
         def f64 eddy=sin(0.62*col-5.1*t+1.3*sin(0.9*t))+0.55*sin(1.17*col+4.2*down-8.3*t)
         xp.move(_cloth,j,0.0,0.0,tank.DT*tank.DT*down*(_auto ? 5.5 : 1.1)*(1.0+3.0*_gust)*_power*eddy)
         def f64 d=abs(xp.position(_cloth,j,2))
         if d>_peak { _peak=d }
         j+=1
      }
   }
   if _hair && (_visible&4)!=0 && !_rests(2) {
      def f64 wind=_auto ? 3.2*sin(2.1*t)+1.2*sin(5.3*t) : 0.0
      _=xp.step(_hair,tank.DT,5,(wind+24.0*_comb)*_power,-9.81,0.8*wind,0.834,0.0,2.05,0.0,0.417)
      _comb*=0.94
      mut int j=KNOTS-1
      _sway=0.0
      while j<LOCKS*KNOTS {
         _sway+=xp.position(_hair,j,0)
         j+=KNOTS
      }
      _sway/=float(LOCKS)
   }
   _ticks+=1
}

fn step_once() { if _visible!=0 { _pause=true _tick() } }

fn advance(f64 x,f64 y,f64 z,f64 dt) {
   def f64 dz=z-plan.LIVE_Z
   _near= -1 _visible=0
   if abs(dz)>15.0 || y>9.0 { _pad=0 return }
   mut int i=0,pad=0
   while i<3 {
      def f64 dx=x-plan.live_x(i)
      if dx*dx+dz*dz<225.0 { _visible=_visible|(1<<i) }
      if abs(dx)<2.32 && dz< -0.5 && dz> -5.8 && y<2.1 {
         _near=i
         if abs(dz+2.25)<0.48 && y<0.48 && abs(abs(dx)-0.84)<0.66 { pad=1+2*i+(dx<0.0 ? 1 : 0) }
      }
      i+=1
   }
   if _visible==0 { _pad=0 return }
   if dt>0.0 { _clock+=dt }
   _prepare()
   if pad!=0 && pad!=_pad {
      if pad%2==1 { trigger(_near) _pause=false } else { inspect(_near) }
   }
   _pad=pad
   if _pause || !(dt>0.0) { return }
   ;; Bound work when returning from the editor or after a long frame.
   _left+=dt>6.0*tank.DT ? 6.0*tank.DT : dt
   while _left+1e-10>=tank.DT { _tick() _left-=tank.DT }
}
