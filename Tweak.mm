// ImHacking iOS v1 â€” floating console + Luau exec
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#include <pthread.h>
#include <string.h>
#include "dobby.h"

typedef struct lua_State lua_State;

typedef void        (*fn_getfield)(lua_State*, int, const char*);
typedef int         (*fn_type)(lua_State*, int);
typedef void        (*fn_settop)(lua_State*, int);
typedef int         (*fn_gettop)(lua_State*);
typedef int         (*fn_pcall)(lua_State*, int, int, int);
typedef int         (*fn_load)(lua_State*, const char*, const char*, size_t, int);
typedef const char* (*fn_tolstring)(lua_State*, int, size_t*);
typedef void        (*fn_pushcclosure)(lua_State*, int (*)(lua_State*), int);
typedef void        (*fn_setfield)(lua_State*, int, const char*);

static fn_getfield     P_getfield;
static fn_type         P_type;
static fn_settop       P_settop;
static fn_gettop       P_gettop;
static fn_pcall        P_pcall;
static fn_load         P_load;
static fn_tolstring    P_tolstring;
static fn_pushcclosure P_pushcclosure;
static fn_setfield     P_setfield;

#define GIDX (-10002)   // LUA_GLOBALSINDEX
#define MAXS 64

static lua_State *g_states[MAXS];
static int g_stateCount = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;

static UITextView *g_out;
static lua_State *(*orig_newstate)(void*, void*);
static lua_State *(*orig_lnewstate)(void);

static void uiAppend(NSString *s) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_out) return;
        g_out.text = [g_out.text stringByAppendingFormat:@"%@\n", s];
        if (g_out.text.length > 4000)
            g_out.text = [g_out.text substringFromIndex:g_out.text.length - 4000];
        [g_out scrollRangeToVisible:NSMakeRange(g_out.text.length - 1, 1)];
    });
}

static void rememberState(lua_State *L) {
    if (!L) return;
    pthread_mutex_lock(&g_lock);
    if (g_stateCount == MAXS) {
        memmove(g_states, g_states + 1, sizeof(g_states[0]) * (MAXS - 1));
        g_stateCount--;
    }
    g_states[g_stateCount++] = L;
    pthread_mutex_unlock(&g_lock);
}

static lua_State *hk_newstate(void *a, void *b) {
    lua_State *L = orig_newstate ? orig_newstate(a, b) : NULL;
    rememberState(L);
    return L;
}
static lua_State *hk_lnewstate(void) {
    lua_State *L = orig_lnewstate ? orig_lnewstate() : NULL;
    rememberState(L);
    return L;
}

static lua_State *clientState(void) {
    lua_State *found = NULL;
    pthread_mutex_lock(&g_lock);
    for (int i = g_stateCount - 1; i >= 0; i--) {
        lua_State *L = g_states[i];
        if (!L) continue;
        P_getfield(L, GIDX, "game");
        int t = P_type(L, -1);
        P_settop(L, -2);
        if (t == 5) { found = L; break; }   // LUA_TTABLE
    }
    pthread_mutex_unlock(&g_lock);
    return found;
}

static int l_print(lua_State *L) {
    int n = P_gettop(L);
    NSMutableString *s = [NSMutableString string];
    for (int i = 1; i <= n; i++) {
        const char *c = P_tolstring(L, i, NULL);
        if (c) [s appendFormat:@"%s ", c];
    }
    uiAppend(s);
    return 0;
}

static void runScript(NSString *src) {
    lua_State *L = clientState();
    if (!L) { uiAppend([NSString stringWithFormat:@"no state. states=%d n1=%p n2=%p", g_stateCount, orig_newstate, orig_lnewstate]); return; }
    P_pushcclosure(L, l_print, 0);
    P_setfield(L, GIDX, "print");
    P_settop(L, 0);
    const char *buf = src.UTF8String;
    if (P_load(L, "=imh", buf, strlen(buf), 0) != 0) {
        const char *e = P_tolstring(L, -1, NULL);
        uiAppend([NSString stringWithFormat:@"compile: %s", e ? e : "?"]);
        P_settop(L, 0);
        return;
    }
    if (P_pcall(L, 0, 0, 0) != 0) {
        const char *e = P_tolstring(L, -1, NULL);
        uiAppend([NSString stringWithFormat:@"error: %s", e ? e : "?"]);
    }
    P_settop(L, 0);
}

@class IHPanel;
static UIButton *g_btn;
static IHPanel *g_panel;

@interface IHBridge : NSObject
+ (instancetype)shared;
- (void)toggle;
- (void)drag:(UIPanGestureRecognizer*)g;
@end

@interface IHPanel : UIView
@property (nonatomic) UITextView *editor;
- (void)go;
@end

