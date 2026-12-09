/* C side of optional_callback.nc: a callback that may be NULL. */
int call_opt(int (*f)(int), int v) { return f ? f(v) : -1; }
int (*get_cb(int which))(int);
static int triple(int v) { return v * 3; }
int (*get_cb(int which))(int) { return which ? triple : 0; }
