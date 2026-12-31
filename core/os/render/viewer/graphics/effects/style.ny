;; The finished picture's look: lens, light, ink, paint, print, old screens
;; and colour, laid over the antialiased scene before the HUD. One table
;; names every knob; the Options menu, the editor and the shader
;; (etc/assets/shaders/style.glsl) all read it, so a knob is added here and
;; used there. A look is a named set of knob values. With every knob at rest
;; and no debug view the pass does not run at all.
module core.os.render.viewer.graphics.effects.style(PAGES,LOOKS,VIEWS,rows,row,value,shown,change,reset,look,set_look,view,set_view,active,wants_depth,blocks,fill,sweep,turned,sweeping,open_world,knob,revision,count,source,write_knobs,words,boot,WORDS,liquid_source)
use core
use core.os.render.viewer.graphics.effects.liquid as liquid_fx
use core.common as cmn
use core.str as str
use core.math (floor)
use core.os (file_read)
use core.os.time (ticks)
use core.os.path as path

def list PAGES=["Style","Image"]

;; [id, page, label, "range" or "choice", description, items, minimum,
;;  maximum, step, value at rest, unit (r share, s signed, n number, d degrees)].
mut list _table=[]

fn rows() list {
   "Every knob, in menu order."
   if _table.len==0 {
      _table=[
         ["ink",0,"Ink outlines","range","Draw a pen line where one thing ends and the next begins.",[],0.0,1.0,0.05,0.0,"r"],
         ["inkfrom",0,"Outlines follow","choice","Shape traces rims and folds; Colour traces patterns; Both does both.",["Colour","Shape","Both"],0.0,0.0,0.0,1.0,"c"],
         ["inkwidth",0,"Outline width","range","Thickness of the pen line in pixels.",[],0.5,4.0,0.25,1.0,"r"],
         ["inktone",0,"Outline ink","choice","The colour of the pen.",["Black","Sepia","White","Blue"],0.0,0.0,0.0,0.0,"c"],
         ["toon",0,"Cel shading","range","Light falls in a few flat steps, as in animation.",[],0.0,1.0,0.05,0.0,"r"],
         ["steps",0,"Cel steps","range","How many steps of light cel shading keeps.",[],2.0,9.0,1.0,4.0,"n"],
         ["paint",0,"Oil paint","range","Smooth areas into brush strokes and keep the edges.",[],0.0,1.0,0.05,0.0,"r"],
         ["brush",0,"Brush size","range","Size of the oil strokes in pixels.",[],2.0,12.0,0.5,4.0,"n"],
         ["hatch",0,"Cross-hatching","range","Shade with pen strokes, one more direction for each darker step.",[],0.0,1.0,0.05,0.0,"r"],
         ["hatchsize",0,"Hatch spacing","range","Distance between the pen strokes.",[],0.5,3.0,0.1,1.0,"n"],
         ["sketch",0,"Pencil sketch","range","Graphite on toothed paper.",[],0.0,1.0,0.05,0.0,"r"],
         ["dots",0,"Print dots","range","A halftone screen, as in newspapers and comics.",[],0.0,1.0,0.05,0.0,"r"],
         ["dotink",0,"Dot inks","choice","One black ink, or four colours at their own angles.",["Black","Four colours"],0.0,0.0,0.0,1.0,"c"],
         ["dotsize",0,"Dot size","range","Distance between print dots in pixels.",[],3.0,16.0,0.5,6.0,"n"],
         ["stipple",0,"Stippling","range","Shade with thousands of ink points.",[],0.0,1.0,0.05,0.0,"r"],
         ["swirl",0,"Swirling strokes","range","Brush strokes that flow along every shape.",[],0.0,1.0,0.05,0.0,"r"],
         ["gooch",0,"Warm and cool","range","Technical drawing light: warm towards the sun, cool away from it.",[],0.0,1.0,0.05,0.0,"r"],
         ["emboss",0,"Relief","range","Press the picture into grey clay.",[],0.0,1.0,0.05,0.0,"r"],
         ["neon",0,"Neon edges","range","Glowing tubes along every edge, darkness between.",[],0.0,1.0,0.05,0.0,"r"],
         ["pixel",0,"Pixel size","range","Side of one picture cell. 1 turns cells off.",[],1.0,24.0,1.0,1.0,"n"],
         ["cell",0,"Cell shape","choice","What each picture cell looks like.",["Squares","Hexagons","Round lamps","Triangles","Cross-stitch","Toy bricks"],0.0,0.0,0.0,0.0,"c"],
         ["poster",0,"Flat colours","range","Round every colour to a few levels.",[],0.0,1.0,0.05,0.0,"r"],
         ["dither",0,"Dithering","range","Mix the few levels in a fixed dot pattern.",[],0.0,1.0,0.05,0.0,"r"],
         ["levels",0,"Colour levels","range","Levels per channel for flat colours and dithering.",[],2.0,16.0,1.0,5.0,"n"],
         ["ascii",0,"Letters","range","Type the picture with characters.",[],0.0,1.0,0.05,0.0,"r"],
         ["letter",0,"Letter size","range","Width of one character in pixels.",[],5.0,18.0,1.0,8.0,"n"],
         ["palette",0,"Palette","choice","Repaint light and dark from a set of inks.",["Natural","Noir","Sepia","Pocket console","Thermal","Night vision","Blueprint","Cyan and magenta","Sunset","Ice","Synthwave","Toxic","Red ink"],0.0,0.0,0.0,0.0,"c"],
         ["tone",0,"Palette strength","range","How far the palette replaces the real colours.",[],0.0,1.0,0.05,1.0,"r"],
         ["paper",0,"Paper grain","range","Fibres of rough paper under the picture.",[],0.0,1.0,0.05,0.0,"r"],
         ["scan",0,"Scanlines","range","Dark rows between the lines of an old screen.",[],0.0,1.0,0.05,0.0,"r"],
         ["mask",0,"Screen phosphors","range","Red, green and blue stripes of a picture tube.",[],0.0,1.0,0.05,0.0,"r"],
         ["curve",0,"Screen curve","range","Bend the picture over a glass tube.",[],0.0,1.0,0.05,0.0,"r"],
         ["vhs",0,"Video tape","range","Rolling tracking bar, smeared colour and tape noise.",[],0.0,1.0,0.05,0.0,"r"],
         ["glitch",0,"Signal glitches","range","Rows jump sideways and colours split in bursts.",[],0.0,1.0,0.05,0.0,"r"],
         ["scratch",0,"Scratches and dust","range","Hairs, dust and vertical scratches of a worn reel.",[],0.0,1.0,0.05,0.0,"r"],
         ["blocks",0,"Smeared blocks","range","Squares of the picture lag and drag, as in a broken video file.",[],0.0,1.0,0.05,0.0,"r"],
         ["holo",0,"Hologram","range","Scrolling light bands, a cold tint and glowing rims.",[],0.0,1.0,0.05,0.0,"r"],
         ["speed",0,"Speed lines","range","Ink lines race in from the edges.",[],0.0,1.0,0.05,0.0,"r"],
         ["shatter",0,"Broken glass","range","Shards that each show the scene from a slightly different angle.",[],0.0,1.0,0.05,0.0,"r"],
         ["flicker",0,"Lamp flicker","range","An unsteady projector lamp.",[],0.0,1.0,0.05,0.0,"r"],
         ["living",1,"Living light","range","Sun rays, glow and richer colour in the open worlds. Named looks bring their own.",[],0.0,1.5,0.05,1.0,"r"],
         ["glow",1,"Glow","range","Bright things light up the air around them.",[],0.0,1.0,0.05,0.0,"r"],
         ["knee",1,"Glow threshold","range","How bright something must be to glow or streak.",[],0.2,0.95,0.05,0.7,"r"],
         ["streak",1,"Anamorphic streaks","range","Long blue lines through bright lamps.",[],0.0,1.0,0.05,0.0,"r"],
         ["flare",1,"Lens flare","range","Ghosts and a star when the sun is in view.",[],0.0,1.0,0.05,0.0,"r"],
         ["star",1,"Star filter","range","Four thin rays through every bright light.",[],0.0,1.0,0.05,0.0,"r"],
         ["dirt",1,"Dirty lens","range","Smudges and dust that light up when the view is bright.",[],0.0,1.0,0.05,0.0,"r"],
         ["shafts",1,"Sun shafts","range","Rays of light around whatever stands before the sun.",[],0.0,1.0,0.05,0.0,"r"],
         ["soft",1,"Dream softness","range","Lay a blurred, brighter copy over the picture.",[],0.0,1.0,0.05,0.0,"r"],
         ["sharpen",1,"Sharpen","range","Raise the contrast of fine detail without halos.",[],0.0,1.0,0.05,0.0,"r"],
         ["chroma",1,"Colour fringes","range","Red and blue drift apart towards the edges, as in cheap glass.",[],0.0,1.0,0.05,0.0,"r"],
         ["distort",1,"Lens bend","range","Bulge the picture out, or pinch it in.",[],-1.0,1.0,0.05,0.0,"s"],
         ["tilt",1,"Miniature blur","range","Sharp in one band and soft above and below: the world as a model.",[],0.0,1.0,0.05,0.0,"r"],
         ["tiltpos",1,"Sharp band","range","Where the sharp band sits, from the top to the bottom.",[],0.0,1.0,0.05,0.55,"r"],
         ["zoom",1,"Zoom blur","range","Streak the edges away from the centre.",[],0.0,1.0,0.05,0.0,"r"],
         ["haze",1,"Depth haze","range","Fade distant things into one colour.",[],0.0,1.0,0.05,0.0,"r"],
         ["hazetone",1,"Haze colour","choice","The colour distant things fade into.",["Pale blue","Amber","Violet","Moss","Black","Deep blue"],0.0,0.0,0.0,0.0,"c"],
         ["mist",1,"Ground mist","range","Mist lies in the low places and drifts.",[],0.0,1.0,0.05,0.0,"r"],
         ["misttop",1,"Mist height","range","How far above or below your eyes the mist ends, in metres.",[],-20.0,20.0,1.0,-1.0,"n"],
         ["snow",1,"Snow cover","range","White settles on everything that faces the sky.",[],0.0,1.0,0.05,0.0,"r"],
         ["wet",1,"Puddles","range","Flat ground turns wet and mirrors what stands on it.",[],0.0,1.0,0.05,0.0,"r"],
         ["cloudy",1,"Cloud shadows","range","Soft shadows of clouds wander over the land.",[],0.0,1.0,0.05,0.0,"r"],
         ["caustic",1,"Water light","range","Nets of light play over every surface, as under water.",[],0.0,1.0,0.05,0.0,"r"],
         ["rainbow",1,"Rainbow","range","A bow opposite the sun.",[],0.0,1.0,0.05,0.0,"r"],
         ["rim",1,"Rim light","range","Light catches the outline of near things.",[],0.0,1.0,0.05,0.0,"r"],
         ["scanner",1,"World scan","range","The land wears a grid of light with its contour lines.",[],0.0,1.0,0.05,0.0,"r"],
         ["ripple",1,"Shockwave","range","Rings of bent air spread from the centre.",[],0.0,1.0,0.05,0.0,"r"],
         ["drops",1,"Drops on the lens","range","Water sits on the glass and runs down.",[],0.0,1.0,0.05,0.0,"r"],
         ["frost",1,"Frosted edges","range","Ice creeps in from the corners.",[],0.0,1.0,0.05,0.0,"r"],
         ["wobble",1,"Heat shimmer","range","The air bends and swims.",[],0.0,1.0,0.05,0.0,"r"],
         ["mirror",1,"Mirror","choice","Fold the picture over itself.",["Off","Left to right","Top to bottom","Kaleidoscope 6","Kaleidoscope 10"],0.0,0.0,0.0,0.0,"c"],
         ["vignette",1,"Vignette","range","Darken the corners.",[],0.0,1.0,0.05,0.0,"r"],
         ["grain",1,"Film grain","range","Moving grain, strongest in the shadows.",[],0.0,1.0,0.05,0.0,"r"],
         ["bars",1,"Cinema bars","range","Black bars above and below.",[],0.0,1.0,0.05,0.0,"r"],
         ["keep",1,"Keep one colour","choice","Everything else turns grey.",["Off","Red","Orange","Yellow","Green","Blue","Purple"],0.0,0.0,0.0,0.0,"c"],
         ["saturation",1,"Saturation","range","0 is black and white, 1 is natural.",[],0.0,2.0,0.05,1.0,"n"],
         ["vibrance",1,"Vibrance","range","Saturate dull colours and leave strong ones alone.",[],-1.0,1.0,0.05,0.0,"s"],
         ["contrast",1,"Contrast","range","Spread light and dark apart.",[],0.5,1.8,0.05,1.0,"n"],
         ["gamma",1,"Midtones","range","Lift or lower everything between black and white.",[],0.5,2.0,0.05,1.0,"n"],
         ["lows",1,"Shadows","range","Lift or deepen the dark parts only.",[],-1.0,1.0,0.05,0.0,"s"],
         ["highs",1,"Highlights","range","Lift or soften the bright parts only.",[],-1.0,1.0,0.05,0.0,"s"],
         ["temp",1,"Temperature","range","Cooler to the left, warmer to the right.",[],-1.0,1.0,0.05,0.0,"s"],
         ["tint",1,"Tint","range","Greener to the left, pinker to the right.",[],-1.0,1.0,0.05,0.0,"s"],
         ["hue",1,"Hue shift","range","Turn every colour around the wheel.",[],-180.0,180.0,10.0,0.0,"d"],
         ["split",1,"Teal and orange","range","Cool shadows with warm lights, or the reverse.",[],-1.0,1.0,0.05,0.0,"s"],
         ["bleach",1,"Bleach bypass","range","Silvery, hard and drained, as in war films.",[],0.0,1.0,0.05,0.0,"r"],
         ["fade",1,"Faded film","range","Milky blacks of an old print.",[],0.0,1.0,0.05,0.0,"r"],
         ["invert",1,"Negative","range","Turn light into dark.",[],0.0,1.0,0.05,0.0,"r"]]
   }
   _table
}