@implementation IHBridge
+ (instancetype)shared {
    static IHBridge *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [IHBridge new]; });
    return s;
}
- (void)toggle { g_panel.hidden = !g_panel.hidden; }
- (void)drag:(UIPanGestureRecognizer*)g {
    UIView *v = g.view;
    CGPoint t = [g translationInView:v.superview];
    v.center = CGPointMake(v.center.x + t.x, v.center.y + t.y);
    [g setTranslation:CGPointZero inView:v.superview];
}
@end

@implementation IHPanel
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    self.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.96];
    self.layer.cornerRadius = 14;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [UIColor colorWithRed:1 green:0.83 blue:0 alpha:1].CGColor;
    self.clipsToBounds = YES;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(14, 10, 220, 20)];
    t.text = @"ImHacking";
    t.textColor = [UIColor colorWithRed:1 green:0.83 blue:0 alpha:1];
    t.font = [UIFont boldSystemFontOfSize:16];
    [self addSubview:t];

    self.editor = [[UITextView alloc] initWithFrame:CGRectMake(12, 38, f.size.width - 24, 150)];
    self.editor.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1];
    self.editor.textColor = [UIColor whiteColor];
    self.editor.font = [UIFont fontWithName:@"Menlo" size:12];
    self.editor.layer.cornerRadius = 8;
    self.editor.text = @"print(\"ImHacking loaded\")";
    [self addSubview:self.editor];

    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = CGRectMake(12, 196, f.size.width - 24, 40);
    b.backgroundColor = [UIColor colorWithRed:1 green:0.83 blue:0 alpha:1];
    [b setTitle:@"Execute" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    b.layer.cornerRadius = 8;
    [b addTarget:self action:@selector(go) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];

    g_out = [[UITextView alloc] initWithFrame:CGRectMake(12, 244, f.size.width - 24, f.size.height - 256)];
    g_out.backgroundColor = [UIColor blackColor];
    g_out.textColor = [UIColor colorWithRed:0.5 green:1 blue:0.5 alpha:1];
    g_out.font = [UIFont fontWithName:@"Menlo" size:11];
    g_out.editable = NO;
    g_out.layer.cornerRadius = 8;
    [self addSubview:g_out];
    return self;
}
- (void)go {
    NSString *src = self.editor.text;
    uiAppend(@"--- running ---");
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ runScript(src); });
}
@end

static void buildUI(void) {
    UIWindow *w = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes)
        if ([s isKindOfClass:[UIWindowScene class]])
            for (UIWindow *ww in ((UIWindowScene*)s).windows)
                if (ww.isKeyWindow) w = ww;
    if (!w || g_btn) return;

    CGSize sz = w.bounds.size;
    g_btn = [UIButton buttonWithType:UIButtonTypeSystem];
    g_btn.frame = CGRectMake(sz.width - 66, sz.height - 150, 54, 54);
    g_btn.backgroundColor = [UIColor colorWithRed:1 green:0.83 blue:0 alpha:1];
    [g_btn setTitle:@"IH" forState:UIControlStateNormal];
    [g_btn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    g_btn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    g_btn.layer.cornerRadius = 27;
    [g_btn addTarget:[IHBridge shared] action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[IHBridge shared] action:@selector(drag:)];
    [g_btn addGestureRecognizer:pan];

    g_panel = [[IHPanel alloc] initWithFrame:CGRectMake(sz.width/2 - 165, sz.height/2 - 210, 330, 430)];
    g_panel.hidden = YES;

    [w addSubview:g_panel];
    [w addSubview:g_btn];
}

__attribute__((constructor))
static void imh_init(void) {
    P_getfield     = (fn_getfield)dlsym(RTLD_DEFAULT, "lua_getfield");
    P_type         = (fn_type)dlsym(RTLD_DEFAULT, "lua_type");
    P_settop       = (fn_settop)dlsym(RTLD_DEFAULT, "lua_settop");
    P_gettop       = (fn_gettop)dlsym(RTLD_DEFAULT, "lua_gettop");
    P_pcall        = (fn_pcall)dlsym(RTLD_DEFAULT, "lua_pcall");
    P_load         = (fn_load)dlsym(RTLD_DEFAULT, "luau_load");
    P_tolstring    = (fn_tolstring)dlsym(RTLD_DEFAULT, "lua_tolstring");
    P_pushcclosure = (fn_pushcclosure)dlsym(RTLD_DEFAULT, "lua_pushcclosure");
    P_setfield     = (fn_setfield)dlsym(RTLD_DEFAULT, "lua_setfield");

    void *t1 = dlsym(RTLD_DEFAULT, "lua_newstate");
    void *t2 = dlsym(RTLD_DEFAULT, "luaL_newstate");
    if (t1) DobbyHook(t1, (void*)hk_newstate, (void**)&orig_newstate);
    if (t2) DobbyHook(t2, (void*)hk_lnewstate, (void**)&orig_lnewstate);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ uiAppend([NSString stringWithFormat:@"diag t1=%p t2=%p h1=%p h2=%p", t1, t2, orig_newstate, orig_lnewstate]); });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ buildUI(); });
}
