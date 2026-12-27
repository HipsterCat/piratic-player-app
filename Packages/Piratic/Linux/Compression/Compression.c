#include "Compression.h"
#include <stdlib.h>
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

typedef struct {
  z_stream stream;
  int ended;
} inflate_state;

void *piratic_inflate_start(void) {
  inflate_state *state = calloc(1, sizeof(inflate_state));
  if (state && inflateInit2(&state->stream, -MAX_WBITS) != Z_OK) {
    free(state);
    return NULL;
  }
  return state;
}

long piratic_inflate(void *opaque, const uint8_t *src, size_t *src_size, uint8_t *dst, size_t dst_size) {
  inflate_state *state = opaque;
  if (state->ended) return -1;
  z_stream *stream = &state->stream;
  stream->next_in = (Bytef *)src;
  stream->avail_in = (uInt)*src_size;
  stream->next_out = dst;
  stream->avail_out = (uInt)dst_size;
  int status = inflate(stream, Z_NO_FLUSH);
  *src_size = stream->avail_in;
  if (status == Z_STREAM_END) state->ended = 1;
  if (status != Z_STREAM_END && status != Z_OK && status != Z_BUF_ERROR) return -1;
  return (long)(dst_size - stream->avail_out);
}

void piratic_inflate_end(void *opaque) {
  inflate_state *state = opaque;
  if (!state) return;
  inflateEnd(&state->stream);
  free(state);
}
