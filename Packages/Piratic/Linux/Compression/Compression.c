#include "Compression.h"
#include <zlib.h>

size_t compression_decode_buffer(uint8_t *dst, size_t dst_size, const uint8_t *src, size_t src_size,
                                 void *scratch, compression_algorithm algorithm) {
  z_stream stream = {0};
  (void)scratch;
  if (algorithm != COMPRESSION_ZLIB || inflateInit2(&stream, -MAX_WBITS) != Z_OK) return 0;
  stream.next_in = (Bytef *)src;
  stream.avail_in = (uInt)src_size;
  stream.next_out = dst;
  stream.avail_out = (uInt)dst_size;
  int status = inflate(&stream, Z_FINISH);
  size_t written = stream.total_out;
  inflateEnd(&stream);
  // As Apple's: a full `dst` is not an error.
  return status == Z_STREAM_END || status == Z_BUF_ERROR || status == Z_OK ? written : 0;
}
