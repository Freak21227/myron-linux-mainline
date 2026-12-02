# Turnip for the Adreno 840

Mesa's Vulkan driver (Turnip) with A8XX fixes and features, used for
DXVK/Proton games on the phone. `BASE` is the Mesa `main` commit the
patches apply to; `patches/` are mostly DroidDeck's Linux A8XX work
(https://github.com/Droid-Deck), adapted to that commit:

| Patch | What |
|---|---|
| 0001–0003, 0009 | A8XX register values like the blob (resolve, shader preamble, LRZ color mask, LRZ reset after a pass) |
| 0004 | GMEM autotuner bandwidth multiplier |
| 0005 | `VK_EXT_mesh_shader`, emulated with compute |
| 0006 | half-wave required subgroup size |
| 0007 | cube map direction sanitizing (A8XX GPU hang) |
| 0008 | bindless descriptor invalidation |
| 0010 | faster `subgroupShuffle` with a uniform index |
| 0011, 0012 | vkd3d / UE5 fixes |

## Build

On the phone (or any aarch64 Linux):

```sh
./build-turnip.sh --deps          # once: installs build dependencies (sudo)
./build-turnip.sh                 # clone/update, patch, build, install
```

Options: `--prefix` (default `~/.local/turnip-myron`), `--src` (Mesa
checkout, default `~/src/mesa-turnip`), `--jobs`. Only the Vulkan driver is
built; the system Mesa (OpenGL, the desktop) stays as it is.

## Use

```sh
export VK_ICD_FILENAMES=~/.local/turnip-myron/share/vulkan/icd.d/freedreno_icd.aarch64.json
vulkaninfo --summary
```

Set it per program, or in `~/.profile` to use it for everything Vulkan.
