;; Per-note audio patch. Input IDs 0..5 are built in, then one output per
;; row. Earlier outputs can fan out freely. The last row feeds the filter.
module core.os.sound.daw.grid(valid,compile,process,disconnect,words,limit,inputs,operators,dual)
use core
use core.tbuf (i64buf_store as put_i,i64buf_load as get_i,f64buf_store as put_f,f64buf_load as get_f)

def int limit=8
def int words=1+4*limit
def list inputs=["Voice","Source A","Layer B","ADSR","Velocity","Sine"]
def list operators=["Blend","Ring","Add","Subtract","VCA","Fold","Drive","Phase mod","Harmonic","LFO","Invert","Rectify"]
def f64 turn=6.283185307179586

fn dual(int op) bool { op<=3 || op==7 }

fn valid(any rows) bool {
   if !is_list(rows) || rows.len>limit { return false }
   for i in range(rows.len) {
      def row=rows[i]
      if !is_list(row) || row.len!=4 || !is_int(row[0]) || row[0]<0 || row[0]>11 { return false }
      for j in [1,2] {
         if !is_int(row[j]) || row[j]<0 || row[j]>=6+i { return false }
      }
      def value=row[3]
      if !(is_float(value) || is_int(value)) || !(float(value)>=0.0 && float(value)<=1.0) { return false }
   }
   true
}

;; Bypass the removed node through its first input. Preserve other cables.
fn disconnect(list rows,int index) list {
   if index<0 || index>=rows.len || !valid(rows) { return rows }
   mut list result=[]
   for i in range(rows.len) {
      if i==index { continue }
      def row=slice(rows[i],0,4)
      for j in [1,2] {
         if row[j]==6+index { row[j]=rows[index][1] }
         elif row[j]>6+index { row[j]=int(row[j])-1 }
      }
      result=result.append(row)
   }
   result
}

fn compile(ptr p,int base,list rows,int rate) {
   put_i(p,base,rows.len)
   for i in range(rows.len) {
      def int a=base+1+i*4
      def row=rows[i]
      for j in range(3) { put_i(p,a+j,int(row[j])) }
      mut f64 k=float(row[3])
      if row[0]==9 { k=turn*(0.05+19.95*k*k)/float(rate) }
      elif row[0]==8 { k=float(1+int(k*15.0+0.5)) }
      put_f(p,a+3,k)
   }
}

fn process(ptr s,int z,ptr p,int base,int count,f64 voice,f64 dry,f64 layer,f64 env,f64 velocity,f64 phase,int age) f64 {
   put_f(s,z,voice)
   put_f(s,z+1,dry)
   put_f(s,z+2,layer)
   put_f(s,z+3,env)
   put_f(s,z+4,velocity)
   put_f(s,z+5,__flt_sin(turn*phase))
   mut int i=0
   mut f64 out=voice
   while i<count {
      def int a=base+1+4*i
      def int op=get_i(p,a)
      def f64 x=get_f(s,z+get_i(p,a+1)),y=get_f(s,z+get_i(p,a+2)),k=get_f(p,a+3)
      if op==0 { out=x+(y-x)*k }
      elif op==1 { out=x*(1.0+k*(y-1.0)) }
      elif op==2 { out=x+y*k }
      elif op==3 { out=x-y*k }
      elif op==4 { out=x*2.0*k }
      elif op==5 { out=__flt_sin(x*(1.0+8.0*k)) }
      elif op==6 {
         def f64 d=16.0*k
         out=x*(1.0+d)/(1.0+d*(x<0.0 ? -x : x))
      }
      elif op==7 { out=__flt_sin(turn*(phase+y*k))*x }
      elif op==8 { out=x*__flt_sin(turn*phase*k) }
      elif op==9 { out=x*(0.5+0.5*__flt_sin(float(age)*k)) }
      elif op==10 { out=x*(1.0-2.0*k) }
      else { out=x<0.0 ? x*(1.0-2.0*k) : x }
      out=out>1.0 ? 1.0 : (out< -1.0 ? -1.0 : out)
      put_f(s,z+6+i,out)
      i+=1
   }
   out
}
