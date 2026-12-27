// Stands in for Apple's `Compression` when the logic modules are built on Linux: what
// they call, over the system's zlib.
#ifndef PIRATIC_COMPRESSION_H
#define PIRATIC_COMPRESSION_H

#include <stddef.h>
#include <stdint.h>

typedef enum { COMPRESSION_ZLIB = 0x205 } compression_algorithm;

/// Raw deflate (RFC 1951) from `src` to `dst`; the number of bytes written, 0 on failure.
size_t compression_decode_buffer(uint8_t *dst, size_t dst_size, const uint8_t *src, size_t src_size,
                                 void *scratch, compression_algorithm algorithm);

/// The same as a stream, under `OutputFilter` (`FoundationGaps`).
void *piratic_inflate_start(void);
/// Inflates `src` as far as `dst` has room. `*src_size` becomes what is left of `src`.
/// The bytes written, or -1 on bad data and after the stream's end.
long piratic_inflate(void *state, const uint8_t *src, size_t *src_size, uint8_t *dst, size_t dst_size);
void piratic_inflate_end(void *state);

#endif
