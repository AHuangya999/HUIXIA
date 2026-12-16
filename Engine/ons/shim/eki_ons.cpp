/* 绘匣的 ONScripter 启动器。
 * 不走官方 main：官方 iOS 会把游戏拷进 Caches，结束时 exit()。
 * 这里直接把书架上的目录交给 setArchivePath / setSaveDir，结束时跳回 start。
 */
#include "ONScripter.h"
#include "gbk2utf16.h"
#include "sjis2utf16.h"

#include <csetjmp>
#include <cstring>
#include <dispatch/dispatch.h>
#include <new>
#include <string>

alignas(ONScripter) static unsigned char g_ons_mem[sizeof(ONScripter)];
ONScripter &ons = *reinterpret_cast<ONScripter *>(g_ons_mem);

Coding2UTF16 *coding2utf16 = NULL;
std::string g_stdoutpath = "stdout.txt";
std::string g_stderrpath = "stderr.txt";

static jmp_buf g_jump;
static volatile sig_atomic_t g_ready = 0;
static volatile sig_atomic_t g_error = 0;
static volatile sig_atomic_t g_alive = 0;
static volatile sig_atomic_t g_constructed = 0;
static volatile sig_atomic_t g_jumping = 0;

static SDL_Window *g_dead_window = NULL;
static SDL_Renderer *g_dead_renderer = NULL;
static SDL_Texture *g_dead_texture = NULL;
static SDL_Texture *g_dead_blt = NULL;

extern "C" void playVideoIOS(const char *, bool, bool)
{
}

extern "C" void eki_ons_ended(void)
{
    if (!g_ready || g_jumping) return;
    g_jumping = 1;
    g_alive = 0;
    longjmp(g_jump, 1);
}

extern "C" void eki_ons_fail(void)
{
    g_error = 1;
    eki_ons_ended();
}

extern "C" const char *eki_ons_version(void)
{
    return "6.19";
}

static int g_dead_generation = 0;

extern "C" void eki_ons_release_window(void)
{
    // 先摘掉指针再拆。拆窗口时主循环可能重入，第二次进来应当看到空的。
    // 代数往前走，已经排好的延迟拆窗口会发现自己过期。
    ++g_dead_generation;
    SDL_Texture *texture = g_dead_texture;
    SDL_Texture *blt = g_dead_blt;
    SDL_Renderer *renderer = g_dead_renderer;
    SDL_Window *window = g_dead_window;
    g_dead_texture = NULL;
    g_dead_blt = NULL;
    g_dead_renderer = NULL;
    g_dead_window = NULL;
    if (texture) SDL_DestroyTexture(texture);
    if (blt) SDL_DestroyTexture(blt);
    if (renderer) SDL_DestroyRenderer(renderer);
    if (window) SDL_DestroyWindow(window);
}

extern "C" void eki_ons_retire_window(SDL_Window *window, SDL_Renderer *renderer, SDL_Texture *texture, SDL_Texture *blt)
{
    if (g_dead_window || g_dead_renderer || g_dead_texture || g_dead_blt) {
        eki_ons_release_window();
    }
    g_dead_window = window;
    g_dead_renderer = renderer;
    g_dead_texture = texture;
    g_dead_blt = blt;
}

struct DeadSet {
    int generation;
    SDL_Window *window;
    SDL_Renderer *renderer;
    SDL_Texture *texture;
    SDL_Texture *blt;
};

static void release_captured(void *ctx)
{
    DeadSet *dead = static_cast<DeadSet *>(ctx);
    // 下一局如果已经自己拆过，这一次延迟就不能再拆，否则会拆到新窗口。
    if (dead->generation == g_dead_generation) {
        if (g_dead_window == dead->window) g_dead_window = NULL;
        if (g_dead_renderer == dead->renderer) g_dead_renderer = NULL;
        if (g_dead_texture == dead->texture) g_dead_texture = NULL;
        if (g_dead_blt == dead->blt) g_dead_blt = NULL;
        if (dead->texture) SDL_DestroyTexture(dead->texture);
        if (dead->blt) SDL_DestroyTexture(dead->blt);
        if (dead->renderer) SDL_DestroyRenderer(dead->renderer);
        if (dead->window) SDL_DestroyWindow(dead->window);
    }
    delete dead;
}

