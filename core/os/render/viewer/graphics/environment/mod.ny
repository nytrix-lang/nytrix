;; Renderer-independent environment state and orbital lighting math.
;; Backends may import the individual leaves without pulling in the UI.
module core.os.render.viewer.graphics.environment(weather,daylight,moods)
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.graphics.environment.moods as moods
