;; Native procedural animation evaluator. No window, texture or image IO.
;; See spinner.ny for the pinned upstream license and adaptation notice.
module core.os.render.viewer.interface.toolkit.spinners.model(sample,sample_row)
use core
use core.math (max,min,clamp)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp
use core.os.render.viewer.interface.toolkit.spinners.catalog as catalog
use core.os.render.viewer.interface.toolkit.spinners.corea as rings
use core.os.render.viewer.interface.toolkit.spinners.coreb as orbits
use core.os.render.viewer.interface.toolkit.spinners.corec as patterns
use core.os.render.viewer.interface.toolkit.spinners.dotsa as dots
use core.os.render.viewer.interface.toolkit.spinners.dotsb as tracks
use core.os.render.viewer.interface.toolkit.spinners.bars as bars
use core.os.render.viewer.interface.toolkit.spinners.featuredshapes as shapes
use core.os.render.viewer.interface.toolkit.spinners.text as text
use core.os.render.viewer.interface.toolkit.spinners.shapesa as shapesa
use core.os.render.viewer.interface.toolkit.spinners.shapesb as shapesb

@effects(all)
fn sample_row(list row,f64 seconds,dict opts=dict(0)) dict {
   def f64 radius=clamp(sp.num(opts,"radius",18.0),1.0,256.0)
   def int ink=sp.ink(opts,"color",0xffffffff)
   def int bg=sp.ink(opts,"bg",sp.fade(ink,0.20))
   def int alt=sp.ink(opts,"alt",sp.fade(ink,0.70))
   def dict metrics=is_dict(opts.get("metrics",nil)) ? opts["metrics"] : dict(0)
   def dict c=sp.context(radius,seconds,ink,bg,alt,sp.num(opts,"font_size",13.0),metrics)
   c["line_ratio"]=clamp(sp.num(opts,"line_ratio",1.0),0.25,4.0)
   c["padding_y"]=clamp(sp.num(opts,"padding_y",0.0),0.0,64.0)
   c["frame_padding_y"]=c["padding_y"]
   c["ok"]=false
   if row.len<6 { return c }
   def str name=to_str(row[0])
   c["name"]=name
   if name=="SpinnerAsciiSymbolPoints" {
      c["glyph_pixels"]=is_dict(opts.get("glyph_pixels",nil)) ? opts["glyph_pixels"] : dict(0)
   }
   def int route=int(row[2])
   mut bool handled=false
   if route==0 { handled=rings.render(name,c,opts) }
   elif route==1 { handled=orbits.render(name,c,opts) }
   elif route==2 { handled=patterns.render(name,c,opts) }
   elif route==3 { handled=dots.render(name,c,opts) }
   elif route==4 { handled=tracks.render(name,c,opts) }
   elif route==5 { handled=bars.render(name,c,opts) }
   elif route==6 { handled=shapes.render(name,c,opts) }
   elif route==7 { handled=text.render(name,c,opts) }
   elif route==8 { handled=shapesa.render(name,c,opts) }
   elif route==9 { handled=shapesb.render(name,c,opts) }
   c["ok"]=handled
   c
}

fn sample(str name,f64 seconds,dict options=dict(0)) dict {
   "Evaluate a named loader at explicit time (seconds), with local logical-pixel geometry. No GUI or renderer is needed."
   sample_row(catalog.lookup(name),seconds,options)
}
