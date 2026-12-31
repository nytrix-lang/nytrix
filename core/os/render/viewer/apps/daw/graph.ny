;; Compatibility facade: graph drawing is shared by Studio and the toolkit.
module core.os.render.viewer.apps.daw.graph(panel,rounded,begin_clip,end_clip,grid,line,stroke,segments,curve,handle,snap_rect,curve_points,area)
use core
use core.os.render.viewer.interface.toolkit.graph as sharedgraph

fn panel(list rect,any color,f64 radius=6.0) bool { sharedgraph.panel(rect,color,radius) }

fn rounded(list rect,f64 radius,any color) bool { sharedgraph.rounded(rect,radius,color) }

fn begin_clip(list rect) { sharedgraph.begin_clip(rect) }

fn end_clip() { sharedgraph.end_clip() }

fn grid(list rect,int columns,int rows,any color,int major_every=4,any major_color=nil) bool { sharedgraph.grid(rect,columns,rows,color,major_every,major_color) }

fn line(f64 x1,f64 y1,f64 x2,f64 y2,any color,f64 width=1.5) bool { sharedgraph.line(x1,y1,x2,y2,color,width) }

fn stroke(list points,any color,f64 width=2.0) bool { sharedgraph.stroke(points,color,width) }

fn segments(list lines,any color,f64 width=1.0) bool { sharedgraph.segments(lines,color,width) }

fn curve(f64 x1,f64 y1,f64 c1x,f64 c1y,f64 c2x,f64 c2y,f64 x2,f64 y2,any color,f64 width=2.0) bool { sharedgraph.curve(x1,y1,c1x,c1y,c2x,c2y,x2,y2,color,width) }

fn handle(f64 x,f64 y,f64 radius,any color,any edge=nil) bool { sharedgraph.handle(x,y,radius,color,edge) }

fn snap_rect(list rect) list { sharedgraph.snap_rect(rect) }

fn curve_points(f64 x1,f64 y1,f64 c1x,f64 c1y,f64 c2x,f64 c2y,f64 x2,f64 y2) list { sharedgraph.curve_points(x1,y1,c1x,c1y,c2x,c2y,x2,y2) }

fn area(list points,f64 baseline,any color) bool { sharedgraph.area(points,baseline,color) }
