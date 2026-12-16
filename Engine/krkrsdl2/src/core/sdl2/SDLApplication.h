/* SPDX-License-Identifier: MIT */
/* Copyright (c) Kirikiri SDL2 Developers */

#pragma once
#include "tjsCommHead.h"

extern void krkrsdl2_pre_init_platform(void);
extern void krkrsdl2_set_args(int argc, tjs_char **argv);
extern void krkrsdl2_convert_set_args(int argc, char **argv);
extern bool krkrsdl2_init_platform(void);
extern void krkrsdl2_run_main_loop(void);
extern void krkrsdl2_cleanup(void);
// 绘匣接入用：把游戏根目录指到「文件」里的目录，并允许外部请求退出。
extern "C" void krkrsdl2_set_app_path(const char *utf8_path);
extern "C" void krkrsdl2_request_quit(void);
extern "C" void krkrsdl2_set_embedded(int enabled);
extern "C" int krkrsdl2_pump_once(void);
extern "C" int krkrsdl2_is_terminating(void);
extern "C" int krkrsdl2_script_failed(void);
extern "C" SDL_Window *krkrsdl2_get_sdl_window(void);
