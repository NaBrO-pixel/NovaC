// std.fs (F-523, D-090): files, over std.sys.
//
//     import std.fs;
//     if (fs.File.create("out.txt") is ok(f)) { f.write_all("hello\n"); }
//     result<String<Heap>, fs.Error> text = fs.read_to_string("out.txt");
//
// A File closes its descriptor when it is dropped. Errors carry the C
// library's errno value.
@mode(controlled) module std.fs;
import core.fmt;
import core.ffi;
import alloc.string.{String};
import std.heap.{Heap};
import std.sys;

public struct Error { public i32 code; }
impl Error {
    public bool is_not_found(const Self& self) { return self->code == sys.ENOENT; }
}
impl fmt.Display for Error {
    void fmt(const Self& self, fmt.Out& o) {
        if (self->code == sys.ENOENT) { o->write_str("no such file or directory"); return; }
        fmt.put(o, "os error {}", self->code);
    }
}

// The longest path, with its NUL, that std.fs passes to the OS.
public constexpr usize PATH_MAX = 4096;

@nocopy public struct File { i32 fd; }

// path with a NUL in buf; ENAMETOOLONG or EINVAL (a NUL in it) otherwise.
result<const c_char*, Error> c_path(str path, slice<u8> buf) {
    if (path.len + 1 > buf.len) { return err(Error{sys.ENAMETOOLONG}); }
    if (ffi.to_cstr(path, buf) is some(p)) { return ok(p); }
    return err(Error{sys.EINVAL});
}

result<File, Error> open_with(str path, i32 flags) {
    u8[4096] buf = {};
    const c_char* p = try c_path(path, &mut buf);
    i32 fd = 0;
    unsafe { fd = sys.open_file(p, flags, 0o644); }
    if (fd < 0) { return err(Error{-fd}); }
    return ok(File{fd});
}

impl File {
    // Opens an existing file for reading.
    public result<File, Error> open(str path) { return open_with(path, sys.O_RDONLY); }
    // Creates a file for writing, or empties an existing one.
    public result<File, Error> create(str path) { return open_with(path, sys.O_WRONLY | sys.O_CREAT | sys.O_TRUNC); }
    // Opens a file for writing at its end, creating it if needed.
    public result<File, Error> append(str path) { return open_with(path, sys.O_WRONLY | sys.O_CREAT | sys.O_APPEND); }

    // Bytes read into buf; 0 at the end of the file.
    public result<usize, Error> read(Self& self, slice<u8> buf) {
        for (;;) {
            i64 n = sys.read_fd(self->fd, buf);
            if (n >= 0) { return ok(usize(n)); }
            if (n != i64(-sys.EINTR)) { return err(Error{i32(-n)}); }
        }
    }
    // Writes all of data.
    public result<void, Error> write_all(Self& self, slice<const u8> data) {
        usize done = 0;
        while (done < data.len) {
            i64 n = sys.write_fd(self->fd, data.sub(done, data.len));
            if (n < 0 && n != i64(-sys.EINTR)) { return err(Error{i32(-n)}); }
            if (n > 0) { done += usize(n); }
        }
        return ok();
    }
    // Appends the rest of the file to s; the bytes read.
    public result<usize, Error> read_to(Self& self, String<Heap>& s) {
        u8[4096] chunk = {};
        usize total = 0;
        for (;;) {
            usize n = try self->read(&mut chunk);
            if (n == 0) { return ok(total); }
            str got = &chunk;
            s->push_str(got.sub(0, n));
            total += n;
        }
    }
    void drop(Self& self) { unsafe { sys.close_fd(self->fd); } }
}

// The whole file at path.
public result<String<Heap>, Error> read_to_string(str path) {
    File f = try File.open(path);
    String<Heap> s = String::<Heap>.with(Heap.new());
    if (f.read_to(&mut s) is err(e)) { return err(e); }
    return ok(s);
}

// Creates or replaces the file at path with data.
public result<void, Error> write_file(str path, slice<const u8> data) {
    File f = try File.create(path);
    return f.write_all(data);
}

// Deletes the file at path.
public result<void, Error> remove(str path) {
    u8[4096] buf = {};
    const c_char* p = try c_path(path, &mut buf);
    i32 r = 0;
    unsafe { r = sys.unlink_file(p); }
    if (r < 0) { return err(Error{-r}); }
    return ok();
}
