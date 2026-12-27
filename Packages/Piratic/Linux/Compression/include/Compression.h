// Stands in for Apple's `Compression` when the logic modules are built on Linux: the one
// call they make, over the system's zlib.
#ifndef PIRATIC_COMPRESSION_H
#define PIRATIC_COMPRESSION_H

#include <stddef.h>
#include <stdint.h>

typedef enum { COMPRESSION_ZLIB = 0x205 } compression_algorithm;

/// Raw deflate (RFC 1951) from `src` to `dst`; the number of bytes written, 0 on failure.
size_t compression_decode_buffer(uint8_t *dst, size_t dst_size, const uint8_t *src, size_t src_size,
                                 void *scratch, compression_algorithm algorithm);

#endif
