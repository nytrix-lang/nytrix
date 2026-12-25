;; Character presentation shared by scenes, playback and editor tools.
;; Rig assets and procedural poses consume core.math.physics state; they do
;; not own a world, window, input loop or Museum scene. Diagnostics are
;; separate leaf imports under player.diagnostics.
module core.os.render.viewer.player(rig,gait,locomotion,traversal,layers)
use core.os.render.viewer.player.rig as rig
use core.os.render.viewer.player.rig.gait as gait
use core.os.render.viewer.player.locomotion as locomotion
use core.os.render.viewer.player.traversal as traversal
use core.os.render.viewer.player.layers as layers
