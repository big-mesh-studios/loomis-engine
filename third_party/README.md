# Third-party sources

- `stb_vorbis.c` — stb_vorbis v1.25 by Sean Barrett, public domain / MIT (see the header in the
  file). Fetched from https://github.com/nothings/stb. Used only by the native `loomis-assetc`
  cooker to decode OGG Vorbis project sounds into PCM for runtime packs.
- `stb_truetype.h` — stb_truetype v1.28 by Sean Barrett, public domain / MIT (see the header in
  the file). Fetched from https://github.com/nothings/stb. Wrapped by `src/ui/font_stb.c` and
  used by the engine UI font provider to decode TrueType metrics and rasterise glyphs without
  FreeType or a platform font library.
