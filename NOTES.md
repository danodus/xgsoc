# Performance improvements

## Potential fill rate performance improvements with Graphite?

The current design has several concrete fill-rate bottlenecks, and the new `vram_ack_i` is a good foundation for addressing them. The ack change itself is behavior-neutral, but it makes request pipelining possible.

### 1. Fast clear / streaming writes — likely the biggest quick win

`CLEAR_FB0` and `CLEAR_DEPTH0` in `graphite_command_processor.sv` write one 16-bit word per acknowledged transaction. Because the request is held until `ack`, and `cache_controller.sv` suppresses the same address on the ready cycle, each clear word takes about two CPU cycles minimum.

For 640×480, clearing color and depth is 614,400 halfword writes — about 1.23M cycles, or ~49 ms at 25 MHz, even with 100% cache hits. That is huge before drawing starts.

Opportunities:
- Clear two pixels per transaction by writing `{data, data}` as an aligned 32-bit word. The cache already has a 32-bit datapath and byte masks.
- Present the next word during the ready cycle or use a small FIFO so the cache can accept one word per cycle.
- Avoid read-for-ownership on full-line clears. Currently a write miss with a clean victim goes through `ST_FILL`, reading the whole 256-byte line from SDRAM just to overwrite it. A write-no-allocate/full-line-clear path would remove that wasted SDRAM traffic.
- Ultimately, a dedicated burst clear could approach SDRAM bandwidth rather than running through per-word cache handshakes.

This is relatively contained and could give a large frame-time improvement, especially before more invasive rasterizer changes.

### 2. Decouple the rasterizer pipeline from memory waits

In `graphite_rasterizer.v`, `mem_stall` freezes nearly the whole pipeline whenever any VRAM request is waiting. `mult_state` is also gated by `!mem_stall`, so perspective arithmetic and VRAM latency are serialized instead of overlapped. Three memory operations per visible pixel — depth read, depth write, framebuffer write — plus texture/shadow reads each pay their own request/ack latency.

Also, `zb_collision` conservatively stalls whenever stage 3 and stage 5 are both active, even when they are working on unrelated pixels.

Improvements:
- Replace the global `stall` with per-stage valid/ready or small skid buffers so the multiplier can work on one pixel while another waits for VRAM.
- Queue independent ZB/FB requests instead of freezing everything.
- Add a small write buffer for framebuffer/ZB writes; drain it before the next triangle or swap. This hides write latency and lets writes be combined with adjacent pixels.
- Replace the blanket `zb_collision` stall with normal port arbitration or a request queue.

### 3. Reduce VRAM transactions per pixel

A typical visible textured, depth-tested, shadowed pixel currently generates up to five serialized accesses: depth read, texture read, shadow read, depth write, framebuffer write. Alpha blending adds a destination read.

Useful directions:
- **Combine adjacent pixel writes** into 32-bit cache words for framebuffer and Z-buffer. Since scanning is mostly horizontal, a two-pixel write combiner can halve write transaction count.
- **Add a local BRAM texture/shadow cache.** Textures and shadow maps are small — 32×32 or 64×64 texels — and the synthesis logs show room in BRAM even though DSPs are nearly full. Serving texture/shadow fetches from local BRAM would remove one or two serialized VRAM accesses per pixel. It would need invalidation/coherency handling, but the win could be substantial.
- **Longer term: tile or line buffers in BRAM** for depth and color. Render a tile locally, perform depth test/write and color writes at BRAM speed, then flush the tile once. That eliminates most per-pixel external depth/color traffic, though it is a much larger architectural change because it interacts with triangle ordering and swap/flush behavior.

### 4. Perspective multiplier throughput

For perspective-correct draws, every visible pixel spends three multiplier cycles; shadowed draws spend four. That alone caps throughput at one visible pixel per 3–4 cycles even if VRAM were instantaneous.

The outputs need far fewer bits than the current 32×32 products carry: texture coordinates are effectively 12-bit integer values and colors are 8-bit. Narrowing/rounding the operands to fit 18×18 DSPs, or adding limited multiplier parallelism, could reduce this to one or two cycles per pixel. However, DSPs are already tight (logs show roughly 25 of 28 `MULT18X18D` used), so narrowing operands is probably necessary before adding multipliers. Golden-image regression would be important here.

### 5. Bounding-box/scan overhead

The scanner still walks horizontal bounding-box spans and discards outside pixels. Row-span start/end logic or tiled/quad coverage could avoid empty cycles, especially for small or thin triangles. This is lower priority for large fills, where memory and multiplier stalls dominate.

### Suggested order

1. Profile clear vs. draw time (the test program already exposes timers for clear and triangle rasterization).
2. Optimize clear first: 32-bit writes, pipelined handshake, no read-for-ownership.
3. Add write buffering/combining and relax global `mem_stall`/`zb_collision`.
4. Add a local texture/shadow cache or tile buffer.
5. Revisit multiplier precision/parallelism once memory traffic is no longer the bottleneck.

No code changes made yet; this is based on the current RTL and cache/arbitration structure.