mut list _looks=[]

fn _sets() list {
   if _looks.len==0 {
      _looks=[
         ["Off",[]],
         ["Cinematic",[["glow",0.35],["streak",0.25],["flare",0.5],["shafts",0.4],["split",0.45],["contrast",1.1],["vignette",0.5],["grain",0.2],["bars",0.6],["sharpen",0.2]]],
         ["Golden hour",[["glow",0.45],["shafts",0.8],["flare",0.7],["temp",0.55],["lows",0.15],["vibrance",0.3],["soft",0.2],["vignette",0.35]]],
         ["Comic book",[["ink",1.0],["inkfrom",2.0],["inkwidth",1.25],["toon",0.85],["steps",4.0],["dots",0.35],["dotsize",5.0],["saturation",1.35],["contrast",1.1]]],
         ["Cartoon",[["ink",0.9],["inkfrom",1.0],["inkwidth",1.5],["toon",1.0],["steps",4.0],["vibrance",0.5],["saturation",1.15],["lows",0.2]]],
         ["Oil painting",[["paint",1.0],["brush",5.0],["paper",0.35],["vibrance",0.35],["contrast",1.08]]],
         ["Watercolour",[["paint",1.0],["brush",7.0],["paper",0.9],["ink",0.35],["inkfrom",2.0],["inktone",1.0],["fade",0.5],["lows",0.4],["saturation",1.15],["vignette",0.1]]],
         ["Ink drawing",[["hatch",1.0],["ink",1.0],["inkfrom",2.0],["paper",0.3]]],
         ["Pencil",[["sketch",1.0],["ink",0.4],["inkfrom",1.0],["paper",0.35]]],
         ["Newspaper",[["dots",1.0],["dotink",0.0],["dotsize",5.0],["paper",0.5],["ink",0.5],["inkfrom",1.0]]],
         ["Noir",[["palette",1.0],["contrast",1.35],["vignette",0.8],["grain",0.45],["glow",0.3],["shafts",0.4]]],
         ["Pixel art",[["pixel",5.0],["dither",0.85],["levels",6.0],["saturation",1.25],["contrast",1.08]]],
         ["Pocket console",[["pixel",5.0],["palette",3.0],["contrast",1.2]]],
         ["Arcade tube",[["scan",0.7],["mask",0.7],["curve",0.45],["glow",0.5],["knee",0.55],["vignette",0.4],["saturation",1.2]]],
         ["Home video",[["vhs",0.8],["scan",0.25],["soft",0.25],["saturation",1.2],["contrast",0.95],["fade",0.3],["chroma",0.35]]],
         ["Terminal",[["ascii",1.0],["letter",8.0],["palette",5.0],["glow",0.2]]],
         ["Synthwave",[["palette",10.0],["tone",0.75],["neon",0.35],["glow",0.5],["scan",0.35],["chroma",0.35],["vignette",0.4]]],
         ["Neon city",[["neon",1.0],["glow",0.6],["knee",0.4]]],
         ["Blueprint",[["palette",6.0],["ink",1.0],["inkfrom",1.0],["inktone",2.0],["paper",0.2],["toon",0.5]]],
         ["Thermal camera",[["palette",4.0],["soft",0.2],["grain",0.15]]],
         ["Night vision",[["palette",5.0],["grain",0.6],["vignette",1.0],["glow",0.5],["knee",0.45],["scan",0.2],["gamma",1.35]]],
         ["Miniature",[["tilt",1.0],["vibrance",0.5],["contrast",1.1],["lows",0.15]]],
         ["Dream",[["soft",0.85],["glow",0.55],["knee",0.5],["fade",0.35],["temp",0.15],["tint",0.15],["vignette",0.2]]],
         ["War film",[["bleach",0.9],["grain",0.45],["contrast",1.1],["vignette",0.5],["sharpen",0.4]]],
         ["Old film",[["palette",2.0],["grain",0.7],["flicker",0.7],["vignette",0.8],["fade",0.3],["soft",0.15]]],
         ["Frozen",[["palette",9.0],["tone",0.45],["frost",0.9],["temp",-0.5],["haze",0.3]]],
         ["Rain on glass",[["drops",1.0],["temp",-0.25],["soft",0.2],["vignette",0.35]]],
         ["Bad signal",[["glitch",0.8],["scan",0.4],["chroma",0.6],["grain",0.3]]],
         ["Stained glass",[["pixel",14.0],["cell",1.0],["vibrance",0.7],["contrast",1.2],["glow",0.25]]],
         ["Light board",[["pixel",8.0],["cell",2.0],["saturation",1.4],["contrast",1.2],["glow",0.3]]],
         ["Low poly",[["pixel",18.0],["cell",3.0],["paint",1.0],["brush",6.0],["vibrance",0.35]]],
         ["Swirling night",[["swirl",1.0],["paint",0.6],["brush",5.0],["vibrance",0.6],["contrast",1.15],["temp",-0.15]]],
         ["Stippled plate",[["stipple",1.0],["ink",0.6],["inkfrom",1.0],["paper",0.3]]],
         ["Manga",[["palette",1.0],["dots",0.5],["dotink",0.0],["dotsize",4.0],["ink",1.0],["inkfrom",2.0],["speed",0.6],["contrast",1.3]]],
         ["Technical drawing",[["gooch",1.0],["ink",1.0],["inkfrom",1.0],["paper",0.15]]],
         ["Hologram",[["holo",1.0],["glow",0.4],["knee",0.5],["chroma",0.3]]],
         ["Early 3D",[["pixel",4.0],["dither",1.0],["levels",12.0],["haze",0.35],["saturation",1.1]]],
         ["Cross-stitch",[["pixel",9.0],["cell",4.0],["poster",0.7],["levels",7.0],["vibrance",0.4]]],
         ["Toy bricks",[["pixel",16.0],["cell",5.0],["poster",0.8],["levels",7.0],["saturation",1.3]]],
         ["Broken video",[["blocks",0.8],["glitch",0.35],["chroma",0.4]]],
         ["Broken glass",[["shatter",1.0],["chroma",0.3],["vignette",0.4]]],
         ["Winter",[["snow",0.9],["mist",0.35],["temp",-0.35],["saturation",0.85],["frost",0.25]]],
         ["After the rain",[["wet",1.0],["cloudy",0.5],["rainbow",0.7],["temp",-0.1],["contrast",1.08]]],
         ["Deep water",[["caustic",0.8],["haze",0.75],["hazetone",5.0],["wobble",0.5],["temp",-0.4],["tint",-0.2],["vignette",0.4]]],
         ["Misty morning",[["mist",0.8],["misttop",3.0],["shafts",0.6],["soft",0.25],["temp",0.2],["fade",0.2]]],
         ["One red",[["keep",1.0],["contrast",1.25],["vignette",0.5],["grain",0.25]]],
         ["Sonar",[["scanner",1.0],["palette",9.0],["tone",0.8],["gamma",0.7],["vignette",0.5]]],
         ["Kaleidoscope",[["mirror",3.0],["vibrance",0.4]]]]
   }
   _looks
}

