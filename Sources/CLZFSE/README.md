# CLZFSE

Apple's open-source LZFSE reference library, version 1.0 (https://github.com/lzfse/lzfse), BSD-3-Clause
(see `LICENSE`). Copied unchanged from `lzfse_1.0.orig.tar.gz` (SHA-256
`cf85f373f09e9177c0b21dbfbb427efaedc02d035d2aade65eb58a3cbf9ad267`), without the command-line tool
`lzfse_main.c`.

Only builds off Apple platforms (Windows, Linux): there `BlockCompression` uses it to read and write the
same LZFSE that the Compression framework writes on a Mac (packed road areas in a library's road cache,
the bundled time zone index). On Apple platforms the Compression framework is used and this target is
not linked.
