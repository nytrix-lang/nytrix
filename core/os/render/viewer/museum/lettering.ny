;; A single line alphabet for gallery wayfinding. Each pair of digits is a
;; point on a 4 by 6 drafting grid. A second polyline lifts the pen.
module core.os.render.viewer.museum.lettering(sign)
use core
use core.str as str
use core.math (sqrt)

def dict glyphs={
   "A":["002640","1242"],"B":["00063645443303","3342413000"],"C":["4536160501103041"],
   "D":["00062645412000"],"E":["46060040","0333"],"F":["000646","0333"],"G":["45361605011030414323"],
   "H":["0006","4046","0343"],"I":["0646","2620","0040"],"J":["164641301001"],
   "K":["0006","460340"],"L":["060040"],"M":["0006234640"],"N":["00064046"],
   "O":["100105163645413010"],"P":["00063645443303"],"Q":["100105163645413010","2240"],
   "R":["00063645443303","2340"],"S":["453616050413334241301001"],"T":["0646","2620"],
   "U":["060110304146"],"V":["062046"],"W":["0610233046"],"X":["0640","0046"],
   "Y":["062346","2320"],"Z":["06460040"]}

fn sign(str label) dict {
   "Flat lettering in XY, centered horizontally with its baseline at y=0."
   mut list p=[],n=[],ix=[]
   def str word=str.upper(label)
   for i in range(word.len) {
      def f64 origin=6.5*(float(i)-0.5*float(word.len-1))-2.0
      def list strokes=glyphs.get(str.str_slice(word,i,i+1),[])
      for line in strokes {
         for j in range(1,line.len/2) {
            def int k=2*j
            def f64 x=origin+float(str.atoi(str.str_slice(line,k-2,k-1)))
            def f64 y=float(str.atoi(str.str_slice(line,k-1,k)))
            def f64 dx=origin+float(str.atoi(str.str_slice(line,k,k+1)))-x
            def f64 dy=float(str.atoi(str.str_slice(line,k+1,k+2)))-y
            def f64 inv=0.36/sqrt(dx*dx+dy*dy)
            def f64 u=dx*inv,v=dy*inv
            def int a=p.len/3
            for point in [[x-u+v,y-v-u],[x+dx+u+v,y+dy+v-u],[x+dx+u-v,y+dy+v+u],[x-u-v,y-v+u]] {
               p=p.append(float(point[0])).append(float(point[1])).append(0.0)
               n=n.append(0.0).append(0.0).append(1.0)
            }
            ix=ix.append(a).append(a+1).append(a+2).append(a).append(a+2).append(a+3)
         }
      }
   }
   {"positions":p,"normals":n,"indices":ix}
}