fn LOOKS() list {
   "Names of the looks; the last one is whatever the player mixed."
   mut list out=[]
   for s in _sets() { out=out.append(to_str(s[0])) }
   out.append("Custom")
}

;; What the engine sees: [name, key, title, description].
def list VIEWS=[["","","Picture","The finished picture"],
   ["gauge","G","Distance","How far everything is: a line each metre, a bright one every ten"],
   ["facing","N","Facing","Which way every surface faces, worked out from distance alone"],
   ["height","H","Height lines","Contours of the ground: thin each metre, thick every ten"],
   ["grid","B","World grid","One-metre boxes fixed to the world, coloured by where they are"],
   ["edges","E","Edges","Rims and folds the outline effect can find"],
   ["light","L","Exposure","Blue is too dark, green is well lit, red is burning out"],
   ["clip","C","Lost detail","Pixels with nothing left in them: crushed black, blown white"],
   ["detail","D","Fine detail","Contrast between neighbours: where shimmer would start"],
   ["split","P","Four at once","Picture, distance, facing and exposure side by side"],
   ["levels","V","Detail levels","Each step of coarser blocks in its own colour, from red nearby to violet far off"],
   ["chunks","K","Chunks","The squares of land the block world loads and draws one by one"],
   ["kinds","M","Block kinds","One flat colour for every kind of block"],
   ["daylight","Y","Sky light","White where the open sky reaches, dark where the caves begin"]]
