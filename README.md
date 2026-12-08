# MATLAB Fast C3D Reader

High-performance pure-MATLAB & GNU Octave binary parser for `.c3d` motion capture files (3D marker trajectories, camera masks, residuals, and analog channels) with zero external dependencies (no BTK or ezc3d required).

> Looking for Python / NumPy? Check out the sister repository: [`python-fast-c3d-reader`](https://github.com/andreapasotti-eng/python-fast-c3d-reader).

## Features

- Supports floating-point (`Scale < 0`) and 16-bit integer (`Scale >= 0`) `.c3d` formats
- Supports Intel little-endian, MIPS big-endian, and DEC VAX encodings
- Handles markers + analog, markers-only, and analog-only acquisitions cleanly
- Three specialized readers in `src/`:
  - `c3d_read_ultra_optimized_fixed.m` — vectorized frame-by-frame reader with per-frame analog blocks
  - `c3d_read_safe_fast.m` — chunk-buffered reader (1000 frames/chunk) with header & file-size validation
  - `c3d_read_2gb_optimized.m` — low-memory streaming reader designed for multi-gigabyte C3D files

## Requirements

- MATLAB core or GNU Octave (zero external toolboxes or MEX binaries required)

## Quick Start, Automated Tests & Benchmarks

All tests, demos, and benchmarks generate 100% synthetic `.c3d` files in `tempdir` (no external sample files required) and clean up automatically:

```matlab
addpath('src', 'tests', 'examples', 'benchmarks');

% 1. Run automated verification suite (Float, Int16 + occluded markers, Markers-only, Analog-only)
run('tests/test_c3d_readers.m');

% 2. Run synthetic multi-size throughput benchmark vs naive scalar loop (and optional ezc3dRead)
run('benchmarks/benchmark_c3d.m');

% 3. Run synthetic gait demo and export showcase figure to docs/demo_c3d_output.png
run('examples/demo_c3d_reader.m');
```

## Benchmark (GNU Octave 11.3.0, Apple Silicon)

![C3D Reader Benchmark](docs/benchmark_c3d.png)

Measured via `benchmark_c3d(3, false)` on synthetic `.c3d` files (warm-up + median of 3 runs) against a standard unvectorized per-marker loop baseline (`naive_baseline`):

| Dataset | Size (MB) | Reader | Median Time (ms) | Throughput (MB/s) | Speedup vs Naive |
|---|---:|---|---:|---:|---:|
| Small_Float (1500f, 20m, 8a) | 0.92 | `naive_baseline` | 564.07 | 1.62 | 1.0x |
| Small_Float (1500f, 20m, 8a) | 0.92 | `ultra_optimized_fixed` | 51.70 | 17.73 | 10.9x |
| Small_Float (1500f, 20m, 8a) | 0.92 | `safe_fast` | 47.85 | 19.15 | **11.8x** |
| Small_Float (1500f, 20m, 8a) | 0.92 | `2gb_optimized` | 51.45 | 17.81 | 11.0x |
| Medium_Float (4500f, 40m, 16a) | 5.49 | `naive_baseline` | 3355.64 | 1.64 | 1.0x |
| Medium_Float (4500f, 40m, 16a) | 5.49 | `ultra_optimized_fixed` | 167.72 | 32.76 | 20.0x |
| Medium_Float (4500f, 40m, 16a) | 5.49 | `safe_fast` | 155.42 | 35.35 | **21.6x** |
| Medium_Float (4500f, 40m, 16a) | 5.49 | `2gb_optimized` | 166.72 | 32.95 | 20.1x |
| Medium_Int16 (4500f, 40m, 16a) | 2.75 | `naive_baseline` | 3794.19 | 0.72 | 1.0x |
| Medium_Int16 (4500f, 40m, 16a) | 2.75 | `ultra_optimized_fixed` | 216.41 | 12.70 | 17.5x |
| Medium_Int16 (4500f, 40m, 16a) | 2.75 | `safe_fast` | 205.83 | 13.35 | **18.4x** |
| Medium_Int16 (4500f, 40m, 16a) | 2.75 | `2gb_optimized` | 216.88 | 12.67 | 17.5x |
| Large_Float (10000f, 50m, 16a) | 13.73 | `naive_baseline` | 8115.86 | 1.69 | 1.0x |
| Large_Float (10000f, 50m, 16a) | 13.73 | `ultra_optimized_fixed` | 373.22 | 36.80 | 21.7x |
| Large_Float (10000f, 50m, 16a) | 13.73 | `safe_fast` | 345.78 | 39.72 | **23.5x** |
| Large_Float (10000f, 50m, 16a) | 13.73 | `2gb_optimized` | 367.53 | 37.37 | 22.1x |

*(In MATLAB with JIT compilation, absolute throughputs are typically even higher while preserving similar speedup ratios over scalar loops.)*

## Scope & Limitations

These readers are designed for high-speed batch extraction of the C3D binary header (`nMarkers`, `nAnalogChannels`, `frameRate`, `analogFrameRate`, `startFrame`, `endFrame`, `scale`), 3D marker trajectories (`markers`, `cameraInfo`, `residualError`), and `analog` channels. They intentionally skip parsing the optional ASCII/binary C3D parameter block (such as `POINT:LABELS`, `ANALOG:LABELS`, or `FORCE_PLATFORM` metadata).

## License

MIT License — see [LICENSE](LICENSE).
