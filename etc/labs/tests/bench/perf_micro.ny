;; Deterministic headless microbenchmark suite for Nytrix runtime hot paths.
;; Outputs JSON lines ("BENCH {...}") for perf_suite.ny parsing plus checksums.
use core
use core.math (sqrt, abs, sin, cos)
use core.os (ticks, file_read, exit)
use core.str as str
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f, write_f)
use core.math.physics.trace as cast
use core.math.physics.controller as ctrl
use core.os.render.viewer.play.museum.track as course
use core.os.render.viewer.engine.world.car.carfx as carfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.graphics.geometry.clusters as clusters
use core.os.render.viewer.graphics.visibility.rooms as rooms
use core.os.render.viewer.graphics.visibility.order as vis_order
use core.os.render.viewer.engine.ui.performance as perf_hud
use core.os.sound.game.motor as motor
use core.os.sound.mixer (load16_s)

fn _rss_kb() int {
   match file_read("/proc/self/status") {
      ok(st) -> {
         def int at = str.find(st, "VmRSS:")
         if at < 0 { return -1 }
         def list w = str.split_words(str.str_slice(st, at + 6, min(st.len, at + 40)))
         if w.len == 0 { return -1 }
         return str.atoi(to_str(w[0]))
      }
      err(e) -> { _ = e return -1 }
   }
}

fn _pick_pct(list s, f64 p) f64 {
   def int n = s.len
   if n == 0 { return 0.0 }
   mut int at = int(p * float(n))
   if at >= n { at = n - 1 }
   float(s[at])
}

fn _report(str name, list samples_us, f64 checksum, str unit="us", str extra="") {
   def list s = sorted(samples_us)
   def int n = s.len
   mut f64 sum = 0.0
   for v in s { sum += float(v) }
   def f64 mean = n > 0 ? sum / float(n) : 0.0
   def f64 p50 = _pick_pct(s, 0.50)
   def f64 p95 = _pick_pct(s, 0.95)
   def f64 p99 = _pick_pct(s, 0.99)
   def f64 mx = n > 0 ? float(s[n - 1]) : 0.0
   def f64 mn = n > 0 ? float(s[0]) : 0.0
   mut str line = "BENCH {\"name\":\"" + name + "\",\"n\":" + to_str(n) +
   ",\"unit\":\"" + unit + "\"" +
   ",\"mean_us\":" + str.to_fixed(mean, 3) +
   ",\"min_us\":" + str.to_fixed(mn, 3) +
   ",\"p50_us\":" + str.to_fixed(p50, 3) +
   ",\"p95_us\":" + str.to_fixed(p95, 3) +
   ",\"p99_us\":" + str.to_fixed(p99, 3) +
   ",\"max_us\":" + str.to_fixed(mx, 3) +
   ",\"checksum\":" + str.to_fixed(checksum, 6) +
   ",\"rss_kb\":" + to_str(_rss_kb())
   if extra.len > 0 { line += "," + extra }
   line += "}"
   print(line)
}

fn _bench_vehicle_drive(str tag, str preset_path, ptr q, ptr tree) {
   def ptr v = car.create(spec.load(preset_path))
   assert(v, "valid preset " + preset_path)
   ;; Launch lane 0: straight run-up onto ramp + airborne jump + landing + drift
   car.place(v, -41.0, read_f(v, spec.HEIGHT) + 0.008, course.jump_z(0), 270.0)
   ;; Warmup 120 steps (0.5s)
   car.drive(v, 0.0, 1.0, 0.0, 0.0, 0.0)
   for i in range(120) { _ = car.advance(v, q, tree, car.STEP) }
   mut list samples = []
   mut f64 cksum = 0.0
   mut int total_steps = 0
   ;; 300 frames at 60Hz (5 seconds: 4 substeps per frame = 1200 steps)
   for f in range(300) {
      def f64 steer = f < 100 ? 0.0 : (f < 200 ? 0.55 : -0.65)
      def f64 hand = (f >= 140 && f < 170) ? 1.0 : 0.0
      def f64 boost = (f >= 40 && f < 140) ? 1.0 : 0.0
      car.drive(v, steer, 1.0, 0.0, hand, boost)
      def int t0 = ticks()
      def int st = car.advance(v, q, tree, 0.016666666666666666)
      def int t1 = ticks()
      total_steps += st
      samples = samples.append(float(t1 - t0) / 1000.0)
      cksum += read_f(v, 0) * 0.01 + read_f(v, 1) * 0.1 + read_f(v, 2) * 0.01 + car.speed(v) * 0.001
   }
   _report(tag, samples, cksum, "us", "\"steps\":" + to_str(total_steps) + ",\"final_speed\":" + str.to_fixed(car.speed(v), 3))
   car.destroy(v)
}