mut ptr _value=0
mut int _look=0,_view=0,_rev=0,_on=0
mut bool _booted=false,_deep=false
mut f64 _tour=0.0
mut int _tour_from=0
mut ptr _pack=0

;; What the open sky adds to a knob at rest, scaled by "Living light".
def list _LIVING=[["glow",0.16],["shafts",0.45],["flare",0.22],["vibrance",0.10],["contrast",0.05],["split",0.10],["sharpen",0.12]]
mut list _boost=[]
mut f64 _world=0.0
mut int _live= -1
mut int _packed= -1

fn count() int { rows().len }

fn revision() int { "Counts every change of the look." _rev }

fn _index(str id) int {
   def list t=rows()
   for i in range(t.len) { if to_str(t[i][0])==id { return i } }
   -1
}

fn row(str id) list {
   def int i=_index(id)
   i<0 ? [] : rows()[i]
}

fn _at(int i) f64 { load64_f64(_value,i*8) }

;; Knobs that only shape another one cannot switch the pass on.
fn _shapes(str id) bool {
   id=="inkfrom" || id=="inkwidth" || id=="inktone" || id=="steps" || id=="brush" || id=="hatchsize" || id=="dotink" || id=="dotsize" ||
   id=="cell" || id=="levels" || id=="letter" || id=="tone" || id=="knee" || id=="living" || id=="tiltpos" || id=="hazetone" || id=="misttop"
}

