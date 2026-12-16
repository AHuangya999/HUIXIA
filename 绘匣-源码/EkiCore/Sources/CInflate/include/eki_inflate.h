#ifndef EKI_INFLATE_H
#define EKI_INFLATE_H

#include <stddef.h>
#include <stdint.h>

// Decompress a byte range of `src` into a new file at `dst`.
// Returns 0 on success. `out_len` receives the uncompressed size.
int eki_inflate_raw_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len);
int eki_inflate_zlib_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len);
int eki_bz2_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len);

// Buffer inflate for small archive indexes. Returns 0 on success.
int eki_inflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len);
int eki_inflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len);
int eki_deflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len);
int eki_deflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len);

#endif