fn _bench_vehicle_parked(ptr q, ptr tree) {
   def ptr v = car.create(spec.load("etc/assets/models/vehicles/rally.json"))
   car.place(v, -41.0, read_f(v, spec.HEIGHT) + 0.008, course.jump_z(0), 270.0)
   car.drive(v, 0.0, 0.0, 0.0, 1.0, 0.0)
   for i in range(480) { _ = car.advance(v, q, tree, car.STEP) }
   mut list samples = []
   mut f64 cksum = 0.0
   for f in range(300) {
      def int t0 = ticks()
      _ = car.advance(v, q, tree, 0.016666666666666666)
      def int t1 = ticks()
      samples = samples.append(float(t1 - t0) / 1000.0)
      cksum += read_f(v, 0) + read_f(v, 1) + read_f(v, 2)
   }
   _report("vehicle_rally_parked", samples, cksum, "us", "\"asleep\":" + (car.asleep(v) ? "true" : "false"))
   car.destroy(v)
}

fn _bench_bvh_queries(ptr q, ptr tree) {
   mut list ray_s = []
   mut list sph_s = []
   mut list rec_s = []
   mut f64 rck = 0.0
   mut f64 sck = 0.0
   mut f64 kck = 0.0
   for i in range(200) {
      def f64 x = -41.0 - float(i) * 0.5
      def f64 z = course.jump_z(i % 6)
      def int t0 = ticks()
      def bool h = cast.ray(q, tree, x, 5.0, z, 0.0, -10.0, 0.0)
      def int t1 = ticks()
      ray_s = ray_s.append(float(t1 - t0) / 1000.0)
      rck += h ? cast.fraction(q) : 1.0
      def int t2 = ticks()
      def bool sh = cast.sphere(q, tree, x, 1.5, z, 0.0, -2.0, 0.0, 0.35)
      def int t3 = ticks()
      sph_s = sph_s.append(float(t3 - t2) / 1000.0)
      sck += sh ? cast.fraction(q) : 1.0
      def int t4 = ticks()
      def bool rh = cast.recover(q, tree, x, 0.25, z, 0.45)
      def int t5 = ticks()
      rec_s = rec_s.append(float(t5 - t4) / 1000.0)
      kck += rh ? cast.fraction(q) : 0.0
   }
   _report("bvh_ray_query", ray_s, rck)
   _report("bvh_sphere_query", sph_s, sck)
   _report("bvh_recover_query", rec_s, kck)
}

