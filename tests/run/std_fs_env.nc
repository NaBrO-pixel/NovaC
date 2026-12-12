// std.fs, std.env, std.sys and core.ffi (F-523, D-090). The file name
// includes the time, so that concurrent runs do not share it.
@mode(controlled) module std_fs_env;
import core.fmt;
import core.ffi;
import alloc.string.{String};
import std.heap.{Heap};
import std.env;
import std.fs;
import std.io;
import std.sys;
import std.time;

int main(void) {
    io.println("args {} {}", env.args_len() >= 1, env.arg(env.args_len()).is_none());
    if (env.arg(0) is some(name)) { io.println("name {}", name.len > 0); }

    ffi.c_int ci = 3;
    ffi.c_long cl = 4;
    unsafe { io.println("{} {} {} {}", ci, cl, ffi.strlen(c"hello"), ffi.to_str(c"hi")); }
    u8[4] small = {};
    io.println("{} {}", ffi.to_cstr("abc", &mut small).is_some(), ffi.to_cstr("abcd", &mut small).is_none());

    u8[64] pbuf = {};
    usize n = fmt.format(&mut pbuf, "/tmp/novac-std-fs-{}.txt", time.monotonic_ns());
    str whole = &pbuf;
    str path = whole.sub(0, n);
    if (fs.File.create(path) is ok(f)) {
        if (f.write_all("hello\n") is err(e)) { io.println("write: {}", e); }
    }
    if (fs.File.append(path) is ok(f)) {
        if (f.write_all("world\n") is err(e)) { io.println("write: {}", e); }
    }
    result<String<Heap>, fs.Error> text = fs.read_to_string(path);
    if (text is ok(s)) { io.print("{} bytes: {}", s.len(), s); }
    io.println("{}", fs.write_file(path, "x").is_ok());
    if (fs.read_to_string(path) is ok(s)) { io.println("now {}", s); }
    io.println("{} {}", fs.remove(path).is_ok(), fs.remove(path).is_ok());
    if (fs.File.open(path) is err(e)) { io.println("{} {} {}", e, e.is_not_found(), e.code); }
    if (fs.File.open("bad\x00name") is err(e)) { io.println("{}", e); }
    io.println("{}", sys.errno() >= 0);
    return 0;
}
// STDOUT: args true true
// STDOUT: name true
// STDOUT: 3 4 5 hi
// STDOUT: true true
// STDOUT: 12 bytes: hello
// STDOUT: world
// STDOUT: true
// STDOUT: now x
// STDOUT: true false
// STDOUT: no such file or directory true 2
// STDOUT: os error 22
// STDOUT: true