fn _count() {
   ;; Copying the depth is worth it only for the knobs that read it.
   _deep=value("flare")>0.0 || value("shafts")>0.0 || value("haze")>0.0 || value("snow")+value("wet")+value("mist")+value("cloudy")+value("caustic")+value("rainbow")+value("rim")+value("scanner")+value("gooch")+value("holo")>0.0 || (value("ink")+value("neon")>0.0 && value("inkfrom")>0.5)
   _rev+=1 _on=0
   def list t=rows()
   for i in range(t.len) { if !_shapes(to_str(t[i][0])) && abs(_at(i)-float(t[i][9]))>0.0005 { _on+=1 } }
}

fn _rest() {
   def list t=rows()
   for i in range(t.len) { store64_f64(_value,float(t[i][9]),i*8) }
}

fn boot() {
   "Every knob at rest, then NY_STYLE: a look's name, or knob=value pairs, or view=name."
   if _booted { return }
   _booted=true
   _value=zalloc(8*rows().len)
   _rest()
   def str pace=cmn.env_trim("NY_STYLE_TOUR")
   if pace.len>0 { _tour=str.atof(pace) }
   def str asked=cmn.env_trim("NY_STYLE")
   if asked.len==0 { return }
   for part0 in str.split(asked,",") {
      def list part=str.split(to_str(part0),"=")
      if part.len==2 && to_str(part[0])=="view" { _=set_view(to_str(part[1])) }
      elif part.len==2 { _=change(to_str(part[0]),str.atof(to_str(part[1]))) }
      else {
         def list all=LOOKS()
         for i in range(all.len) { if str.lower(to_str(all[i]))==str.lower(to_str(part0)) { _=set_look(i) } }
      }
   }
}

fn value(str id) f64 {
   boot()
   def int i=_index(id)
   i<0 ? 0.0 : _at(i)
}

fn change(str id,f64 v0) bool {
   "Set one knob, held to its range. True when it moved."
   boot()
   def int i=_index(id)
   if i<0 || !(v0==v0) { return false }
   def list r=rows()[i]
   def bool pick=to_str(r[3])=="choice"
   def f64 lo=pick ? 0.0 : float(r[6]),hi=pick ? float(r[5].len-1) : float(r[7])
   mut f64 v=pick ? floor(v0+0.5) : v0
   if v<lo { v=lo }
   if v>hi { v=hi }
   if abs(_at(i)-v)<0.0001 { return false }
   store64_f64(_value,v,i*8)
   _look=_sets().len
   _count()
   true
}

