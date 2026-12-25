;; Renderer-independent environment state and orbital lighting math.
;; Backends may import the individual leaves without pulling in the UI.
module core.os.render.viewer.environment(weather,daylight)
use core.os.render.viewer.environment.weather as weather
use core.os.render.viewer.environment.daylight as daylight
