/* Ogg Vorbis 解码实现。符号在编进静态库之前改名，避免和 ONScripter 里的另一份 stb_vorbis 撞名。
 * FAudio 这份 stb 把标准库 include 关掉了，这里自己补上。
 */
#include <alloca.h>
#include <assert.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define FAudio_alloca(x) alloca(x)
#define FAudio_dealloca(x) ((void)(x))
#define FAUDIOAPI
#define STB_VORBIS_NO_STDIO
#define STB_VORBIS_NO_PUSHDATA_API
#define STB_VORBIS_NO_INTEGER_CONVERSION
#include "stb_vorbis.h"
