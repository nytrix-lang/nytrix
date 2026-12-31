;; Pure transfer functions shared by the signal diagram and instrument plots.
module core.os.render.viewer.apps.daw.response(source_preview,filter_db)
use core
use core.math (sin,cos,sqrt,log10,max)
use core.os.sound.source.synth as oscillator
use core.os.sound.daw.modulation as mod

def f64 TAU=6.283185307179586

fn source_preview(int patch,f64 phase,f64 warp=0.0,int wave=0,f64 pulse_width=0.5,f64 sub=0.0) f64 {
   "One source oscillator at fixed C4 note-on parameters before unison, external modulation, ADSR and filter. Bell and sub span two cycles."
   def f64 base=phase-float(int(phase))
   def f64 at=base+warp*0.15*sin(TAU*base)
   def f64 a=at*TAU
   ;; Same band-limited wave function and 48 kHz reference note as the voice.
   def f64 step=TAU*261.625565/48000.0
   if patch==12 { return 0.7*sin(a)+0.3*sin(3.0*a) }
   if patch<1 || patch>7 { return 0.0 }
   mut f64 sample=0.0
   if wave>0 {
      def int kind=wave>=3 ? wave+1 : wave
      sample=oscillator.wave_sample(kind,a,wave==4 ? pulse_width : 0.5,step)
   } elif patch==1 { sample=sin(a) }
   elif patch<=4 { sample=oscillator.wave_sample(4,a,0.5,step) }
   elif patch==5 { sample=0.55*sin(a)+0.45*oscillator.wave_sample(3,a,0.5,step) }
   elif patch==6 { sample=sin(a+4.0*sin(a*2.0)) }
   elif patch==7 { sample=sin(a+2.2*sin(a*3.5+(int(phase)%2==1 ? TAU*0.5 : 0.0))) }
   ;; The renderer crossfades toward a sine one octave below, up to 50%.
   ;; That oscillator uses the unwarped phase and spans two main cycles.
   def f64 mix=sub*0.5
   sample*(1.0-mix)+mix*sin(TAU*phase*0.5)
}

fn filter_db(f64 tone,f64 hz,f64 env=1.0,f64 rate=48000.0,f64 resonance=0.0) f64 {
   "Small-signal response of the voice filter at fixed parameters. Includes its routed blend with the TPT resonant low-pass."
   def f64 alpha=0.012+0.97*tone*tone*env
   def f64 pole=1.0-alpha
   def f64 omega=TAU*hz/rate
   def f64 pr=1.0-pole*cos(omega),pi=pole*sin(omega)
   def f64 pp=pr*pr+pi*pi
   def f64 res=mod.unit_range(resonance)
   mut f64 real=alpha*pr/pp,imag= -alpha*pi/pp
   if res>0.0 {
      ;; Bilinear transform of the actual TPT filter, expressed with
      ;; half-angle sine/cosine so Nyquist is well-defined. Blend complex
      ;; responses, not dB magnitudes; the DSP blends the sample outputs.
      def f64 g=alpha/(2.0-alpha),k=1.414213562373095-1.1*res
      def f64 c=cos(omega*0.5),si=sin(omega*0.5)
      def f64 num=g*g*c*c
      def f64 sr=num-si*si,sim=k*g*si*c
      def f64 ss=sr*sr+sim*sim
      real+=(num*sr/ss-real)*res
      imag+=( -num*sim/ss-imag)*res
   }
   20.0*log10(max(0.000000000001,sqrt(real*real+imag*imag)))
}