fn _bench_carfx(ptr q, ptr tree) {
   def ptr v = car.create(spec.load("etc/assets/models/vehicles/rally.json"))
   car.place(v, -41.0, read_f(v, spec.HEIGHT) + 0.008, course.jump_z(0), 270.0)
   def list pipes = [[-0.35, 0.2, -1.9], [0.35, 0.2, -1.9]]
   def list lamps = [[-0.65, 0.65, -1.95], [0.65, 0.65, -1.95]]
   def list ident = matrix.mat4_identity()
   def list eye = [-35.0, 2.5, course.jump_z(0) + 6.0]
   ;; Idle 0-puff path (driving=false avoids audio backend)
   carfx.update(v, 0.0166667, 0.0, false, pipes, lamps, false, 0)
   mut list idle_u = []
   mut list idle_d = []
   for f in range(200) {
      def int t0 = ticks()
      carfx.update(v, 0.0166667, 0.0, false, pipes, lamps, false, 0)
      def int t1 = ticks()
      carfx.draw(v, ident, ident, eye, pipes)
      def int t2 = ticks()
      idle_u = idle_u.append(float(t1 - t0) / 1000.0)
      idle_d = idle_d.append(float(t2 - t1) / 1000.0)
   }
   _report("carfx_idle_update", idle_u, float(idle_u.len))
   _report("carfx_idle_draw", idle_d, float(idle_d.len))
   ;; Worst-case heavy: fill all 700 puff slots with sparks/smoke/chips + nitro
   car.drive(v, 0.4, 1.0, 0.0, 1.0, 1.0)
   for s in range(60) {
      _ = car.advance(v, q, tree, car.STEP)
      carfx.update(v, 0.0166667, 0.0, false, pipes, lamps, true, 0)
   }
   for b in range(50) {
      def f64 x = read_f(v, 0), y = read_f(v, 1), z = read_f(v, 2)
      carfx.smoke([x + float(b % 7) * 0.2, y, z], 0.4)
      carfx.burst([x, y, z], [0.0, 1.0, 0.0], 14, b % 2)
   }
   mut list heavy_u = []
   mut list heavy_d = []
   mut f64 hck = 0.0
   for f in range(120) {
      if (f % 4) == 0 {
         def f64 x = read_f(v, 0), y = read_f(v, 1), z = read_f(v, 2)
         carfx.burst([x, y, z], [0.0, 1.0, 0.0], 12, f % 2)
         carfx.smoke([x, y, z], 0.5)
      }
      def int t0 = ticks()
      carfx.update(v, 0.0166667, 0.0, false, pipes, lamps, true, 0)
      def int t1 = ticks()
      carfx.draw(v, ident, ident, eye, pipes)
      def int t2 = ticks()
      heavy_u = heavy_u.append(float(t1 - t0) / 1000.0)
      heavy_d = heavy_d.append(float(t2 - t1) / 1000.0)
      hck += float(f)
   }
   _report("carfx_heavy_update", heavy_u, hck)
   _report("carfx_heavy_draw", heavy_d, hck)
   carfx.release()
   car.destroy(v)
}

fn _bench_motor_phase(str name, ptr e, ptr pcm, int blocks, f64 rpm, f64 load, f64 boost, f64 limiter, bool shift) {
   def int n = blocks * motor.BLOCK
   mut list samples = []
   mut f64 sum_sq = 0.0
   mut f64 cksum = 0.0
   ;; Warmup 2 blocks
   motor.run(e, pcm, 0, n, 2 * motor.BLOCK, rpm, load, boost, 1.0, limiter, shift)
   for b in range(24) {
      def int t0 = ticks()
      motor.run(e, pcm, 0, n, 4 * motor.BLOCK, rpm, load, boost, 1.0, limiter, shift && b == 0)
      def int t1 = ticks()
      samples = samples.append(float(t1 - t0) / 1000.0 / 4.0)
      for i in range(0, 4 * motor.BLOCK, 8) {
         def f64 l = float(load16_s(pcm, i * 4))
         def f64 r = float(load16_s(pcm, i * 4 + 2))
         sum_sq += l * l + r * r
         cksum += l * 0.0001 + r * 0.00003
      }
   }
   def f64 rms = sqrt(sum_sq / (24.0 * 4.0 * float(motor.BLOCK) / 4.0)) / 32768.0
   _report(name, samples, cksum, "us/block", "\"rms\":" + str.to_fixed(rms, 6))
}

fn _bench_motor() {
   def int t0 = ticks()
   def ptr e = motor.start(3)
   def int t1 = ticks()
   def ptr pcm = malloc(96 * motor.BLOCK * 4)
   print("BENCH {\"name\":\"motor_start_init\",\"n\":1,\"unit\":\"us\",\"mean_us\":" + str.to_fixed(float(t1 - t0) / 1000.0, 3) + ",\"p50_us\":" + str.to_fixed(float(t1 - t0) / 1000.0, 3) + ",\"p95_us\":" + str.to_fixed(float(t1 - t0) / 1000.0, 3) + ",\"p99_us\":" + str.to_fixed(float(t1 - t0) / 1000.0, 3) + ",\"max_us\":" + str.to_fixed(float(t1 - t0) / 1000.0, 3) + ",\"checksum\":0.0,\"rss_kb\":" + to_str(_rss_kb()) + "}")
   _bench_motor_phase("motor_synth_idle", e, pcm, 96, 950.0, 0.0, 0.0, 0.0, false)
   _bench_motor_phase("motor_synth_wot", e, pcm, 96, 6200.0, 1.0, 0.85, 0.0, false)
   _bench_motor_phase("motor_synth_limiter_shift", e, pcm, 96, 7800.0, 1.0, 1.0, 1.0, true)
   free(e)
   free(pcm)
   ;; Muted/closed path overhead
   mut list mute_s = []
   for i in range(200) {
      def int mt0 = ticks()
      motor.close()
      def int mt1 = ticks()
      mute_s = mute_s.append(float(mt1 - mt0) / 1000.0)
   }
   _report("motor_closed_noop", mute_s, 0.0)
}