static void schedule_release(void)
{
    // 等返回书架的淡出结束再拆。点按钮的这一下不能拆，Metal 的在途帧会偶发把进程打掉。
    DeadSet *dead = new DeadSet;
    dead->generation = ++g_dead_generation;
    dead->window = g_dead_window;
    dead->renderer = g_dead_renderer;
    dead->texture = g_dead_texture;
    dead->blt = g_dead_blt;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                     dispatch_get_main_queue(), dead, release_captured);
}

static void tap_key(SDL_Keycode sym)
{
    SDL_Event event;
    SDL_zero(event);
    event.type = SDL_KEYUP;
    event.key.state = SDL_RELEASED;
    event.key.keysym.sym = sym;
    event.key.keysym.scancode = SDL_GetScancodeFromKey(sym);
    SDL_PushEvent(&event);
}

extern "C" void eki_ons_command(int command)
{
    if (!g_alive) return;
    switch (command) {
    case 1: tap_key(SDLK_a); break;       /* 自动 */
    case 2: tap_key(SDLK_s); break;       /* 快进 */
    case 3: tap_key(SDLK_ESCAPE); break;  /* 游戏自己的系统菜单 */
    case 4: tap_key(SDLK_LEFT); break;    /* 回想 */
    default: break;
    }
}

extern "C" int eki_ons_mode(void)
{
    if (!g_alive) return 0;
    return ons.getSkip();
}

extern "C" void eki_ons_request_quit(void)
{
    SDL_Event event;
    SDL_zero(event);
    event.type = SDL_QUIT;
    SDL_PushEvent(&event);
}

static void destroy_ons(void)
{
    if (!g_constructed) return;
    g_alive = 0;
    g_constructed = 0;
    ons.~ONScripter();
}

static void make_ons(void)
{
    destroy_ons();
    new (&ons) ONScripter();
    g_alive = 1;
    g_constructed = 1;
}

static Coding2UTF16 *encoder_for(const char *encoding)
{
    if (encoding && std::strcmp(encoding, "sjis") == 0) return new SJIS2UTF16();
    GBK2UTF16 *gbk = new GBK2UTF16();
    if (encoding && std::strcmp(encoding, "utf8") == 0) gbk->force_utf8 = true;
    return gbk;
}

extern "C" void eki_release_krkr_audio(void);

extern "C" int eki_ons_start(const char *root, const char *save_dir, const char *font_file, const char *encoding)
{
    if (g_ready) return 4;
    // Kirikiri 的 FAudio 如果还开着，ONScripter 就抢不到声音，书架上也会一直响着上一部的 BGM。
    eki_release_krkr_audio();
    if (root == NULL || root[0] == '\0') return 1;

    delete coding2utf16;
    coding2utf16 = encoder_for(encoding);

    // 上一部的窗口如果还没轮到拆，先拆掉，避免两扇窗口叠在一起。
    eki_ons_release_window();

    if (setjmp(g_jump) != 0) {
        g_ready = 0;
        g_jumping = 0;
        destroy_ons();
        schedule_release();
        int failed = g_error ? 5 : 0;
        g_error = 0;
        return failed;
    }

    g_error = 0;
    g_jumping = 0;
    g_ready = 1;
    // 绘匣自己的 main 不是 SDL_main。不标这一下，iOS 上 SDL_Init 会直接拒绝。
    SDL_SetMainReady();
    make_ons();
    ons.enableButtonShortCut();
    ons.setArchivePath(root);
    if (save_dir != NULL && save_dir[0] != '\0') ons.setSaveDir(save_dir);
    if (font_file != NULL && font_file[0] != '\0') ons.setFontFile(font_file);

    if (ons.openScript()) {
        g_ready = 0;
        destroy_ons();
        schedule_release();
        return 2;
    }
    if (ons.init()) {
        g_ready = 0;
        ons.quit();
        destroy_ons();
        schedule_release();
        return 3;
    }
    ons.executeLabel();
    g_ready = 0;
    destroy_ons();
    schedule_release();
    return 0;
}
