# CZstd

Zstandard's decoder only, from zstd 1.5.7 (BSD license, see `LICENSE`), so Eave can read the Codex session logs that
Codex compresses as `.jsonl.zst` (ADR 0032).

- `zstddeclib.c` is the upstream single-file decoder, generated without changes from the release tarball
  (`zstd-1.5.7.tar.gz`, sha256 `eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3`) with
  `build/single_file_libs/combine.py -r ../../lib -x legacy/zstd_legacy.h -o zstddeclib.c zstddeclib-in.c`.
  It has no compressor, no legacy formats and no assembly.
- `include/zstd.h` and `include/zstd_errors.h` are the release's `lib` headers, unchanged.

To update, repeat both steps from a newer verified release and rerun the `AgentUsage` tests.