fn _bench_perf_hud() {
   perf_hud.reset()
   for i in range(120) {
      perf_hud.sample(8.0 + float(i % 17) * 0.45)
   }
   def dict r = {
      "backend": "vk", "draws": 420, "indexed_draws": 390, "flushes": 2,
      "triangles": 185000, "submitted_vertices": 555000,
      "pipeline_binds": 24, "descriptor_binds": 110,
      "begin_ms": 0.42, "end_ms": 0.88
   }
   def dict scene = {"physics": {"ms": 1.25, "contacts": 18, "active": 6, "sleeping": 24}}
   mut list sum_s = []
   mut list desc_s = []
   mut list det_s = []
   mut f64 cksum = 0.0
   for i in range(200) {
      perf_hud.sample(10.0 + float(i % 11) * 0.7)
      def int t0 = ticks()
      def dict h = perf_hud.summary()
      def int t1 = ticks()
      def list rows = perf_hud.describe(r, scene, 1.1, 4.2, 0.8)
      def int t2 = ticks()
      def list det = perf_hud.detail_groups(h, r, scene, 1.1, 4.2, 0.8, 1.25, 120, 18, 42, 0.3, 0.2, 6.1)
      def int t3 = ticks()
      sum_s = sum_s.append(float(t1 - t0) / 1000.0)
      desc_s = desc_s.append(float(t2 - t1) / 1000.0)
      det_s = det_s.append(float(t3 - t2) / 1000.0)
      cksum += float(rows.len) + float(det.len)
   }
   _report("hud_summary", sum_s, cksum)
   _report("hud_describe", desc_s, cksum)
   _report("hud_detail_groups", det_s, cksum)
}

fn _bench_physics_controller(ptr q, ptr tree) {
   def dict body = ctrl.spawn(-41.0, 2.0, course.jump_z(0), 270.0)
   ;; Warmup 30 frames to settle on ground
   for w in range(30) {
      def dict inp = {"yaw": 270.0, "pitch": 0.0, "key_w": true, "key_shift": false, "key_space": false, "key_c": false}
      ctrl.advance(body, q, tree, inp, 0.016666666666666666)
   }
   mut list samples = []
   mut f64 cksum = 0.0
   ;; 300 frames at 60Hz: sprint, turn, single jumps (spaced 60 frames apart so never triple-jump), crouch
   for f in range(300) {
      def f64 yaw = 270.0 + sin(float(f) * 0.05) * 35.0
      def bool sprint = (f % 100) < 60
      def bool jump = (f % 60) == 10
      def bool crouch = (f % 100) >= 75 && (f % 100) < 90
      def dict inp = {
         "yaw": yaw,
         "pitch": sin(float(f) * 0.03) * 8.0,
         "key_w": true,
         "key_d": (f % 80) < 20,
         "key_a": (f % 80) >= 40 && (f % 80) < 60,
         "key_shift": sprint,
         "key_space": jump,
         "key_c": crouch
      }
      def int t0 = ticks()
      ctrl.advance(body, q, tree, inp, 0.016666666666666666)
      def int t1 = ticks()
      samples = samples.append(float(t1 - t0) / 1000.0)
      cksum += float(body["x"]) * 0.01 + float(body["y"]) * 0.1 + float(body["z"]) * 0.01 + float(body["vy"]) * 0.001
   }
   _report("physics_controller_step", samples, cksum)
}