fn look() int { boot() _look }

fn set_look(int n) bool {
   "Put every knob where a named look wants it."
   boot()
   if n<0 || n>=_sets().len || n==_look { return false }
   _rest()
   for p in _sets()[n][1] { store64_f64(_value,float(p[1]),_index(to_str(p[0]))*8) }
   _look=n
   _count()
   true
}

fn reset() bool {
   def bool moved=look()!=0 || _on>0
   _look= -1
   _=set_look(0)
   moved
}

fn view() int { boot() _view }

fn set_view(str name) bool {
   "Show one of VIEWS in place of the picture; asking for the current one, or \"\", goes back."
   boot()
   mut int to=0
   for i in range(VIEWS.len) { if to_str(VIEWS[i][0])==name { to=i } }
   if to==_view { to=0 }
   if to==_view { return false }
   _view=to _rev+=1
   if !sweep("") { _seen=_view }
   true
}

;; A change of view travels through the world: a ring of light runs out from
;; the eye and leaves a drawn grid behind it, the real switch happens under
;; the grid, and a second ring uncovers the new picture.
mut f64 _SWEEP=0.85
mut int _seen=0,_since=0
mut bool _live_frames=false,_flipped=true
mut str _job="",_ask=""
mut int _ask_at=0

fn sweeping() bool { _since>0 }

fn sweep(str job) bool {
   "Start the ring. `job` is the command to run once the picture is covered (see turned). False when nothing draws frames or NY_STYLE_SWEEP=0: switch at once then."
   if !_live_frames || cmn.env_trim("NY_STYLE_SWEEP")=="0" { return false }
   if _since==0 || _flipped { _since=ticks() _flipped=false }
   if job.len>0 { _job=job }
   true
}

fn turned() str {
   "Advance the ring; call once a frame. Returns the waiting command when the picture is covered, else an empty string."
   if !_live_frames {
      ;; NY_STYLE_SWEEP=<seconds> slows the ring down for captures.
      _live_frames=true
      def str pace=cmn.env_trim("NY_STYLE_SWEEP")
      if pace.len>0 && str.atof(pace)>0.0 { _SWEEP=str.atof(pace) }
      ;; NY_STYLE_VIEW=<view> switches once play has begun.
      _ask=cmn.env_trim("NY_STYLE_VIEW")
      _ask_at=ticks()
   }
   if _ask.len>0 && ticks()-_ask_at>18000000000 {
      def str want=_ask
      _ask=""
      if want=="wireframe" { _=sweep("wireframe on") } else { _=set_view(want) }
   }
   if _since==0 { return "" }
   def f64 t=float(ticks()-_since)/1e9/_SWEEP
   mut str out=""
   if t>=0.46 && !_flipped {
      _flipped=true _seen=_view _rev+=1
      out=_job _job=""
   }
   if t>=1.0 { _since=0 }
   out
}

fn _swept() f64 {
   if _since==0 { return 0.0 }
   def f64 t=float(ticks()-_since)/1e9/_SWEEP
   mut f64 k=t<0.004 ? 0.004 : (t>0.996 ? 0.996 : t)
   ;; The shader turns over at one half: never show the reveal too early.
   if !_flipped && k>0.499 { k=0.499 }
   if _flipped && k<0.501 { k=0.501 }
   k
}

fn active() bool {
   boot()
   if _tour>0.0 {
      ;; NY_STYLE_TOUR=<seconds>: every look in turn, then every debug view.
      if _tour_from==0 { _tour_from=ticks() }
      def int step=int(float(ticks()-_tour_from)/1e9/_tour),n=_sets().len
      if step<n { _=set_look(step) }
      elif step<n+VIEWS.len-1 {
         _=set_look(0)
         if _view!=step-n+1 { _=set_view(to_str(VIEWS[step-n+1][0])) }
      } elif _view>0 { _=set_view("") }
   }
   liquid_fx.needed() || _on>0 || _seen>0 || _since>0 || _lift()>0.0
}

fn blocks() int {
   "The debug picture the block shader must draw itself, or 0: 5 detail levels, 6 chunks, 7 kinds, 8 sky light."
   boot()
   _seen>9 ? _seen-5 : 0
}

fn wants_depth() bool {
   _since>0 || (_seen>0 && _seen<10) || (_seen==0 && (_deep || _lift()>0.0))
}

fn _tidy(f64 v) str {
   def bool neg=v< -0.004
   def int q=int(floor(abs(v)*100.0+0.5))
   mut str s=to_str(q/100)
   if q%100!=0 { s=s+"."+(q%100<10 ? "0" : "")+to_str(q%10==0 ? q%100/10 : q%100) }
   (neg ? "-" : "")+s
}

fn shown(str id) str {
   "A knob's value as a menu prints it."
   def list r=row(id)
   if r.len==0 { return "" }
   def f64 v=value(id)
   if to_str(r[3])=="choice" { return to_str(r[5][int(v)]) }
   def str unit=to_str(r[10])
   if unit=="n" { return _tidy(v) }
   if unit=="d" { return _tidy(v)+" deg" }
   def int pct=int(floor(abs(v)*100.0+0.5))
   if pct==0 { return unit=="r" ? "Off" : "0%" }
   (v<0.0 ? "-" : (unit=="s" ? "+" : ""))+to_str(pct)+"%"
}

