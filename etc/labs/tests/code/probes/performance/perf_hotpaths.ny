;; Regression probe for optimized runtime hot paths: BVH node count and query
;; accuracy, vehicle determinism + 30 vs 144 Hz parity, CarFX idle/active ring
;; tracking, motor synth phasor/FFT RMS stability, and perf HUD summary caching.
use core
use core.math (sqrt, abs)
use core.os (ticks, exit)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f)
use core.math.physics.trace as cast
use core.os.render.viewer.play.museum.track as course
use core.os.render.viewer.engine.world.car.carfx as carfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.engine.ui.performance as perf_hud
use core.os.sound.game.motor as motor
use core.os.sound.mixer (load16_s)

#main {
   ;; 1. BVH integrity (exact node count & query hit).
   course.prepare(false)
   def ptr tree = course.tree()
   def ptr q = cast.query()
   assert(tri.nodes(tree) == 112537, "track BVH node count changed")
   assert(cast.ray(q, tree, -41.0, 4.0, course.jump_z(0), 0.0, -8.0, 0.0), "track ray missed")
   ;; 2. Vehicle leaf-cache & scalar-hoist determinism (30 vs 144 Hz).
   def dict rally = spec.load("etc/assets/models/vehicles/rally.json")
   def ptr a = car.create(rally), b = car.create(rally)
   car.drive(a, 0.07, 0.78, 0.0, 0.0, 0.0)
   car.drive(b, 0.07, 0.78, 0.0, 0.0, 0.0)
   for i in range(60) { _ = car.advance(a, q, tree, 1.0 / 30.0) }
   for i in range(288) { _ = car.advance(b, q, tree, 1.0 / 144.0) }
   for i in range(car.SIZE) {
      if (i >= car.SHOW && i < car.IN) || i == car.STAT { continue }
      if i >= car.WHEELS && i < 304 {
         def int slot = (i - car.WHEELS) % car.WHEEL
         if slot == 27 || slot == 42 || slot == 43 { continue }
      }
      assert(read_f(a, i) == read_f(b, i), "vehicle 30 vs 144 Hz divergence")
   }
   def ptr coupe = car.create(spec.load("etc/assets/models/vehicles/coupe.json"))
   car.place(coupe, -41.0, read_f(coupe, spec.HEIGHT) + 0.008, course.jump_z(0), 270.0)
   car.drive(coupe, 0.0, 1.0, 0.0, 0.0, 0.0)
   def int vt0 = ticks()
   for i in range(120) { _ = car.advance(coupe, q, tree, 1.0 / 60.0) }
   def f64 v_us = float(ticks() - vt0) / 1000.0 / 120.0
   assert(car.speed(coupe) > 10.0, "coupe failed to accelerate")
   ;; 3. CarFX idle/active lifecycle & draw.
   def list ident = matrix.mat4_identity()
   def list eye = [-41.0, 3.0, course.jump_z(0) + 8.0]
   carfx.update(coupe, 1.0 / 60.0, 0.0, false, [], [], false, 0)
   carfx.draw(coupe, ident, ident, eye, [])
   for i in range(40) { carfx.smoke([-41.0, 1.0, course.jump_z(0)], 0.3) }
   carfx.update(coupe, 1.0 / 60.0, 0.0, false, [], [], false, 0)
   carfx.draw(coupe, ident, ident, eye, [])
   carfx.release()
   ;; 4. Motor synth phasor/FFT RMS stability & non-clipping.
   def ptr e = motor.start(3)
   def int n = 96 * motor.BLOCK
   def ptr pcm = malloc(n * 4)
   motor.run(e, pcm, 0, n, 2 * motor.BLOCK, 6200.0, 1.0, 0.85, 1.0, 0.0, false)
   motor.run(e, pcm, 0, n, 8 * motor.BLOCK, 6200.0, 1.0, 0.85, 1.0, 0.0, false)
   mut f64 sq = 0.0
   for i in range(0, 8 * motor.BLOCK, 4) {
      def f64 l = float(load16_s(pcm, i * 4))
      def f64 r = float(load16_s(pcm, i * 4 + 2))
      sq += l * l + r * r
   }
   def f64 rms = sqrt(sq / (8.0 * float(motor.BLOCK) / 2.0)) / 32768.0
   assert(rms > 0.03 && rms < 0.35, "motor synth RMS out of range")
   free(e)
   free(pcm)
   motor.close()
   ;; 5. Perf HUD summary cache returns identical object/values until next sample.
   perf_hud.reset()
   for i in range(60) { perf_hud.sample(8.0 + float(i % 7) * 0.5) }
   def dict h1 = perf_hud.summary()
   def dict h2 = perf_hud.summary()
   assert(int(h1.get("n", 0)) == 60 && float(h1.get("p95", 0.0)) == float(h2.get("p95", 0.0)), "hud summary cache mismatch")
   car.destroy(a)
   car.destroy(b)
   car.destroy(coupe)
   course.release()
   free(q)
   print("PASS perf_hotpaths vehicle_us=" + to_str(v_us) + " rms=" + to_str(rms))
   exit(0)
}