fn _bench_culling_and_batching() {
   def int N_BOX = 1024
   def ptr p_frust = clusters.create(16)
   def ptr boxes = malloc(N_BOX * 48)
   def ptr flags = malloc(N_BOX)
   def ptr slab = malloc(N_BOX * 16)
   assert(p_frust && boxes && flags && slab, "cull alloc")
   for i in range(N_BOX) {
      def f64 gx = float((i % 32) - 16) * 4.5
      def f64 gy = float(((i / 32) % 4)) * 3.0 + 1.0
      def f64 gz = float((i / 128) - 4) * 5.0
      write_f(boxes, i * 6 + 0, gx)
      write_f(boxes, i * 6 + 1, gy)
      write_f(boxes, i * 6 + 2, gz)
      write_f(boxes, i * 6 + 3, 1.2 + float(i % 5) * 0.25)
      write_f(boxes, i * 6 + 4, 1.0 + float(i % 3) * 0.3)
      write_f(boxes, i * 6 + 5, 1.2 + float(i % 4) * 0.25)
      store8(flags, 1, i)
   }
   def list proj = matrix.mat4_perspective(1.04719755, 16.0 / 9.0, 0.1, 500.0)
   mut list frust_s = []
   mut f64 fck = 0.0
   for f in range(200) {
      def f64 a = float(f) * 0.0314159265
      def f64 ex = sin(a) * 18.0, ez = cos(a) * 18.0
      def list view = matrix.mat4_look_at_xyz(ex, 6.0, ez, 0.0, 2.0, 0.0, 0.0, 1.0, 0.0)
      def list vp = matrix.mat4_mul(proj, view)
      def int t0 = ticks()
      _ = clusters.frustum_vk(p_frust, vp)
      def int seen = clusters.cull_boxes(p_frust, boxes, flags, N_BOX, slab, 16, 0)
      def int t1 = ticks()
      frust_s = frust_s.append(float(t1 - t0) / 1000.0)
      fck += float(seen)
   }
   _report("cull_frustum_boxes", frust_s, fck)
   free(slab)
   free(flags)
   free(boxes)
   clusters.release(p_frust)
   ;; Cluster LOD cut + backface cone + frustum traversal
   def int N_CLUST = 512
   def ptr cl = clusters.create(N_CLUST)
   assert(cl, "cluster alloc")
   for i in range(N_CLUST) {
      def f64 gx = float((i % 16) - 8) * 6.0
      def f64 gy = float(((i / 16) % 4)) * 3.5 + 1.0
      def f64 gz = float((i / 64) - 4) * 6.0
      def f64 err = float(i % 4) * 0.015
      def f64 perr = err + 0.08 + float(i % 3) * 0.05
      _ = clusters.put(cl, i, gx, gy, gz, 2.5, 0.0, 0.0, 1.0, 0.65, err, perr)
   }
   mut list lod_s = []
   mut f64 lck = 0.0
   for f in range(200) {
      def f64 a = float(f) * 0.0314159265
      def f64 ex = sin(a) * 28.0, ez = cos(a) * 28.0
      def list view = matrix.mat4_look_at_xyz(ex, 8.0, ez, 0.0, 2.0, 0.0, 0.0, 1.0, 0.0)
      def list vp = matrix.mat4_mul(proj, view)
      def int t0 = ticks()
      _ = clusters.frustum_vk(cl, vp)
      def int cut_n = clusters.select_cut(cl, ex, 8.0, ez, 900.0, 1.5, true, true, 0.1, 0)
      def int t1 = ticks()
      lod_s = lod_s.append(float(t1 - t0) / 1000.0)
      lck += float(cut_n)
   }
   _report("cull_cluster_lod_cut", lod_s, lck)
   clusters.release(cl)
   ;; Room/portal visibility culling over an 8-room gallery
   mut list room_defs = []
   for r in range(8) {
      def f64 rx0 = float((r % 4) * 16 - 32)
      def f64 rz0 = float((r / 4) * 16 - 16)
      def list doors = [[0, rx0 + 16.0, rz0 + 6.0, rz0 + 10.0, 3.2], [1, rz0 + 16.0, rx0 + 6.0, rx0 + 10.0, 3.2]]
      room_defs = room_defs.append([rx0, rx0 + 16.0, rz0, rz0 + 16.0, 5.0, true, doors])
   }
   rooms.build(room_defs)
   rooms.place(matrix.mat4_identity())
   def ptr rp = clusters.create(8)
   mut list room_s = []
   mut f64 rck = 0.0
   for f in range(150) {
      def f64 a = float(f) * 0.0418879
      def f64 ex = -8.0 + sin(a) * 12.0, ez = 0.0 + cos(a) * 10.0
      def list view = matrix.mat4_look_at_xyz(ex, 1.7, ez, ex + cos(a) * 8.0, 1.5, ez - sin(a) * 8.0, 0.0, 1.0, 0.0)
      def list vp = matrix.mat4_mul(proj, view)
      def int t0 = ticks()
      _ = clusters.frustum_vk(rp, vp)
      _ = rooms.aim(rp)
      mut int vis_cnt = 0
      for b in range(256) {
         def f64 bx = float((b % 16) * 4 - 30)
         def f64 bz = float((b / 16) * 2 - 15)
         if rooms.sees(bx, 1.5, bz, 0.9, 1.2, 0.9) { vis_cnt += 1 }
      }
      def int t1 = ticks()
      room_s = room_s.append(float(t1 - t0) / 1000.0)
      rck += float(vis_cnt)
   }
   _report("cull_rooms_visibility", room_s, rck)
   clusters.release(rp)
   rooms.forget()
   ;; Draw command batching/sorting with spatial disjointness preservation
   def int N_DRAWS = 256
   mut list base_parts = []
   mut list base_keys = []
   mut list base_boxes = []
   for i in range(N_DRAWS) {
      base_parts = base_parts.append(i)
      ;; Interleaved material/pipeline keys so sorting performs real reorders
      base_keys = base_keys.append(((i * 37) % 16) * 8 + ((i * 13) % 8))
      def f64 bx = float((i % 16) * 3)
      def f64 bz = float((i / 16) * 3)
      base_boxes = base_boxes.append(vis_order.bounds([bx, 0.0, bz], [bx + 2.2, 2.0, bz + 2.2]))
   }
   mut list ord_s = []
   mut f64 ock = 0.0
   for it in range(60) {
      def list parts = clone(base_parts)
      def list keys = clone(base_keys)
      def list bxs = clone(base_boxes)
      def int t0 = ticks()
      def list out = vis_order.order(parts, keys, bxs)
      def int t1 = ticks()
      ord_s = ord_s.append(float(t1 - t0) / 1000.0)
      ock += float(int(out[0]) + int(out[N_DRAWS / 2]) + int(out[N_DRAWS - 1]))
   }
   _report("draw_batch_order", ord_s, ock)
}