;; ---- For the renderers -----------------------------------------------------
;; Head words before the knobs: colour and distance textures, clock, near;
;; far, metres per unit, sun x and y; sun ahead, view, width, height; then
;; the eye and the three rays that turn a pixel into a direction.
def int WORDS=28

;; A knob travels as a count of eighths of its step, three to a word.
def f64 PART=8.0

fn _span(list r) list {
   ;; Where a knob starts and how large one count is.
   to_str(r[3])=="choice" ? [0.0,1.0] : [float(r[6]),float(r[8])/PART]
}

fn knob(int i) f64 {
   "One knob by its place in the table, with the light of the open worlds added."
   def f64 v=_at(i)
   if _boost.len==0 {
      for r in rows() {
         mut f64 add=0.0
         for p in _LIVING { if to_str(p[0])==to_str(r[0]) { add=float(p[1]) } }
         _boost=_boost.append(add)
      }
   }
   def f64 k=_lift()
   if k<=0.0 || float(_boost[i])==0.0 { return v }
   def f64 more=v+k*float(_boost[i]),most=float(rows()[i][7])
   more>most ? most : more
}

fn _lift() f64 {
   if !_booted || _live<0 || _world<=0.0 { return 0.0 }
   _look>0 && _look<_sets().len || _seen>0 ? 0.0 : _world*_at(_live)
}

fn open_world(f64 amount) {
   "How much of the living light this scene gets: 1 under an open sky, 0 indoors."
   boot()
   if _live<0 { _live=_index("living") }
   if amount!=_world { _world=amount _rev+=1 }
}

fn words() int {
   "Words the packed knobs take."
   def int n=count()
   (n+2)/3
}

fn write_knobs(ptr to) {
   "Knobs as ten-bit counts, for Vulkan's push constants."
   boot()
   if _packed!=_rev {
      if !_pack { _pack=zalloc(4*words()+4) }
      memset(_pack,0,4*words())
      def list t=rows()
      for i in range(t.len) {
         def list s=_span(t[i])
         def int n=int(floor((knob(i)-float(s[0]))/float(s[1])+0.5)),at=(i/3)*4
         store32(_pack,load32(_pack,at)|((n>1023 ? 1023 : n)<<(10*(i%3))),at)
      }
      _packed=_rev
   }
   memcpy(to,_pack,4*words())
}

fn source(bool gl) str {
   "The fragment shader for one renderer, or \"\" when its file is missing."
   def got=file_read(path.resolve_repo_asset("etc/assets/shaders/style.glsl"))
   if is_err(got) { return "" }
   def int n=count()
   mut str names=""
   for i in range(n) {
      def str id=to_str(rows()[i][0])
      names=names+"#define K_"+id+" "+(gl ? "knob["+to_str(i/4)+"]."+["x","y","z","w"][i%4]
         : "("+to_str(_span(rows()[i])[0])+"+"+to_str(_span(rows()[i])[1])+"*float((pc.knob["+to_str(i/3)+"]>>"+to_str(10*(i%3))+")&1023u))")+"\n"
   }
   def str head=gl ? "#version 120\nuniform sampler2D scene,depthMap;\nuniform vec4 rect,h0,h1,h2,eye,rx,ry,rz;\nuniform vec4 knob["+to_str((n+3)/4)+"];\n"+_GL
   : "#version 450\n#extension GL_EXT_nonuniform_qualifier : require\nlayout(set=0,binding=0) uniform sampler2D texSamplers[1024];\nlayout(push_constant) uniform Params { vec4 h0,h1,h2,eye,rx,ry,rz; uint knob["+to_str(words())+"]; } pc;\nlayout(location=0) out vec4 outColor;\n"+_VK
   head+names+unwrap(got)+(gl ? "void main(){ gl_FragColor=vec4(shownPixel(vec2(0.,1.)+vec2(1.,-1.)*(gl_FragCoord.xy-rect.xy)*rect.zw),1.); }\n"
      : "void main(){ outColor=vec4(shownPixel(gl_FragCoord.xy/SIZE),1.); }\n")
}

