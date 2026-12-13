# Museum

[Museum.glb](Museum.glb) contains the sculpture park, material galleries and Motion Lab in one file. Use scene 23 for the isolated Motion Lab with seven authored cameras. The camera, traversal, rig and collision integration probes require this local park file. The 19 smaller GLBs are standalone test cases with their own cameras. [Triangle.gltf](Triangle.gltf) is the minimal engine replay fixture. The six prototype grid images are embedded in the combined file.

Run the viewer from the repository root. Keep `--run=jit` explicit. The default compiler route in the tested build distorted transforms and materials.

```sh
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio --museum --camera "Museum / East concourse"
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio --museum-motion --camera 2 --pose --blender
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio load etc/assets/models/test/Chess.glb --camera 1
```

Open the editor with **F1** and the performance HUD with **F3**. The Camera tab lists 71 views in the park. Choose **Museum / Campus** for a plan view, **Museum / From the lab** for the directory or **Museum / Silhouette** for geometry resolution. Scene 23 isolates the Motion Lab. The white Motion mannequin with an orange visor is the only humanoid in the file. The two older rigs remain in the authoring archive only.

| Saved camera | What to check |
| --- | --- |
| Cam_02_Humanoid_Full | Switch between the reach and step clips. Check shoulder rotation and foot contact. |
| Museum / Silhouette | Compare 12, 24 and 48 line pairs. The center of each target shows where thin geometry breaks up. |
| Normal matrix | Each column compares a nonuniform node scale with the equivalent baked mesh. Check highlight direction. |
| Orrery | Play the nested transforms clip. The moon should orbit the moving planet. |
| Cascade | Play the dynamics clip. Ten tiles tip on fixed edges in sequence. |
| Cam_06_Physics_Bay | Test the stack, hollow vessel and rings with live physics. |

In the Pose tab, click a joint and drag its ring. **R** starts rotation and **X**, **Y**, **Z** set the local axis. **Esc** cancels. **Shift+Tab** toggles snapping. The optional Blender controls enable **G**, **R**, **S** on the selected scene, middle drag for orbit and Shift+middle drag for pan.

## Provenance

These are local engine fixtures. The catalog combines original work with third-party models, including material and texture variants. Museum preparation includes mesh cleanup, texture packing, transforms and camera bookmarks. Review the upstream terms before redistributing either the combined scene or the individual studies. In particular, the [Damaged Helmet source metadata](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DamagedHelmet/metadata.json) lists a noncommercial contribution. The Cow source table gives no clear license.

| File | Source and credits |
| --- | --- |
| [Abalone](Abalone.glb) | Abby Crawford · CC-BY-4.0, Eric Chadwick · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/IridescenceAbalone/LICENSE.md) |
| [Armadillo](Armadillo.glb) | [Stanford Computer Graphics Laboratory](https://graphics.stanford.edu/data/3Dscanrep/) |
| [Avocado](Avocado.glb) | Microsoft (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Avocado/LICENSE.md) |
| [Bunny](Bunny.glb) | [Stanford Computer Graphics Laboratory](https://graphics.stanford.edu/data/3Dscanrep/) |
| [CarbonFibre](CarbonFibre.glb) | Eric Chadwick (Wayfair) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/CarbonFibre/LICENSE.md) |
| [Chess](Chess.glb) | MaterialX Project (ASWF) · CC-BY-4.0, Ed Mackey · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/ABeautifulGame/LICENSE.md) |
| [Cow](Cow.glb) | [Viewpoint Animation Engineering / Sun Microsystems, via Alec Jacobson](https://github.com/alecjacobson/common-3d-test-models) |
| [Dragon](Dragon.glb) | Stanford University Computer Graphics Laboratory · LicenseRef-Stanford-Graphics, Morgan McGuire's Computer Graphics Archive (Morgan McGuire) · LicenseRef-Stanford-Graphics, Adobe (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DragonAttenuation/LICENSE.md) |
| [Duck](Duck.glb) | Sony · SCEA · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Duck/LICENSE.md) |
| [Helmet](Helmet.glb) | ctxwing · CC-BY-4.0, theblueturtle_ · CC-BY-NC-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DamagedHelmet/LICENSE.md) |
| [Lamp](Lamp.glb) | Eric Chadwick (Wayfair) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/StainedGlassLamp/LICENSE.md) |
| [Lantern](Lantern.glb) | sbtron (Microsoft) · CC0-1.0, Frank Galligan · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Lantern/LICENSE.md) |
| [Mannequin](Mannequin.glb) | Meridian museum project |
| [SheenChair](SheenChair.glb) | Eric Chadwick (Wayfair, LLC) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/SheenChair/LICENSE.md) |
| [Sofa](Sofa.glb) | Eric Chadwick (Wayfair, LLC) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/GlamVelvetSofa/LICENSE.md) |
| [Spot](Spot.glb) | [Keenan Crane](https://www.cs.cmu.edu/~kmcrane/Projects/ModelRepository/), CC0 |
| [Suzanne](Suzanne.glb) | Blender Suzanne mesh |
| [Teapot](Teapot.glb) | [Martin Newell, University of Utah, 1975](https://graphics.cs.utah.edu/teapot/) |
| [Watch](Watch.glb) | Eric Chadwick (Darmstadt Graphics Group GmbH) · CC-BY-4.0, Non-copyrightable logo (Khronos Group) · LicenseRef-LegalMark-Khronos, Copyrightable logo (Darmstadt Graphics Group GmbH) · LicenseRef-LegalMark-DGG · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/ChronographWatch/LICENSE.md) |