#main {
   def int build_t0 = ticks()
   course.prepare(false)
   def int build_t1 = ticks()
   def ptr tree = course.tree()
   def ptr q = cast.query()
   print("BENCH {\"name\":\"track_bvh_build\",\"n\":1,\"unit\":\"us\",\"mean_us\":" + str.to_fixed(float(build_t1 - build_t0) / 1000.0, 3) + ",\"p50_us\":" + str.to_fixed(float(build_t1 - build_t0) / 1000.0, 3) + ",\"p95_us\":" + str.to_fixed(float(build_t1 - build_t0) / 1000.0, 3) + ",\"p99_us\":" + str.to_fixed(float(build_t1 - build_t0) / 1000.0, 3) + ",\"max_us\":" + str.to_fixed(float(build_t1 - build_t0) / 1000.0, 3) + ",\"checksum\":" + to_str(tri.nodes(tree)) + ",\"rss_kb\":" + to_str(_rss_kb()) + "}")
   _bench_bvh_queries(q, tree)
   _bench_vehicle_drive("vehicle_rally_drive_coupe", "etc/assets/models/vehicles/coupe.json", q, tree)
   _bench_vehicle_drive("vehicle_rally_drive_crawler", "etc/assets/models/vehicles/monster.json", q, tree)
   _bench_vehicle_parked(q, tree)
   _bench_carfx(q, tree)
   _bench_motor()
   _bench_perf_hud()
   _bench_physics_controller(q, tree)
   _bench_culling_and_batching()
   course.release()
   free(q)
   print("MICRO-DONE")
   exit(0)
}