fn fill(ptr to,list vp,list eye,f64 near,f64 far,f64 unit,list sun,f64 clock,int w,int h) {
   "Head words for this frame. `vp` is the view projection in scene units, `eye` the camera and `unit` the metres in one scene unit; `sun` points at the sun, [] without one."
   liquid_fx.finish(eye,vp)
   store32_f32(to,clock,8) store32_f32(to,near,12) store32_f32(to,far,16) store32_f32(to,unit,20)
   mut f64 sx=0.0,sy=0.0,ahead=0.0
   for k in range(3) { store32_f32(to,sun.len>=3 ? float(sun[k]) : (k==1 ? 1.0 : 0.0),76+16*k) }
   if sun.len>=3 {
      def f64 x=float(sun[0]),y=float(sun[1]),z=float(sun[2])
      def f64 cw=float(vp[5])*x+float(vp[9])*y+float(vp[13])*z
      if cw>0.05 && y>0.0 {
         ahead=1.0
         sx=0.5+0.5*(float(vp[2])*x+float(vp[6])*y+float(vp[10])*z)/cw
         sy=0.5-0.5*(float(vp[3])*x+float(vp[7])*y+float(vp[11])*z)/cw
      }
   }
   store32_f32(to,sx,24) store32_f32(to,sy,28) store32_f32(to,ahead,32) store32_f32(to,float(_seen)+_swept(),36)
   store32_f32(to,float(w),40) store32_f32(to,float(h),44)
   for k in range(3) { store32_f32(to,float(eye[k]),48+4*k) }
   ;; Rows x, y and w of the projection solve for the direction whose depth is one.
   def f64 ax=float(vp[2]),ay=float(vp[6]),az=float(vp[10]),bx=float(vp[3]),by=float(vp[7]),bz=float(vp[11]),cx=float(vp[5]),cy=float(vp[9]),cz=float(vp[13])
   def f64 ux=by*cz-bz*cy,uy=bz*cx-bx*cz,uz=bx*cy-by*cx
   mut f64 det=ax*ux+ay*uy+az*uz
   if abs(det)<1e-12 { det=1.0 }
   store32_f32(to,ux/det,64) store32_f32(to,uy/det,68) store32_f32(to,uz/det,72)
   store32_f32(to,(cy*az-cz*ay)/det,80) store32_f32(to,(cz*ax-cx*az)/det,84) store32_f32(to,(cx*ay-cy*ax)/det,88)
   store32_f32(to,(ay*bz-az*by)/det,96) store32_f32(to,(az*bx-ax*bz)/det,100) store32_f32(to,(ax*by-ay*bx)/det,104)
}

def str _BOTH="""#define SUNDIR normalize(vec3(RAYS.x,RAYS.y,RAYS.z)+vec3(0.,1e-5,0.))
#define TIME h0.z
#define FAR (h1.x*h1.y)
#define SUN vec3(h1.zw,h2.x)
#define VIEW floor(h2.y)
#define SWEEP fract(h2.y)
#define SIZE h2.zw
"""
def str _VK="""#define h0 pc.h0
#define h1 pc.h1
#define h2 pc.h2
#define EYE pc.eye.xyz
#define RAYX pc.rx.xyz
#define RAYY pc.ry.xyz
#define RAYZ pc.rz.xyz
#define RAYS vec3(pc.rx.w,pc.ry.w,pc.rz.w)
"""+_BOTH+"""
vec3 S(vec2 uv){ return textureLod(texSamplers[nonuniformEXT(int(h0.x))],clamp(uv,.5/SIZE,1.-.5/SIZE),0.).rgb; }
float D(vec2 uv){
  // Reversed depth: 1 at the near plane, 0 far away.
  if(h0.y<0.) return FAR;
  ivec2 at=ivec2(clamp(uv,vec2(0.),vec2(.99999))*SIZE);
  float z=texelFetch(texSamplers[nonuniformEXT(int(h0.y))],at,0).r;
  if(pc.eye.w>.5) z=1.-z;
  return min(h0.w*h1.x/max(z*(h1.x-h0.w)+h0.w,1e-9),h1.x)*h1.y;
}
"""
def str _GL="""#define EYE eye.xyz
#define RAYX rx.xyz
#define RAYY ry.xyz
#define RAYZ rz.xyz
#define RAYS vec3(rx.w,ry.w,rz.w)
"""+_BOTH+"""
vec3 S(vec2 uv){ uv=clamp(uv,.5/SIZE,1.-.5/SIZE); return texture2D(scene,vec2(uv.x,1.-uv.y)).rgb; }
float D(vec2 uv){
  if(h0.y<0.) return FAR;
  uv=(floor(clamp(uv,vec2(0.),vec2(.99999))*SIZE)+.5)/SIZE;
  float z=1.-texture2D(depthMap,vec2(uv.x,1.-uv.y)).r;
#ifdef NY_LIQUID_GL
  // mat4_perspective supplies [0,1] clip depth to compatibility GL.
  z*=2.;
#endif
  return min(h0.w*h1.x/max(z*(h1.x-h0.w)+h0.w,1e-9),h1.x)*h1.y;
}
"""

fn liquid_source(bool gl) str {
   def got=file_read(path.resolve_repo_asset("etc/assets/shaders/liquid.glsl"))
   if is_err(got) { return "" }
   def str head=gl ? "#version 120\n#define NY_LIQUID_GL\nuniform sampler2D scene,depthMap;\nuniform vec4 rect,h0,h1,h2,eye,rx,ry,rz,water[9];\n"+_GL
   : "#version 450\n#extension GL_EXT_nonuniform_qualifier : require\nlayout(set=0,binding=0) uniform sampler2D texSamplers[1024];\nlayout(push_constant) uniform Params { vec4 h0,h1,h2,eye,rx,ry,rz,water[9]; } pc;\nlayout(location=0) out vec4 outColor;\n#define water pc.water\n"+_VK
   head+unwrap(got)+(gl ? "void main(){ gl_FragColor=vec4(liquidPixel(vec2(0.,1.)+vec2(1.,-1.)*(gl_FragCoord.xy-rect.xy)*rect.zw),1.); }\n"
      : "void main(){ outColor=vec4(liquidPixel(gl_FragCoord.xy/SIZE),1.); }\n")
}
